use super::*;
use std::{sync::mpsc, thread};

#[test]
fn one_pending_attempt_survives_multiple_bounded_connect_polls() {
    let cancel = CancelToken::new();
    let options = ConnectOptions {
        timeout: Duration::from_secs(1),
        cancellation_poll_interval: Duration::from_millis(2),
        stream: StreamOptions::default(),
    };
    let mut polls = 0;
    let result = wait_for_connect(options, &cancel, |timeout| {
        assert_eq!(timeout, options.cancellation_poll_interval);
        polls += 1;
        Ok(polls == 4)
    });
    assert!(result.is_ok());
    assert_eq!(
        polls, 4,
        "one pending socket state must be probed until completion"
    );
}

#[test]
fn pending_connect_poll_observes_cancellation() {
    let cancel = CancelToken::new();
    let thread_cancel = cancel.clone();
    let (polling, first_poll) = mpsc::channel();
    let join = thread::spawn(move || {
        let options = ConnectOptions {
            timeout: Duration::from_secs(3),
            cancellation_poll_interval: Duration::from_millis(10),
            stream: StreamOptions::default(),
        };
        let mut sent = false;
        wait_for_connect(options, &thread_cancel, |timeout| {
            if !sent {
                sent = true;
                polling.send(()).unwrap();
            }
            thread::sleep(timeout);
            Ok(false)
        })
    });
    first_poll.recv_timeout(Duration::from_secs(1)).unwrap();
    cancel.cancel();
    assert!(matches!(
        join.join().unwrap(),
        Err(TransportError::Cancelled)
    ));
}

#[test]
fn connect_wait_is_capped_by_deadline_and_rejects_late_readiness() {
    let options = ConnectOptions::new(Duration::from_millis(5));
    let result = wait_for_connect(options, &CancelToken::new(), |timeout| {
        assert!(timeout <= options.timeout);
        thread::sleep(timeout);
        Ok(true)
    });
    assert!(
        matches!(result, Err(TransportError::Io(error)) if error.kind() == io::ErrorKind::TimedOut)
    );
}

#[test]
fn pre_cancelled_dial_is_not_started() {
    let cancel = CancelToken::new();
    cancel.cancel();
    assert!(matches!(
        TcpStream::connect_numeric(
            "127.0.0.1:9".parse().unwrap(),
            ConnectOptions::new(Duration::from_secs(1)),
            &cancel
        ),
        Err(TransportError::Cancelled)
    ));
}
