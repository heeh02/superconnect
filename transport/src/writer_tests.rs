use super::*;
use crate::socket::{CancelToken, ConnectOptions, ListenerOptions, TcpListener, TransportError};
use std::{net::SocketAddr, thread};

fn connected_pair() -> (TcpStream, TcpStream) {
    let listener = TcpListener::bind(
        "127.0.0.1:0".parse::<SocketAddr>().unwrap(),
        ListenerOptions::default(),
    )
    .unwrap();
    let address = listener.local_addr().unwrap();
    let accept = thread::spawn(move || listener.accept(&CancelToken::new()).unwrap().0);
    let stream = TcpStream::connect_numeric(
        address,
        ConnectOptions::new(Duration::from_secs(2)),
        &CancelToken::new(),
    )
    .unwrap();
    (stream, accept.join().unwrap())
}

fn wait_for_in_flight_and_queued(writer: &BoundedWriter) {
    let deadline = Instant::now() + Duration::from_secs(2);
    loop {
        let snapshot = writer.snapshot();
        if snapshot.in_flight_items == 1 && snapshot.queued_items == 1 {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "writer did not reach the expected queue state"
        );
        thread::yield_now();
    }
}

#[test]
fn owned_sensitive_buffer_wipe_clears_the_full_allocation() {
    let mut bytes = vec![0xa5; 4096];
    let pointer = bytes.as_ptr();
    let capacity = bytes.capacity();
    bytes.zeroize();
    // Vec::zeroize clears its length after zeroing the full capacity, so inspect the still-owned
    // allocation directly to prove the wiping is observable rather than checking an empty Vec.
    let wiped = unsafe { std::slice::from_raw_parts(pointer, capacity) };
    assert!(wiped.iter().all(|byte| *byte == 0));
}

#[test]
fn failed_write_completes_each_accepted_token_once() {
    let (stream, peer) = connected_pair();
    stream
        .set_read_timeout(Some(Duration::from_secs(2)))
        .unwrap();
    peer.abort_on_drop_for_test().unwrap();
    drop(peer);
    let mut byte = [0u8; 1];
    assert!(matches!(stream.read(&mut byte), Err(TransportError::Io(_))));

    let write_gate = stream.lock_write_gate_for_test();
    let writer = BoundedWriter::new(
        stream.clone_owned(),
        QueueLimits {
            max_items: 2,
            max_bytes: 128,
        },
    )
    .unwrap();
    writer.try_submit(501, vec![0x7b; 64]).unwrap();
    writer.try_submit(502, vec![0x12]).unwrap();
    wait_for_in_flight_and_queued(&writer);
    drop(write_gate);

    let first = writer
        .poll_completion(Some(Duration::from_secs(2)))
        .expect("failed in-flight write must complete");
    let second = writer
        .poll_completion(Some(Duration::from_secs(2)))
        .expect("accepted queued write must also complete");
    assert_eq!((first.token, first.status), (501, CompletionStatus::Failed));
    assert!(first.bytes_written < first.bytes_accepted);
    assert_eq!(
        (second.token, second.status),
        (502, CompletionStatus::Failed)
    );
    assert_eq!(second.bytes_written, 0);
    assert!(writer.poll_completion(Some(Duration::ZERO)).is_none());
    assert_eq!(writer.snapshot().outstanding_items, 0);
}

#[test]
fn shutdown_cancels_accepted_in_flight_pre_io_and_queued_tokens_once() {
    let (stream, _peer) = connected_pair();
    let write_gate = stream.lock_write_gate_for_test();
    let writer = BoundedWriter::new(
        stream.clone_owned(),
        QueueLimits {
            max_items: 2,
            max_bytes: 128,
        },
    )
    .unwrap();
    writer.try_submit(601, vec![0xa7; 64]).unwrap();
    writer.try_submit(602, vec![0x34]).unwrap();
    wait_for_in_flight_and_queued(&writer);

    // The gate holds token 601 after dequeue but before its socket write, making both accepted
    // operations deterministically cancellable without assuming a particular TCP buffer size.
    writer.shutdown();
    drop(write_gate);

    let first = writer
        .poll_completion(Some(Duration::from_secs(2)))
        .expect("shutdown must complete the accepted in-flight operation");
    let second = writer
        .poll_completion(Some(Duration::from_secs(2)))
        .expect("shutdown must complete the accepted queued operation");
    assert_eq!(
        (first.token, first.status),
        (601, CompletionStatus::Cancelled)
    );
    assert_eq!(first.bytes_accepted, 64);
    assert_eq!(first.bytes_written, 0);
    assert_eq!(
        (second.token, second.status),
        (602, CompletionStatus::Cancelled)
    );
    assert_eq!(second.bytes_accepted, 1);
    assert_eq!(second.bytes_written, 0);
    assert!(writer.poll_completion(Some(Duration::ZERO)).is_none());
    assert_eq!(writer.snapshot().outstanding_items, 0);
}

#[test]
fn unfilled_submission_releases_capacity_and_reuses_token() {
    let (stream, _peer) = connected_pair();
    let writer = BoundedWriter::new(
        stream,
        QueueLimits {
            max_items: 1,
            max_bytes: 4,
        },
    )
    .unwrap();
    // Model allocation failure after admission but before the C buffer is copied.
    drop(writer.admit(43, 4).unwrap());
    assert_eq!(writer.snapshot().outstanding_items, 0);
    assert_eq!(writer.snapshot().outstanding_bytes, 0);
    writer.admit(43, 4).unwrap().enqueue(vec![0x51; 4]);
    assert!(matches!(
        writer.admit(43, 1),
        Err(SubmitError::DuplicateToken)
    ));
    assert!(matches!(writer.admit(44, 1), Err(SubmitError::QueueFull)));
    let completion = writer
        .poll_completion(Some(Duration::from_secs(2)))
        .unwrap();
    assert_eq!(completion.token, 43);
    assert_eq!(completion.status, CompletionStatus::Written);
    assert_eq!(writer.snapshot().outstanding_items, 0);
    writer.shutdown();
    assert!(matches!(writer.admit(43, 4), Err(SubmitError::Closed)));
}
