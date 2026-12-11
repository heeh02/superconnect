//! Rustls-only production listener with bounded request ingress and joined shutdown.

use axum::Router;
use axum_server::tls_rustls::RustlsConfig;
use axum_server::Handle;
use hyper_util::rt::TokioTimer;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use rustls::ServerConfig;
use std::net::SocketAddr;
use std::sync::{mpsc, Arc};
use std::thread::{self, JoinHandle};
use std::time::Duration;
use tower_http::timeout::{RequestBodyDeadlineLayer, RequestBodyTimeoutLayer};
use zeroize::Zeroizing;

const MAX_CERTIFICATE_CHAIN_BYTES: usize = 128 * 1024;
const MAX_PRIVATE_KEY_BYTES: usize = 32 * 1024;
const MIN_HEADER_TIMEOUT_SECONDS: u64 = 1;
const MAX_HEADER_TIMEOUT_SECONDS: u64 = 30;
const MIN_BODY_TIMEOUT_SECONDS: u64 = 1;
const MAX_BODY_TIMEOUT_SECONDS: u64 = 60;
const MAX_BODY_DEADLINE_SECONDS: u64 = 120;
const MIN_GRACEFUL_SHUTDOWN_SECONDS: u64 = 1;
const MAX_GRACEFUL_SHUTDOWN_SECONDS: u64 = 120;
const HTTPS_THREAD_NAME: &str = "sc-license-https";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseHttpsSecretError {
    Unavailable,
    Rejected,
}

pub trait LicenseHttpsTlsSecretProvider: Send + Sync {
    fn load_certificate_chain_der(&self) -> Result<Vec<Vec<u8>>, LicenseHttpsSecretError>;

    fn load_private_key_pkcs8_der(&self) -> Result<Zeroizing<Vec<u8>>, LicenseHttpsSecretError>;
}

/// Load and validate the provider-owned TLS material without binding a listener.
pub fn validate_license_https_tls(
    secrets: &impl LicenseHttpsTlsSecretProvider,
) -> Result<(), LicenseHttpsServerError> {
    let _ = load_tls_config(secrets)?;
    Ok(())
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseHttpsConfigurationError {
    HeaderTimeout,
    BodyIdleTimeout,
    BodyDeadline,
    GracefulShutdown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LicenseHttpsConfiguration {
    bind_address: SocketAddr,
    header_timeout_seconds: u64,
    body_idle_timeout_seconds: u64,
    body_deadline_seconds: u64,
    graceful_shutdown_seconds: u64,
}

impl LicenseHttpsConfiguration {
    pub fn new(
        bind_address: SocketAddr,
        header_timeout_seconds: u64,
        body_idle_timeout_seconds: u64,
        body_deadline_seconds: u64,
        graceful_shutdown_seconds: u64,
    ) -> Result<Self, LicenseHttpsConfigurationError> {
        if !(MIN_HEADER_TIMEOUT_SECONDS..=MAX_HEADER_TIMEOUT_SECONDS)
            .contains(&header_timeout_seconds)
        {
            return Err(LicenseHttpsConfigurationError::HeaderTimeout);
        }
        if !(MIN_BODY_TIMEOUT_SECONDS..=MAX_BODY_TIMEOUT_SECONDS)
            .contains(&body_idle_timeout_seconds)
        {
            return Err(LicenseHttpsConfigurationError::BodyIdleTimeout);
        }
        if body_deadline_seconds < body_idle_timeout_seconds
            || body_deadline_seconds > MAX_BODY_DEADLINE_SECONDS
        {
            return Err(LicenseHttpsConfigurationError::BodyDeadline);
        }
        if !(MIN_GRACEFUL_SHUTDOWN_SECONDS..=MAX_GRACEFUL_SHUTDOWN_SECONDS)
            .contains(&graceful_shutdown_seconds)
        {
            return Err(LicenseHttpsConfigurationError::GracefulShutdown);
        }
        Ok(Self {
            bind_address,
            header_timeout_seconds,
            body_idle_timeout_seconds,
            body_deadline_seconds,
            graceful_shutdown_seconds,
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseHttpsServerError {
    SecretUnavailable,
    SecretRejected,
    Tls,
    Runtime,
    Bind,
    Server,
    WorkerPanicked,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct LicenseHttpsShutdownReport {
    remaining_connections: usize,
}

impl LicenseHttpsShutdownReport {
    pub fn remaining_connections(&self) -> usize {
        self.remaining_connections
    }
}

pub struct LicenseHttpsServerHandle {
    local_address: SocketAddr,
    server: Handle<SocketAddr>,
    graceful_shutdown: Duration,
    join: Option<JoinHandle<Result<(), LicenseHttpsServerError>>>,
}

impl LicenseHttpsServerHandle {
    pub fn local_address(&self) -> SocketAddr {
        self.local_address
    }

    pub fn connection_count(&self) -> usize {
        self.server.connection_count()
    }

    pub fn is_finished(&self) -> bool {
        self.join.as_ref().is_none_or(JoinHandle::is_finished)
    }

    pub fn shutdown_and_join(
        mut self,
    ) -> Result<LicenseHttpsShutdownReport, LicenseHttpsServerError> {
        self.server.graceful_shutdown(Some(self.graceful_shutdown));
        self.join_inner()?;
        Ok(LicenseHttpsShutdownReport {
            remaining_connections: self.server.connection_count(),
        })
    }

    fn join_inner(&mut self) -> Result<(), LicenseHttpsServerError> {
        let Some(join) = self.join.take() else {
            return Err(LicenseHttpsServerError::WorkerPanicked);
        };
        match join.join() {
            Ok(result) => result,
            Err(_) => Err(LicenseHttpsServerError::WorkerPanicked),
        }
    }
}

impl Drop for LicenseHttpsServerHandle {
    fn drop(&mut self) {
        self.server.graceful_shutdown(Some(self.graceful_shutdown));
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

pub fn start_license_https_server(
    router: Router,
    configuration: LicenseHttpsConfiguration,
    secrets: &impl LicenseHttpsTlsSecretProvider,
) -> Result<LicenseHttpsServerHandle, LicenseHttpsServerError> {
    let tls = load_tls_config(secrets)?;

    let server = Handle::new();
    let worker_server = server.clone();
    let graceful_shutdown = Duration::from_secs(configuration.graceful_shutdown_seconds);
    let (ready_sender, ready_receiver) = mpsc::sync_channel(1);
    let join = thread::Builder::new()
        .name(HTTPS_THREAD_NAME.to_owned())
        .spawn(move || run_server(router, configuration, tls, worker_server, ready_sender))
        .map_err(|_| LicenseHttpsServerError::Runtime)?;

    match ready_receiver.recv() {
        Ok(Ok(local_address)) => Ok(LicenseHttpsServerHandle {
            local_address,
            server,
            graceful_shutdown,
            join: Some(join),
        }),
        Ok(Err(error)) => {
            let _ = join.join();
            Err(error)
        }
        Err(_) => match join.join() {
            Ok(Err(error)) => Err(error),
            _ => Err(LicenseHttpsServerError::WorkerPanicked),
        },
    }
}

fn run_server(
    router: Router,
    configuration: LicenseHttpsConfiguration,
    tls: RustlsConfig,
    handle: Handle<SocketAddr>,
    ready: mpsc::SyncSender<Result<SocketAddr, LicenseHttpsServerError>>,
) -> Result<(), LicenseHttpsServerError> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .map_err(|_| LicenseHttpsServerError::Runtime)?;
    runtime.block_on(async move {
        let router = router
            .layer(RequestBodyTimeoutLayer::new(Duration::from_secs(
                configuration.body_idle_timeout_seconds,
            )))
            .layer(RequestBodyDeadlineLayer::new(Duration::from_secs(
                configuration.body_deadline_seconds,
            )));
        let mut server = axum_server::bind_rustls(configuration.bind_address, tls)
            .http1_only()
            .handle(handle.clone());
        server
            .http_builder()
            .http1()
            .header_read_timeout(Duration::from_secs(configuration.header_timeout_seconds))
            .timer(TokioTimer::default())
            .keep_alive(false);
        let task = tokio::spawn(server.serve(router.into_make_service()));
        let Some(local_address) = handle.listening().await else {
            let _ = ready.send(Err(LicenseHttpsServerError::Bind));
            return task
                .await
                .map_err(|_| LicenseHttpsServerError::WorkerPanicked)?
                .map_err(|_| LicenseHttpsServerError::Bind);
        };
        if ready.send(Ok(local_address)).is_err() {
            handle.shutdown();
        }
        task.await
            .map_err(|_| LicenseHttpsServerError::WorkerPanicked)?
            .map_err(|_| LicenseHttpsServerError::Server)
    })
}

fn load_tls_config(
    secrets: &impl LicenseHttpsTlsSecretProvider,
) -> Result<RustlsConfig, LicenseHttpsServerError> {
    let certificate_chain = secrets
        .load_certificate_chain_der()
        .map_err(map_secret_error)?;
    let mut private_key = secrets
        .load_private_key_pkcs8_der()
        .map_err(map_secret_error)?;
    let certificate_bytes = certificate_chain
        .iter()
        .try_fold(0_usize, |total, certificate| {
            total.checked_add(certificate.len())
        })
        .ok_or(LicenseHttpsServerError::SecretRejected)?;
    if certificate_chain.is_empty()
        || certificate_chain.len() > 8
        || certificate_bytes > MAX_CERTIFICATE_CHAIN_BYTES
        || certificate_chain.iter().any(Vec::is_empty)
        || private_key.is_empty()
        || private_key.len() > MAX_PRIVATE_KEY_BYTES
    {
        return Err(LicenseHttpsServerError::SecretRejected);
    }
    build_tls_config(certificate_chain, std::mem::take(&mut *private_key))
}

fn build_tls_config(
    certificate_chain: Vec<Vec<u8>>,
    private_key_pkcs8: Vec<u8>,
) -> Result<RustlsConfig, LicenseHttpsServerError> {
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let builder = ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13, &rustls::version::TLS12])
        .map_err(|_| LicenseHttpsServerError::Tls)?;
    let certificates = certificate_chain
        .into_iter()
        .map(CertificateDer::from)
        .collect();
    let private_key = PrivateKeyDer::from(PrivatePkcs8KeyDer::from(private_key_pkcs8));
    let mut configuration = builder
        .with_no_client_auth()
        .with_single_cert(certificates, private_key)
        .map_err(|_| LicenseHttpsServerError::Tls)?;
    configuration.alpn_protocols = vec![b"http/1.1".to_vec()];
    Ok(RustlsConfig::from_config(Arc::new(configuration)))
}

fn map_secret_error(error: LicenseHttpsSecretError) -> LicenseHttpsServerError {
    match error {
        LicenseHttpsSecretError::Unavailable => LicenseHttpsServerError::SecretUnavailable,
        LicenseHttpsSecretError::Rejected => LicenseHttpsServerError::SecretRejected,
    }
}
