use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use rcgen::{CertificateParams, KeyPair};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use superconnect_license_service_domain::{
    build_direct_service_from_files, DirectServiceProductionConfiguration, DirectServiceSecretFiles,
};

const SUPPORTER_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578c";
const ALL_DEVICE_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578d";

#[test]
fn production_files_build_service_and_check_mode_prints_only_public_digests() {
    let root = temporary_root();
    let secrets = root.join("secrets");
    fs::create_dir_all(&secrets).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&secrets, fs::Permissions::from_mode(0o700)).unwrap();
        fs::set_permissions(&secrets, fs::Permissions::from_mode(0o755)).unwrap();
        assert!(DirectServiceSecretFiles::new(secrets.clone()).is_err());
        fs::set_permissions(&secrets, fs::Permissions::from_mode(0o700)).unwrap();
    }
    write_private_file(&secrets.join("paddle-api-key"), b"re_paddle_fixture");
    write_private_file(
        &secrets.join("paddle-notification-secret"),
        b"pdl_ntfset_test_secret",
    );
    write_private_file(&secrets.join("resend-api-key"), b"re_resend_fixture");
    write_private_file(&secrets.join("email-activation-hmac-key.bin"), &[0x61; 32]);
    write_private_file(&secrets.join("license-signing-scalar.bin"), &[0x08; 32]);

    let key = KeyPair::generate().unwrap();
    let certificate = CertificateParams::new(vec!["127.0.0.1".to_owned()])
        .unwrap()
        .self_signed(&key)
        .unwrap();
    write_private_file(
        &secrets.join("tls-certificate-chain.pem"),
        pem("CERTIFICATE", certificate.der().as_ref()).as_bytes(),
    );
    write_private_file(
        &secrets.join("tls-private-key-pkcs8.pem"),
        pem("PRIVATE KEY", &key.serialize_der()).as_bytes(),
    );

    let database_path = root.join("license.sqlite3");
    let config_path = root.join("direct-service.json");
    let config_bytes = configuration_json(&database_path, &secrets);
    let mut invalid_issuer = config_bytes.clone();
    invalid_issuer = invalid_issuer.replace(
        "https://license.superconnect.app",
        "https://license.superconnect.TEST",
    );
    assert!(DirectServiceProductionConfiguration::from_json(invalid_issuer.as_bytes()).is_err());
    let mut invalid_sender = config_bytes.clone();
    invalid_sender = invalid_sender.replace("no-reply@superconnect.app", "no-reply@example.com");
    assert!(DirectServiceProductionConfiguration::from_json(invalid_sender.as_bytes()).is_err());
    fs::write(&config_path, config_bytes).unwrap();
    let configuration =
        DirectServiceProductionConfiguration::from_json(&fs::read(&config_path).unwrap()).unwrap();
    let secret_files =
        DirectServiceSecretFiles::new(configuration.secret_directory().to_owned()).unwrap();
    let valid_private_key = fs::read(secrets.join("tls-private-key-pkcs8.pem")).unwrap();
    let wrong_key = KeyPair::generate().unwrap();
    write_private_file(
        &secrets.join("tls-private-key-pkcs8.pem"),
        pem("PRIVATE KEY", &wrong_key.serialize_der()).as_bytes(),
    );
    assert!(build_direct_service_from_files(&configuration, &secret_files).is_err());
    write_private_file(
        &secrets.join("tls-private-key-pkcs8.pem"),
        &valid_private_key,
    );
    let (_router, _https, verification_key, configuration_sha256, _worker) =
        build_direct_service_from_files(&configuration, &secret_files).unwrap();
    assert_eq!(verification_key.len(), 65);
    assert!(configuration_sha256.iter().any(|byte| *byte != 0));

    let binary = production_binary();
    let output = Command::new(&binary)
        .arg("--check")
        .arg(&config_path)
        .output()
        .unwrap();
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).unwrap();
    assert_eq!(stdout.split_whitespace().count(), 2);
    assert!(stdout.starts_with("config_sha256="));
    assert!(stdout.contains("verification_key_sha256="));
    assert!(!stdout.contains("re_paddle_fixture"));
    assert!(!stdout.contains("re_resend_fixture"));
    assert!(output.stderr.is_empty());

    fs::remove_file(secrets.join("paddle-notification-secret")).unwrap();
    let missing_notification_secret = Command::new(&binary)
        .arg("--check")
        .arg(&config_path)
        .output()
        .unwrap();
    assert!(!missing_notification_secret.status.success());
    assert!(missing_notification_secret.stdout.is_empty());
    assert_eq!(
        String::from_utf8(missing_notification_secret.stderr).unwrap(),
        "superconnect-license-service:composition-invalid\n"
    );
    cleanup(&root);
}

fn production_binary() -> PathBuf {
    if let Some(path) = std::env::var_os("CARGO_BIN_EXE_superconnect-license-service") {
        return path.into();
    }
    let test = std::env::current_exe().expect("integration test executable");
    let profile = test
        .parent()
        .and_then(Path::parent)
        .expect("Cargo target profile");
    let name = if cfg!(windows) {
        "superconnect-license-service.exe"
    } else {
        "superconnect-license-service"
    };
    let binary = profile.join(name);
    assert!(
        binary.is_file(),
        "production binary was not built: {}",
        binary.display()
    );
    binary
}

fn configuration_json(database_path: &Path, secrets: &Path) -> String {
    format!(
        r#"{{
          "contract": "SC-DIRECT-SERVICE-PRODUCTION-v1",
          "issuer": "https://license.superconnect.app",
          "keyId": "license-key-1",
          "bindAddress": "127.0.0.1:8443",
          "headerTimeoutSeconds": 2,
          "bodyIdleTimeoutSeconds": 2,
          "bodyDeadlineSeconds": 5,
          "gracefulShutdownSeconds": 3,
          "databasePath": "{}",
          "allowedAudiences": ["com.superconnect.test"],
          "challengeLifetimeSeconds": 120,
          "rateLimitMaximumRequests": 100,
          "rateLimitWindowSeconds": 60,
          "licenseMaximumBlockingOperations": 4,
          "emailMaximumBlockingOperations": 4,
          "supporterPriceId": "{SUPPORTER_PRICE_ID}",
          "allDevicePriceId": "{ALL_DEVICE_PRICE_ID}",
          "supporterPriceObservationSha256": "{}",
          "allDevicePriceObservationSha256": "{}",
          "paddleClientToken": "live_checkout_token_fixture",
          "senderAddress": "no-reply@superconnect.app",
          "senderName": "Superconnect",
          "secretDirectory": "{}"
        }}"#,
        database_path.display(),
        "71".repeat(32),
        "72".repeat(32),
        secrets.display(),
    )
}

fn pem(label: &str, der: &[u8]) -> String {
    format!(
        "-----BEGIN {label}-----\n{}\n-----END {label}-----\n",
        STANDARD.encode(der)
    )
}

fn write_private_file(path: &Path, bytes: &[u8]) {
    fs::write(path, bytes).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o600)).unwrap();
    }
}

fn temporary_root() -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    std::env::temp_dir().join(format!(
        "superconnect-direct-service-binary-{}-{nanos}",
        std::process::id()
    ))
}

fn cleanup(root: &Path) {
    let _ = fs::remove_dir_all(root);
}
