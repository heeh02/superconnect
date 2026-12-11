//! Production Huawei Account Kit JWKS fetch and refresh lifecycle.

use crate::{
    ClockError, HuaweiAccountClientId, HuaweiAccountConfigurationError,
    HuaweiAccountIdTokenAuthenticator, HuaweiAccountJwks, UnixClock,
};
use reqwest::blocking::{Client, Response};
use reqwest::header::{ACCEPT, CONTENT_LENGTH, CONTENT_TYPE, USER_AGENT};
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use std::io::Read;
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;
use zeroize::Zeroizing;

const HUAWEI_ACCOUNT_JWKS_URL: &str = "https://oauth-login.cloud.huawei.com/oauth2/v3/certs";
const MAX_JWKS_RESPONSE_BYTES: usize = 64 * 1024;
const MIN_REFRESH_SECONDS: u64 = 5 * 60;
const MAX_REFRESH_SECONDS: u64 = 24 * 60 * 60;
const MIN_RETRY_SECONDS: u64 = 1;
const MAX_RETRY_SECONDS: u64 = 60 * 60;
const REFRESH_THREAD_NAME: &str = "sc-huawei-account-jwks";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountJwksFetchError {
    Unavailable,
    Rejected,
}

pub trait HuaweiAccountJwksFetch: Send + 'static {
    fn fetch(&mut self) -> Result<Vec<u8>, HuaweiAccountJwksFetchError>;
}

pub struct HuaweiAccountJwksTransport {
    client: Client,
}

impl HuaweiAccountJwksTransport {
    pub fn new() -> Result<Self, HuaweiAccountJwksFetchError> {
        let client = Client::builder()
            .https_only(true)
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .redirect(Policy::none())
            .no_proxy()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(20))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|_| HuaweiAccountJwksFetchError::Unavailable)?;
        Ok(Self { client })
    }
}

impl HuaweiAccountJwksFetch for HuaweiAccountJwksTransport {
    fn fetch(&mut self) -> Result<Vec<u8>, HuaweiAccountJwksFetchError> {
        let response = self
            .client
            .get(HUAWEI_ACCOUNT_JWKS_URL)
            .header(ACCEPT, "application/json")
            .header(USER_AGENT, "Superconnect-License-Service/1")
            .send()
            .map_err(|_| HuaweiAccountJwksFetchError::Unavailable)?;
        read_jwks_response(response)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountJwksRefreshConfigurationError {
    RefreshInterval,
    RetryInterval,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct HuaweiAccountJwksRefreshConfig {
    refresh_seconds: u64,
    retry_seconds: u64,
}

impl HuaweiAccountJwksRefreshConfig {
    pub fn new(
        refresh_seconds: u64,
        retry_seconds: u64,
    ) -> Result<Self, HuaweiAccountJwksRefreshConfigurationError> {
        if !(MIN_REFRESH_SECONDS..=MAX_REFRESH_SECONDS).contains(&refresh_seconds) {
            return Err(HuaweiAccountJwksRefreshConfigurationError::RefreshInterval);
        }
        if !(MIN_RETRY_SECONDS..=MAX_RETRY_SECONDS).contains(&retry_seconds)
            || retry_seconds >= refresh_seconds
        {
            return Err(HuaweiAccountJwksRefreshConfigurationError::RetryInterval);
        }
        Ok(Self {
            refresh_seconds,
            retry_seconds,
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountJwksRefreshError {
    ClockUnavailable,
    ClockRegression,
    FetchRejected,
    KeySet(HuaweiAccountConfigurationError),
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct HuaweiAccountJwksRefreshReport {
    attempted: u64,
    updated: u64,
    unavailable: u64,
}

impl HuaweiAccountJwksRefreshReport {
    pub fn attempted(&self) -> u64 {
        self.attempted
    }

    pub fn updated(&self) -> u64 {
        self.updated
    }

    pub fn unavailable(&self) -> u64 {
        self.unavailable
    }
}

pub trait HuaweiAccountJwksRefreshControl: Send + Sync + 'static {
    fn wait_for_shutdown(&self, seconds: u64) -> bool;
}

pub struct HuaweiAccountJwksRefreshSupervisor<C, F, K> {
    configuration: HuaweiAccountJwksRefreshConfig,
    clock: C,
    fetcher: F,
    keys: HuaweiAccountJwks,
    control: K,
}

impl<C, F, K> HuaweiAccountJwksRefreshSupervisor<C, F, K>
where
    C: UnixClock,
    F: HuaweiAccountJwksFetch,
    K: HuaweiAccountJwksRefreshControl,
{
    pub fn new(
        configuration: HuaweiAccountJwksRefreshConfig,
        clock: C,
        fetcher: F,
        keys: HuaweiAccountJwks,
        control: K,
    ) -> Self {
        Self {
            configuration,
            clock,
            fetcher,
            keys,
            control,
        }
    }

    pub fn control(&self) -> &K {
        &self.control
    }

    pub fn run(&mut self) -> Result<HuaweiAccountJwksRefreshReport, HuaweiAccountJwksRefreshError> {
        let mut report = HuaweiAccountJwksRefreshReport::default();
        let mut delay = self.configuration.refresh_seconds;
        let mut last_now = None;
        loop {
            if self.control.wait_for_shutdown(delay) {
                return Ok(report);
            }
            let now = self.clock.now_unix_seconds().map_err(map_clock_error)?;
            if now == 0 {
                return Err(HuaweiAccountJwksRefreshError::ClockUnavailable);
            }
            if last_now.is_some_and(|previous| now < previous) {
                return Err(HuaweiAccountJwksRefreshError::ClockRegression);
            }
            last_now = Some(now);
            report.attempted = report.attempted.saturating_add(1);
            match self.fetcher.fetch() {
                Ok(bytes) => {
                    self.keys
                        .replace_json(&bytes, now)
                        .map_err(HuaweiAccountJwksRefreshError::KeySet)?;
                    report.updated = report.updated.saturating_add(1);
                    delay = self.configuration.refresh_seconds;
                }
                Err(HuaweiAccountJwksFetchError::Unavailable) => {
                    report.unavailable = report.unavailable.saturating_add(1);
                    delay = self.configuration.retry_seconds;
                }
                Err(HuaweiAccountJwksFetchError::Rejected) => {
                    return Err(HuaweiAccountJwksRefreshError::FetchRejected);
                }
            }
        }
    }
}

fn map_clock_error(_error: ClockError) -> HuaweiAccountJwksRefreshError {
    HuaweiAccountJwksRefreshError::ClockUnavailable
}

#[derive(Clone, Default)]
pub struct HuaweiAccountJwksRefreshShutdown {
    inner: Arc<(Mutex<bool>, Condvar)>,
}

impl HuaweiAccountJwksRefreshShutdown {
    pub fn request_shutdown(&self) {
        let (lock, wake) = &*self.inner;
        match lock.lock() {
            Ok(mut requested) => {
                *requested = true;
                wake.notify_all();
            }
            Err(_) => wake.notify_all(),
        }
    }
}

impl HuaweiAccountJwksRefreshControl for HuaweiAccountJwksRefreshShutdown {
    fn wait_for_shutdown(&self, seconds: u64) -> bool {
        let (lock, wake) = &*self.inner;
        let Ok(requested) = lock.lock() else {
            return true;
        };
        if *requested {
            return true;
        }
        wake.wait_timeout(requested, Duration::from_secs(seconds))
            .map_or(true, |(requested, _)| *requested)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountJwksRefreshThreadError {
    Spawn(std::io::ErrorKind),
    Supervisor(HuaweiAccountJwksRefreshError),
    WorkerPanicked,
}

pub struct HuaweiAccountJwksRefreshThreadHandle {
    shutdown: HuaweiAccountJwksRefreshShutdown,
    join: Option<JoinHandle<Result<HuaweiAccountJwksRefreshReport, HuaweiAccountJwksRefreshError>>>,
}

impl HuaweiAccountJwksRefreshThreadHandle {
    pub fn start<C, F>(
        configuration: HuaweiAccountJwksRefreshConfig,
        clock: C,
        fetcher: F,
        keys: HuaweiAccountJwks,
    ) -> Result<Self, HuaweiAccountJwksRefreshThreadError>
    where
        C: UnixClock,
        F: HuaweiAccountJwksFetch,
    {
        let shutdown = HuaweiAccountJwksRefreshShutdown::default();
        let worker_shutdown = shutdown.clone();
        let join = thread::Builder::new()
            .name(REFRESH_THREAD_NAME.to_owned())
            .spawn(move || {
                HuaweiAccountJwksRefreshSupervisor::new(
                    configuration,
                    clock,
                    fetcher,
                    keys,
                    worker_shutdown,
                )
                .run()
            })
            .map_err(|error| HuaweiAccountJwksRefreshThreadError::Spawn(error.kind()))?;
        Ok(Self {
            shutdown,
            join: Some(join),
        })
    }

    pub fn request_shutdown(&self) {
        self.shutdown.request_shutdown();
    }

    pub fn is_finished(&self) -> bool {
        self.join.as_ref().is_none_or(JoinHandle::is_finished)
    }

    pub fn join(
        mut self,
    ) -> Result<HuaweiAccountJwksRefreshReport, HuaweiAccountJwksRefreshThreadError> {
        self.join_inner()
    }

    pub fn shutdown_and_join(
        mut self,
    ) -> Result<HuaweiAccountJwksRefreshReport, HuaweiAccountJwksRefreshThreadError> {
        self.shutdown.request_shutdown();
        self.join_inner()
    }

    fn join_inner(
        &mut self,
    ) -> Result<HuaweiAccountJwksRefreshReport, HuaweiAccountJwksRefreshThreadError> {
        let Some(join) = self.join.take() else {
            return Err(HuaweiAccountJwksRefreshThreadError::WorkerPanicked);
        };
        match join.join() {
            Ok(Ok(report)) => Ok(report),
            Ok(Err(error)) => Err(HuaweiAccountJwksRefreshThreadError::Supervisor(error)),
            Err(_) => Err(HuaweiAccountJwksRefreshThreadError::WorkerPanicked),
        }
    }
}

impl Drop for HuaweiAccountJwksRefreshThreadHandle {
    fn drop(&mut self) {
        self.shutdown.request_shutdown();
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

pub struct HuaweiAccountAuthenticationRuntime<C> {
    authenticator: HuaweiAccountIdTokenAuthenticator<C>,
    refresh: HuaweiAccountJwksRefreshThreadHandle,
}

impl<C> HuaweiAccountAuthenticationRuntime<C> {
    pub fn into_parts(
        self,
    ) -> (
        HuaweiAccountIdTokenAuthenticator<C>,
        HuaweiAccountJwksRefreshThreadHandle,
    ) {
        (self.authenticator, self.refresh)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HuaweiAccountAuthenticationRuntimeError {
    ClockUnavailable,
    InitialFetch(HuaweiAccountJwksFetchError),
    Account(HuaweiAccountConfigurationError),
    Thread(HuaweiAccountJwksRefreshThreadError),
}

pub fn start_huawei_account_authentication<C>(
    client_id: String,
    clock: C,
    refresh_configuration: HuaweiAccountJwksRefreshConfig,
) -> Result<HuaweiAccountAuthenticationRuntime<C>, HuaweiAccountAuthenticationRuntimeError>
where
    C: UnixClock + Clone,
{
    let client_id = HuaweiAccountClientId::parse(client_id)
        .map_err(HuaweiAccountAuthenticationRuntimeError::Account)?;
    let mut transport = HuaweiAccountJwksTransport::new()
        .map_err(HuaweiAccountAuthenticationRuntimeError::InitialFetch)?;
    let now = clock
        .now_unix_seconds()
        .map_err(|_| HuaweiAccountAuthenticationRuntimeError::ClockUnavailable)?;
    if now == 0 {
        return Err(HuaweiAccountAuthenticationRuntimeError::ClockUnavailable);
    }
    let bytes = transport
        .fetch()
        .map_err(HuaweiAccountAuthenticationRuntimeError::InitialFetch)?;
    let keys = HuaweiAccountJwks::from_json(&bytes, now)
        .map_err(HuaweiAccountAuthenticationRuntimeError::Account)?;
    let authenticator =
        HuaweiAccountIdTokenAuthenticator::from_client_id(client_id, keys.clone(), clock.clone())
            .map_err(HuaweiAccountAuthenticationRuntimeError::Account)?;
    let refresh =
        HuaweiAccountJwksRefreshThreadHandle::start(refresh_configuration, clock, transport, keys)
            .map_err(HuaweiAccountAuthenticationRuntimeError::Thread)?;
    Ok(HuaweiAccountAuthenticationRuntime {
        authenticator,
        refresh,
    })
}

fn read_jwks_response(mut response: Response) -> Result<Vec<u8>, HuaweiAccountJwksFetchError> {
    if response.status() != StatusCode::OK {
        return Err(HuaweiAccountJwksFetchError::Unavailable);
    }
    let content_types = response.headers().get_all(CONTENT_TYPE);
    if content_types.iter().count() != 1
        || !content_types
            .iter()
            .next()
            .and_then(|value| value.to_str().ok())
            .is_some_and(is_json_content_type)
    {
        return Err(HuaweiAccountJwksFetchError::Rejected);
    }
    let content_lengths = response.headers().get_all(CONTENT_LENGTH);
    if content_lengths.iter().count() > 1 {
        return Err(HuaweiAccountJwksFetchError::Rejected);
    }
    if let Some(value) = content_lengths.iter().next() {
        let length = value
            .to_str()
            .ok()
            .and_then(|value| value.parse::<usize>().ok())
            .ok_or(HuaweiAccountJwksFetchError::Rejected)?;
        if length > MAX_JWKS_RESPONSE_BYTES {
            return Err(HuaweiAccountJwksFetchError::Rejected);
        }
    }
    let mut body = Zeroizing::new(Vec::with_capacity(2048));
    response
        .by_ref()
        .take((MAX_JWKS_RESPONSE_BYTES + 1) as u64)
        .read_to_end(&mut body)
        .map_err(|_| HuaweiAccountJwksFetchError::Unavailable)?;
    if body.is_empty() || body.len() > MAX_JWKS_RESPONSE_BYTES {
        return Err(HuaweiAccountJwksFetchError::Rejected);
    }
    Ok(std::mem::take(&mut *body))
}

fn is_json_content_type(value: &str) -> bool {
    value
        .split(';')
        .next()
        .is_some_and(|media_type| media_type.trim().eq_ignore_ascii_case("application/json"))
}
