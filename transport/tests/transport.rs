use std::{io, net::SocketAddr, sync::mpsc, thread, time::Duration};
use superconnect_transport::{
    AddressPolicy, BoundedWriter, CancelToken, CompletionStatus, ConnectOptions, ListenerOptions,
    QueueLimits, SubmitError, TcpListener, TcpStream, TransportError,
};

fn endpoint() -> SocketAddr {
    "127.0.0.1:0".parse().unwrap()
}

fn connected_pair() -> (TcpStream, TcpStream) {
    let listener = TcpListener::bind(endpoint(), ListenerOptions::default()).unwrap();
    let address = listener.local_addr().unwrap();
    let listener_for_accept = listener.clone();
    let accept_cancel = CancelToken::new();
    let accept_thread =
        thread::spawn(move || listener_for_accept.accept(&accept_cancel).unwrap().0);
    let client = TcpStream::connect_numeric(
        address,
        ConnectOptions::new(Duration::from_secs(2)),
        &CancelToken::new(),
    )
    .unwrap();
    let accepted = accept_thread.join().unwrap();
    (client, accepted)
}

#[test]
fn numeric_dial_accept_defaults_nodelay_and_configures_blocking_mode() {
    let (client, accepted) = connected_pair();
    assert!(client.nodelay().unwrap());
    assert!(accepted.nodelay().unwrap());
    assert!(client.is_blocking());
    assert!(accepted.is_blocking());

    let reader = accepted.clone_owned();
    let (done, completed) = mpsc::channel();
    let thread = thread::spawn(move || {
        let mut byte = [0u8; 1];
        let result = reader.read_exact(&mut byte).map(|_| byte[0]);
        done.send(result).unwrap();
    });
    assert!(completed.recv_timeout(Duration::from_millis(30)).is_err());
    client.write_all(&[0x5a]).unwrap();
    assert_eq!(
        completed
            .recv_timeout(Duration::from_secs(1))
            .unwrap()
            .unwrap(),
        0x5a
    );
    thread.join().unwrap();
}

#[test]
fn bounded_writer_preserves_order_and_returns_exact_operation_tokens() {
    let (client, accepted) = connected_pair();
    let writer = BoundedWriter::new(
        client,
        QueueLimits {
            max_items: 4,
            max_bytes: 1024,
        },
    )
    .unwrap();

    let mut expected = Vec::new();
    for (token, marker) in [(91, 0x11u8), (92, 0x22), (93, 0x33)] {
        let payload = vec![marker; 127];
        expected.extend_from_slice(&payload);
        writer.try_submit(token, payload).unwrap();
    }

    let reader = thread::spawn(move || {
        let mut bytes = vec![0; 381];
        accepted.read_exact(&mut bytes).unwrap();
        bytes
    });
    let mut tokens = Vec::new();
    for _ in 0..3 {
        let completion = writer
            .poll_completion(Some(Duration::from_secs(2)))
            .expect("each accepted operation completes once");
        assert_eq!(completion.status, CompletionStatus::Written);
        assert_eq!(completion.bytes_accepted, 127);
        assert_eq!(completion.bytes_written, 127);
        tokens.push(completion.token);
    }
    assert_eq!(tokens, vec![91, 92, 93]);
    assert_eq!(reader.join().unwrap(), expected);
    assert!(writer.poll_completion(Some(Duration::ZERO)).is_none());
    assert_eq!(writer.snapshot().outstanding_items, 0);
}

#[test]
fn writer_bounds_count_and_aggregate_bytes_until_completion_is_polled() {
    let (stream, _peer) = connected_pair();
    let writer = BoundedWriter::new(
        stream,
        QueueLimits {
            max_items: 3,
            max_bytes: 5,
        },
    )
    .unwrap();
    writer.try_submit(1, vec![1, 2, 3]).unwrap();
    writer.try_submit(2, vec![4, 5]).unwrap();
    let (error, returned) = writer.try_submit(3, vec![6]).unwrap_err();
    assert_eq!(error, SubmitError::QueueFull);
    assert_eq!(returned, vec![6]);
    let (error, returned) = writer.try_submit(1, vec![7]).unwrap_err();
    assert_eq!(error, SubmitError::DuplicateToken);
    assert_eq!(returned, vec![7]);

    let snapshot = writer.snapshot();
    assert_eq!(snapshot.outstanding_items, 2);
    assert_eq!(snapshot.outstanding_bytes, 5);
    assert!(snapshot.completion_items <= 3);

    let (stream, _peer) = connected_pair();
    let count_limited = BoundedWriter::new(
        stream,
        QueueLimits {
            max_items: 1,
            max_bytes: 64,
        },
    )
    .unwrap();
    count_limited.try_submit(11, vec![1]).unwrap();
    let (error, _) = count_limited.try_submit(12, vec![2]).unwrap_err();
    assert_eq!(error, SubmitError::QueueFull);

    for writer in [&writer, &count_limited] {
        writer.shutdown();
        let mut completed = 0;
        while writer
            .poll_completion(Some(Duration::from_secs(2)))
            .is_some()
        {
            completed += 1;
        }
        assert!(completed <= 3);
    }
}

#[test]
fn peer_shutdown_wakes_a_blocked_read_on_an_owned_clone() {
    let (client, accepted) = connected_pair();
    let read_handle = accepted.clone_owned();
    let (done, result) = mpsc::channel();
    let reader = thread::spawn(move || {
        let mut byte = [0u8; 1];
        done.send(read_handle.read(&mut byte)).unwrap();
    });

    assert!(result.recv_timeout(Duration::from_millis(30)).is_err());
    client.shutdown().unwrap();
    let read_result = result.recv_timeout(Duration::from_secs(1)).unwrap();
    assert!(
        matches!(read_result, Ok(0)),
        "peer shutdown should report EOF"
    );
    reader.join().unwrap();
}

#[test]
fn local_shutdown_wakes_a_blocked_read_on_an_owned_clone() {
    let (stream, _peer) = connected_pair();
    let read_handle = stream.clone_owned();
    let (done, result) = mpsc::channel();
    let reader = thread::spawn(move || {
        let mut byte = [0u8; 1];
        done.send(read_handle.read(&mut byte)).unwrap();
    });

    assert!(result.recv_timeout(Duration::from_millis(30)).is_err());
    stream.shutdown().unwrap();
    let read_result = result.recv_timeout(Duration::from_secs(1)).unwrap();
    assert!(matches!(read_result, Err(TransportError::Closed)));
    reader.join().unwrap();
}

#[test]
fn listener_accept_cancellation_wakes_a_polling_accept() {
    let listener = TcpListener::bind(
        endpoint(),
        ListenerOptions {
            address_policy: AddressPolicy::Exclusive,
            ..ListenerOptions::default()
        },
    )
    .unwrap();
    let cancel = CancelToken::new();
    let accept_cancel = cancel.clone();
    let (done, result) = mpsc::channel();
    let accepting = thread::spawn(move || {
        done.send(listener.accept(&accept_cancel).map(|_| ()))
            .unwrap();
    });
    thread::sleep(Duration::from_millis(30));
    cancel.cancel();
    assert!(matches!(
        result.recv_timeout(Duration::from_secs(1)).unwrap(),
        Err(superconnect_transport::TransportError::Cancelled)
    ));
    accepting.join().unwrap();
}

#[test]
fn local_write_report_is_local_completion_and_preserves_byte_count() {
    let (client, accepted) = connected_pair();
    let payload = vec![0x42; 4096];
    let expected = payload.clone();
    let reader = thread::spawn(move || {
        let mut actual = vec![0; expected.len()];
        accepted.read_exact(&mut actual).unwrap();
        actual
    });
    let progress = client.write_all_report(&payload).unwrap();
    assert_eq!(progress.bytes_written, payload.len());
    assert_eq!(reader.join().unwrap(), payload);
}

#[test]
fn connect_and_accept_reject_invalid_poll_intervals() {
    let listener = TcpListener::bind(endpoint(), ListenerOptions::default()).unwrap();
    let cancel = CancelToken::new();
    let mut options = ConnectOptions::new(Duration::from_secs(1));
    options.cancellation_poll_interval = Duration::ZERO;
    let result = TcpStream::connect_numeric(listener.local_addr().unwrap(), options, &cancel);
    assert!(matches!(
        result,
        Err(superconnect_transport::TransportError::Io(_))
    ));

    let accept_listener = TcpListener::bind(
        endpoint(),
        ListenerOptions {
            accept_poll_interval: Duration::ZERO,
            ..ListenerOptions::default()
        },
    );
    assert!(accept_listener.is_err());
}

#[test]
fn read_from_nonblocking_stream_reports_would_block_without_blocking() {
    let (client, accepted) = connected_pair();
    accepted.set_blocking(false).unwrap();
    assert!(!accepted.is_blocking());
    let mut byte = [0u8; 1];
    assert!(matches!(
        accepted.read(&mut byte),
        Err(superconnect_transport::TransportError::Io(error))
            if error.kind() == io::ErrorKind::WouldBlock
    ));
    client.shutdown().unwrap();
}

#[cfg(any(unix, windows))]
#[test]
fn ready_loopback_connect_can_finish_within_one_cancellation_interval() {
    let listener = TcpListener::bind(endpoint(), ListenerOptions::default()).unwrap();
    // The cancellation interval is an upper bound on each wait, not a minimum dial delay.
    let mut options = ConnectOptions::new(Duration::from_millis(90));
    options.cancellation_poll_interval = Duration::from_millis(100);
    let cancel = CancelToken::new();
    let stream =
        TcpStream::connect_numeric(listener.local_addr().unwrap(), options, &cancel).unwrap();
    assert!(stream.nodelay().unwrap());
    assert_eq!(stream.peer_addr().unwrap(), listener.local_addr().unwrap());
}

#[test]
fn blocking_read_timeout_leaves_the_stream_usable() {
    let (client, peer) = connected_pair();
    peer.set_read_timeout(Some(Duration::from_millis(30)))
        .unwrap();
    let mut byte = [0];
    let error = peer.read(&mut byte).unwrap_err();
    #[cfg(windows)]
    assert!(matches!(error, TransportError::Io(error) if error.kind() == io::ErrorKind::TimedOut));
    #[cfg(not(windows))]
    assert!(
        matches!(error, TransportError::Io(error) if matches!(error.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut))
    );

    peer.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
    client.write_all(&[42]).unwrap();
    peer.read_exact(&mut byte).unwrap();
    assert_eq!(byte, [42]);
}

#[test]
fn failed_connect_returns_the_socket_error() {
    // Reserve a loopback port without listening on it, so no other test can claim it.
    use socket2::{Domain, Protocol, Socket, Type};
    let socket = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP)).unwrap();
    socket.bind(&endpoint().into()).unwrap();
    let result = TcpStream::connect_numeric(
        socket.local_addr().unwrap().as_socket().unwrap(),
        ConnectOptions::new(Duration::from_secs(5)),
        &CancelToken::new(),
    );
    assert!(
        matches!(result, Err(TransportError::Io(error)) if error.kind() == io::ErrorKind::ConnectionRefused)
    );
}
