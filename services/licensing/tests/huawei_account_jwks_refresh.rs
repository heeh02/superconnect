use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use serde_json::json;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use superconnect_license_service_domain::{
    ClockError, HuaweiAccountJwks, HuaweiAccountJwksFetch, HuaweiAccountJwksFetchError,
    HuaweiAccountJwksRefreshConfig, HuaweiAccountJwksRefreshControl, HuaweiAccountJwksRefreshError,
    HuaweiAccountJwksRefreshSupervisor, HuaweiAccountJwksRefreshThreadHandle, UnixClock,
};

const NOW: u64 = 2_000_000_000;

struct Clock(Mutex<VecDeque<Result<u64, ClockError>>>);

impl Clock {
    fn new(values: impl IntoIterator<Item = Result<u64, ClockError>>) -> Self {
        Self(Mutex::new(values.into_iter().collect()))
    }
}

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        self.0
            .lock()
            .unwrap()
            .pop_front()
            .unwrap_or(Err(ClockError::Unavailable))
    }
}

struct Fetcher {
    responses: VecDeque<Result<Vec<u8>, HuaweiAccountJwksFetchError>>,
    drops: Option<Arc<AtomicUsize>>,
}

impl Fetcher {
    fn new(
        responses: impl IntoIterator<Item = Result<Vec<u8>, HuaweiAccountJwksFetchError>>,
    ) -> Self {
        Self {
            responses: responses.into_iter().collect(),
            drops: None,
        }
    }
}

impl HuaweiAccountJwksFetch for Fetcher {
    fn fetch(&mut self) -> Result<Vec<u8>, HuaweiAccountJwksFetchError> {
        self.responses
            .pop_front()
            .unwrap_or(Err(HuaweiAccountJwksFetchError::Unavailable))
    }
}

impl Drop for Fetcher {
    fn drop(&mut self) {
        if let Some(drops) = self.drops.as_ref() {
            drops.fetch_add(1, Ordering::SeqCst);
        }
    }
}

struct Control {
    waits: Mutex<Vec<u64>>,
    stop_on_wait: usize,
}

impl HuaweiAccountJwksRefreshControl for Control {
    fn wait_for_shutdown(&self, seconds: u64) -> bool {
        let mut waits = self.waits.lock().unwrap();
        waits.push(seconds);
        waits.len() >= self.stop_on_wait
    }
}

#[test]
fn unavailable_fetch_retries_then_atomically_replaces_keyset() {
    assert!(HuaweiAccountJwksRefreshConfig::new(299, 60).is_err());
    assert!(HuaweiAccountJwksRefreshConfig::new(3600, 3600).is_err());
    let keys = HuaweiAccountJwks::from_json(&jwks(0x81), NOW - 100).unwrap();
    let mut supervisor = HuaweiAccountJwksRefreshSupervisor::new(
        HuaweiAccountJwksRefreshConfig::new(3600, 60).unwrap(),
        Clock::new([Ok(NOW), Ok(NOW + 60)]),
        Fetcher::new([
            Err(HuaweiAccountJwksFetchError::Unavailable),
            Ok(jwks(0x83)),
        ]),
        keys.clone(),
        Control {
            waits: Mutex::new(Vec::new()),
            stop_on_wait: 3,
        },
    );
    let report = supervisor.run().unwrap();
    assert_eq!(2, report.attempted());
    assert_eq!(1, report.updated());
    assert_eq!(1, report.unavailable());
    assert_eq!(
        vec![3600, 60, 3600],
        *supervisor.control().waits.lock().unwrap()
    );
    assert!(keys.replace_json(&jwks(0x85), NOW + 59).is_err());
}

#[test]
fn rejected_document_and_clock_regression_are_fatal() {
    let keys = HuaweiAccountJwks::from_json(&jwks(0x81), NOW - 100).unwrap();
    let mut rejected = HuaweiAccountJwksRefreshSupervisor::new(
        HuaweiAccountJwksRefreshConfig::new(3600, 60).unwrap(),
        Clock::new([Ok(NOW)]),
        Fetcher::new([Err(HuaweiAccountJwksFetchError::Rejected)]),
        keys.clone(),
        Control {
            waits: Mutex::new(Vec::new()),
            stop_on_wait: usize::MAX,
        },
    );
    assert_eq!(
        HuaweiAccountJwksRefreshError::FetchRejected,
        rejected.run().unwrap_err()
    );

    let mut regressed = HuaweiAccountJwksRefreshSupervisor::new(
        HuaweiAccountJwksRefreshConfig::new(3600, 60).unwrap(),
        Clock::new([Ok(NOW), Ok(NOW - 1)]),
        Fetcher::new([Ok(jwks(0x83)), Ok(jwks(0x85))]),
        keys,
        Control {
            waits: Mutex::new(Vec::new()),
            stop_on_wait: usize::MAX,
        },
    );
    assert_eq!(
        HuaweiAccountJwksRefreshError::ClockRegression,
        regressed.run().unwrap_err()
    );
}

#[test]
fn deployment_thread_shutdown_and_drop_always_join_fetch_owner() {
    let drops = Arc::new(AtomicUsize::new(0));
    let keys = HuaweiAccountJwks::from_json(&jwks(0x81), NOW - 100).unwrap();
    let handle = HuaweiAccountJwksRefreshThreadHandle::start(
        HuaweiAccountJwksRefreshConfig::new(86_400, 60).unwrap(),
        Clock::new([]),
        Fetcher {
            responses: VecDeque::new(),
            drops: Some(drops.clone()),
        },
        keys.clone(),
    )
    .unwrap();
    assert_eq!(0, handle.shutdown_and_join().unwrap().attempted());
    assert_eq!(1, drops.load(Ordering::SeqCst));

    let handle = HuaweiAccountJwksRefreshThreadHandle::start(
        HuaweiAccountJwksRefreshConfig::new(86_400, 60).unwrap(),
        Clock::new([]),
        Fetcher {
            responses: VecDeque::new(),
            drops: Some(drops.clone()),
        },
        keys,
    )
    .unwrap();
    drop(handle);
    assert_eq!(2, drops.load(Ordering::SeqCst));
}

fn jwks(modulus_byte: u8) -> Vec<u8> {
    let mut modulus = vec![modulus_byte; 256];
    modulus[255] |= 1;
    serde_json::to_vec(&json!({
        "keys": [{
            "kty": "RSA",
            "use": "sig",
            "alg": "RS256",
            "kid": format!("key-{modulus_byte:02x}"),
            "n": URL_SAFE_NO_PAD.encode(modulus),
            "e": "AQAB"
        }]
    }))
    .unwrap()
}
