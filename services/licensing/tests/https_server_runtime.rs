use axum::routing::get;
use axum::routing::post;
use axum::Router;
use rcgen::{CertificateParams, KeyPair};
use reqwest::blocking::Client;
use reqwest::Certificate;
use rustls::pki_types::{CertificateDer, ServerName};
use rustls::{ClientConfig, ClientConnection, RootCertStore, StreamOwned};
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;
use superconnect_license_service_domain::{
    start_license_https_server, LicenseHttpsConfiguration, LicenseHttpsSecretError,
    LicenseHttpsTlsSecretProvider,
};
use zeroize::Zeroizing;

#[derive(Clone)]
struct Secrets {
    certificate_der: Vec<u8>,
    private_key_der: Zeroizing<Vec<u8>>,
    certificate_loads: Arc<AtomicUsize>,
    key_loads: Arc<AtomicUsize>,
}

impl LicenseHttpsTlsSecretProvider for Secrets {
    fn load_certificate_chain_der(&self) -> Result<Vec<Vec<u8>>, LicenseHttpsSecretError> {
        self.certificate_loads.fetch_add(1, Ordering::SeqCst);
        Ok(vec![self.certificate_der.clone()])
    }

    fn load_private_key_pkcs8_der(&self) -> Result<Zeroizing<Vec<u8>>, LicenseHttpsSecretError> {
        self.key_loads.fetch_add(1, Ordering::SeqCst);
        Ok(self.private_key_der.clone())
    }
}

#[test]
fn rustls_only_server_serves_https_rejects_plaintext_and_gracefully_joins() {
    let (secrets, root_certificate) = secrets();
    let configuration = LicenseHttpsConfiguration::new(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        2,
        2,
        5,
        3,
    )
    .unwrap();
    let router = Router::new().route("/health", get(|| async { "healthy" }));
    let server = start_license_https_server(router, configuration, &secrets).unwrap();
    let address = server.local_address();
    assert_eq!(1, secrets.certificate_loads.load(Ordering::SeqCst));
    assert_eq!(1, secrets.key_loads.load(Ordering::SeqCst));

    let certificate = Certificate::from_der(&root_certificate).unwrap();
    let client = Client::builder()
        .add_root_certificate(certificate)
        .no_proxy()
        .connect_timeout(Duration::from_secs(2))
        .timeout(Duration::from_secs(5))
        .build()
        .unwrap();
    let response = client
        .get(format!("https://{address}/health"))
        .send()
        .unwrap();
    assert_eq!(200, response.status().as_u16());
    assert_eq!("healthy", response.text().unwrap());
    assert!(Client::builder()
        .no_proxy()
        .timeout(Duration::from_secs(2))
        .build()
        .unwrap()
        .get(format!("http://{address}/health"))
        .send()
        .is_err());

    assert_eq!(
        0,
        server.shutdown_and_join().unwrap().remaining_connections()
    );
    assert!(TcpStream::connect_timeout(&address, Duration::from_millis(250)).is_err());
}

#[test]
fn configuration_and_drop_fail_closed_without_detached_listener() {
    assert!(LicenseHttpsConfiguration::new(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        0,
        2,
        5,
        3,
    )
    .is_err());
    assert!(LicenseHttpsConfiguration::new(
        SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
        2,
        5,
        4,
        3,
    )
    .is_err());

    let (secrets, _) = secrets();
    let server = start_license_https_server(
        Router::new().route("/health", get(|| async { "healthy" })),
        LicenseHttpsConfiguration::new(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            2,
            2,
            5,
            3,
        )
        .unwrap(),
        &secrets,
    )
    .unwrap();
    let address = server.local_address();
    drop(server);
    assert!(TcpStream::connect_timeout(&address, Duration::from_millis(250)).is_err());
}

#[test]
fn header_and_body_deadlines_terminate_slow_tls_clients() {
    let (secrets, root_certificate) = secrets();
    let server = start_license_https_server(
        Router::new()
            .route("/health", get(|| async { "healthy" }))
            .route(
                "/echo",
                post(|body: axum::body::Bytes| async move { body.len().to_string() }),
            ),
        LicenseHttpsConfiguration::new(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            1,
            1,
            2,
            3,
        )
        .unwrap(),
        &secrets,
    )
    .unwrap();
    let address = server.local_address();

    let mut incomplete_header = tls_stream(address, &root_certificate);
    incomplete_header
        .write_all(b"GET /health HTTP/1.1\r\nHost: 127.0.0.1")
        .unwrap();
    incomplete_header.flush().unwrap();
    std::thread::sleep(Duration::from_millis(1500));
    assert_closed_or_non_success(&mut incomplete_header);

    let mut incomplete_body = tls_stream(address, &root_certificate);
    incomplete_body
        .write_all(
            b"POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/octet-stream\r\nContent-Length: 10\r\n\r\nx",
        )
        .unwrap();
    incomplete_body.flush().unwrap();
    std::thread::sleep(Duration::from_millis(1500));
    assert_closed_or_non_success(&mut incomplete_body);

    server.shutdown_and_join().unwrap();
}

fn tls_stream(
    address: SocketAddr,
    root_certificate: &[u8],
) -> StreamOwned<ClientConnection, TcpStream> {
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let builder = ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13, &rustls::version::TLS12])
        .unwrap();
    let mut roots = RootCertStore::empty();
    roots
        .add(CertificateDer::from(root_certificate.to_vec()))
        .unwrap();
    let mut configuration = builder.with_root_certificates(roots).with_no_client_auth();
    configuration.alpn_protocols = vec![b"http/1.1".to_vec()];
    let connection = ClientConnection::new(
        Arc::new(configuration),
        ServerName::IpAddress(Ipv4Addr::LOCALHOST.into()),
    )
    .unwrap();
    let stream = TcpStream::connect_timeout(&address, Duration::from_secs(2)).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(3)))
        .unwrap();
    StreamOwned::new(connection, stream)
}

fn assert_closed_or_non_success(stream: &mut StreamOwned<ClientConnection, TcpStream>) {
    let mut response = [0_u8; 512];
    match stream.read(&mut response) {
        Ok(0) => {}
        Ok(length) => assert!(
            !String::from_utf8_lossy(&response[..length]).contains(" 200 "),
            "slow request unexpectedly succeeded"
        ),
        Err(error) => assert!(
            !matches!(
                error.kind(),
                std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
            ),
            "slow request was still open after its deadline"
        ),
    }
}

fn secrets() -> (Secrets, Vec<u8>) {
    let key = KeyPair::generate().unwrap();
    let certificate = CertificateParams::new(vec!["127.0.0.1".to_owned()])
        .unwrap()
        .self_signed(&key)
        .unwrap();
    let certificate_der = certificate.der().to_vec();
    let private_key_der = Zeroizing::new(key.serialize_der());
    (
        Secrets {
            certificate_der: certificate_der.clone(),
            private_key_der,
            certificate_loads: Arc::new(AtomicUsize::new(0)),
            key_loads: Arc::new(AtomicUsize::new(0)),
        },
        certificate_der,
    )
}
