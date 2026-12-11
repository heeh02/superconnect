use rusqlite::Connection;
use superconnect_license_service_domain::{
    AppGalleryNotificationEnqueueOutcome, AppGalleryNotificationQueueError,
    AppGalleryNotificationQueueKey, AppGalleryNotificationQueueKeyring,
    SqliteAppGalleryNotificationQueue,
};

#[path = "support/app_gallery_fixture.rs"]
pub mod app_gallery_fixture;
use app_gallery_fixture::certificate_fixture;
#[path = "support/app_gallery_notification_fixture.rs"]
pub mod app_gallery_notification_fixture;
use app_gallery_notification_fixture::{queue_key, queue_keyring, verified_trigger, TestDatabase};

#[test]
fn encrypted_queue_survives_restart_and_completed_tombstone_is_idempotent() {
    let fixture = certificate_fixture(true, false);
    let trigger = verified_trigger(&fixture, "request-restart", "REVOKE", "REFUND_TRANSACTION");
    let database = TestDatabase::new();
    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x11), 5).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        assert_eq!(
            std::fs::metadata(database.path()).unwrap().mode() & 0o077,
            0
        );
    }
    assert_eq!(
        queue.enqueue(&trigger, 2_000_000_010).unwrap(),
        AppGalleryNotificationEnqueueOutcome::Queued
    );
    assert_eq!(
        queue.enqueue(&trigger, 2_000_000_011).unwrap(),
        AppGalleryNotificationEnqueueOutcome::AlreadyPresent
    );
    drop(queue);

    let connection = Connection::open(database.path()).unwrap();
    let ciphertext: Vec<u8> = connection
        .query_row(
            "SELECT ciphertext FROM appgallery_notification_queue WHERE request_id = ?1",
            ["request-restart"],
            |row| row.get(0),
        )
        .unwrap();
    assert!(!ciphertext
        .windows("harmony-secret-token-1".len())
        .any(|value| value == b"harmony-secret-token-1"));
    drop(connection);

    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x11), 5).unwrap();
    let lease = queue.lease_next(2_000_000_012, 30).unwrap().unwrap();
    assert_eq!(lease.attempts(), 1);
    assert_eq!(lease.trigger().notification_request_id(), "request-restart");
    assert_eq!(
        lease.trigger().purchase_order_id(),
        "harmony-secret-order-1"
    );
    assert_eq!(lease.trigger().purchase_token(), "harmony-secret-token-1");
    queue.acknowledge(lease, 2_000_000_013).unwrap();
    assert!(queue.lease_next(2_000_000_014, 30).unwrap().is_none());
    assert_eq!(
        queue.enqueue(&trigger, 2_000_000_015).unwrap(),
        AppGalleryNotificationEnqueueOutcome::AlreadyPresent
    );
    assert_eq!(queue.prune_completed_before(2_000_000_014).unwrap(), 1);
    assert_eq!(
        queue.enqueue(&trigger, 2_000_000_016).unwrap(),
        AppGalleryNotificationEnqueueOutcome::Queued
    );
}

#[test]
fn conflicts_backoff_expired_leases_and_attempt_exhaustion_fail_closed() {
    let fixture = certificate_fixture(true, false);
    let first = verified_trigger(&fixture, "request-retry", "REVOKE", "REFUND_TRANSACTION");
    let conflicting = verified_trigger(&fixture, "request-retry", "REVOKE", "FUTURE_SUBTYPE");
    let database = TestDatabase::new();
    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x22), 3).unwrap();
    queue.enqueue(&first, 2_000_000_020).unwrap();
    assert_eq!(
        queue.enqueue(&conflicting, 2_000_000_020).unwrap_err(),
        AppGalleryNotificationQueueError::Conflict
    );

    let lease = queue.lease_next(2_000_000_021, 10).unwrap().unwrap();
    assert_eq!(lease.attempts(), 1);
    queue.retry(lease, 2_000_000_022, 20).unwrap();
    assert!(queue.lease_next(2_000_000_041, 10).unwrap().is_none());
    let lease = queue.lease_next(2_000_000_042, 10).unwrap().unwrap();
    assert_eq!(lease.attempts(), 2);
    drop(lease);
    assert!(queue.lease_next(2_000_000_051, 10).unwrap().is_none());
    let lease = queue.lease_next(2_000_000_052, 10).unwrap().unwrap();
    assert_eq!(lease.attempts(), 3);
    drop(lease);
    assert!(queue.lease_next(2_000_000_063, 10).unwrap().is_none());

    let dead = verified_trigger(&fixture, "request-dead", "REVOKE", "REFUND_TRANSACTION");
    queue.enqueue(&dead, 2_000_000_064).unwrap();
    let lease = queue.lease_next(2_000_000_065, 10).unwrap().unwrap();
    queue.dead_letter(lease, 2_000_000_066).unwrap();
    assert!(queue.lease_next(2_000_000_067, 10).unwrap().is_none());
    assert_eq!(
        queue.enqueue(&dead, 2_000_000_068).unwrap(),
        AppGalleryNotificationEnqueueOutcome::AlreadyPresent
    );
}

#[test]
fn stale_lease_and_wrong_key_cannot_ack_or_disclose_payload() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let first = verified_trigger(&fixture, "request-stale", "REVOKE", "REFUND_TRANSACTION");
    let mut queue =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x33), 5).unwrap();
    queue.enqueue(&first, 2_000_000_100).unwrap();
    let stale = queue.lease_next(2_000_000_101, 10).unwrap().unwrap();
    let current = queue.lease_next(2_000_000_112, 10).unwrap().unwrap();
    assert_eq!(
        queue.acknowledge(stale, 2_000_000_113).unwrap_err(),
        AppGalleryNotificationQueueError::Conflict
    );
    queue.acknowledge(current, 2_000_000_114).unwrap();

    let second = verified_trigger(
        &fixture,
        "request-wrong-key",
        "REVOKE",
        "REFUND_TRANSACTION",
    );
    queue.enqueue(&second, 2_000_000_115).unwrap();
    drop(queue);
    let mut wrong = SqliteAppGalleryNotificationQueue::open(
        database.path(),
        queue_keyring("fixture-33", 0x44, &[]),
        5,
    )
    .unwrap();
    assert!(matches!(
        wrong.lease_next(2_000_000_116, 10),
        Err(AppGalleryNotificationQueueError::Corrupt)
    ));
    drop(wrong);
    let mut correct =
        SqliteAppGalleryNotificationQueue::open(database.path(), queue_key(0x33), 5).unwrap();
    let recovered = correct.lease_next(2_000_000_117, 10).unwrap().unwrap();
    assert_eq!(
        recovered.trigger().notification_request_id(),
        "request-wrong-key"
    );
    correct.acknowledge(recovered, 2_000_000_118).unwrap();
}

#[test]
fn active_key_rotation_preserves_old_records_and_labels_new_ciphertext() {
    let fixture = certificate_fixture(true, false);
    let database = TestDatabase::new();
    let old = verified_trigger(&fixture, "rotation-old", "REVOKE", "REFUND_TRANSACTION");
    let new = verified_trigger(
        &fixture,
        "rotation-new",
        "DID_NEW_TRANSACTION",
        "INITIAL_BUY",
    );
    let mut first = SqliteAppGalleryNotificationQueue::open(
        database.path(),
        queue_keyring("queue-v1", 0x61, &[]),
        5,
    )
    .unwrap();
    first.enqueue(&old, 2_000_000_200).unwrap();
    drop(first);

    let mut rotated = SqliteAppGalleryNotificationQueue::open(
        database.path(),
        queue_keyring("queue-v2", 0x62, &[("queue-v1", 0x61)]),
        5,
    )
    .unwrap();
    rotated.enqueue(&new, 2_000_000_201).unwrap();
    drop(rotated);
    let connection = Connection::open(database.path()).unwrap();
    let key_ids: Vec<String> = connection
        .prepare("SELECT key_id FROM appgallery_notification_queue ORDER BY created_at")
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(key_ids, vec!["queue-v1", "queue-v2"]);
    drop(connection);

    let mut missing_history = SqliteAppGalleryNotificationQueue::open(
        database.path(),
        queue_keyring("queue-v2", 0x62, &[]),
        5,
    )
    .unwrap();
    assert!(matches!(
        missing_history.lease_next(2_000_000_202, 10),
        Err(AppGalleryNotificationQueueError::Unavailable)
    ));
    drop(missing_history);

    let mut recovered = SqliteAppGalleryNotificationQueue::open(
        database.path(),
        queue_keyring("queue-v2", 0x62, &[("queue-v1", 0x61)]),
        5,
    )
    .unwrap();
    let old_lease = recovered.lease_next(2_000_000_203, 10).unwrap().unwrap();
    assert_eq!(
        old_lease.trigger().notification_request_id(),
        "rotation-old"
    );
    recovered.acknowledge(old_lease, 2_000_000_204).unwrap();
    let new_lease = recovered.lease_next(2_000_000_205, 10).unwrap().unwrap();
    assert_eq!(
        new_lease.trigger().notification_request_id(),
        "rotation-new"
    );
    recovered.acknowledge(new_lease, 2_000_000_206).unwrap();

    assert!(AppGalleryNotificationQueueKey::new("bad key".to_owned(), [1; 32]).is_err());
    let active = AppGalleryNotificationQueueKey::new("duplicate".to_owned(), [1; 32]).unwrap();
    let duplicate = AppGalleryNotificationQueueKey::new("duplicate".to_owned(), [2; 32]).unwrap();
    assert!(AppGalleryNotificationQueueKeyring::new(active, vec![duplicate]).is_err());
}
