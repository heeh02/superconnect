use sha2::{Digest, Sha256};
use std::env;
use std::fs;
use std::path::PathBuf;
use superconnect_license_service_domain::{
    build_direct_service_from_files, start_license_https_server,
    DirectServiceProductionConfiguration, DirectServiceSecretFiles,
};

const USAGE_EXIT: i32 = 64;
const FAILURE_EXIT: i32 = 1;

fn main() {
    std::process::exit(run());
}

fn run() -> i32 {
    let (check_only, configuration_path) = match arguments() {
        Some(value) => value,
        None => {
            eprintln!("usage: superconnect-license-service [--check] CONFIG");
            return USAGE_EXIT;
        }
    };
    let bytes = match fs::read(&configuration_path) {
        Ok(value) => value,
        Err(_) => return fail("configuration-read"),
    };
    let configuration = match DirectServiceProductionConfiguration::from_json(&bytes) {
        Ok(value) => value,
        Err(_) => return fail("configuration-invalid"),
    };
    let secrets = match DirectServiceSecretFiles::new(configuration.secret_directory().to_owned()) {
        Ok(value) => value,
        Err(_) => return fail("secrets-directory-invalid"),
    };
    let (router, https, verification_key, configuration_sha256, notification_worker) =
        match build_direct_service_from_files(&configuration, &secrets) {
            Ok(value) => value,
            Err(_) => return fail("composition-invalid"),
        };
    if check_only {
        println!(
            "config_sha256={} verification_key_sha256={}",
            hex(&configuration_sha256),
            hex(&Sha256::digest(verification_key)),
        );
        drop(notification_worker);
        return 0;
    }
    let server = match start_license_https_server(router, https, &secrets) {
        Ok(value) => value,
        Err(_) => return fail("https-start-failed"),
    };
    let notification_worker = match notification_worker.start() {
        Ok(value) => value,
        Err(_) => {
            drop(server);
            return fail("paddle-notification-worker-start-failed");
        }
    };
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(value) => value,
        Err(_) => {
            drop(server);
            return fail("signal-runtime-failed");
        }
    };
    if runtime.block_on(wait_for_shutdown()).is_err() {
        drop(server);
        return fail("signal-wait-failed");
    }
    let server_result = server.shutdown_and_join();
    let worker_result = notification_worker.shutdown_and_join();
    match (server_result, worker_result) {
        (Ok(_), Ok(())) => 0,
        (Err(_), _) => fail("https-shutdown-failed"),
        (_, Err(_)) => fail("paddle-notification-worker-shutdown-failed"),
    }
}

fn arguments() -> Option<(bool, PathBuf)> {
    let args: Vec<_> = env::args_os().collect();
    match args.len() {
        2 => Some((false, args[1].clone().into())),
        3 if args[1] == "--check" => Some((true, args[2].clone().into())),
        _ => None,
    }
}

async fn wait_for_shutdown() -> Result<(), ()> {
    #[cfg(unix)]
    {
        let mut terminate =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                .map_err(|_| ())?;
        tokio::select! {
            result = tokio::signal::ctrl_c() => result.map_err(|_| ()),
            _ = terminate.recv() => Ok(()),
        }
    }
    #[cfg(not(unix))]
    {
        tokio::signal::ctrl_c().await.map_err(|_| ())
    }
}

fn fail(code: &str) -> i32 {
    eprintln!("superconnect-license-service:{code}");
    FAILURE_EXIT
}

fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut result = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        result.push(DIGITS[(byte >> 4) as usize] as char);
        result.push(DIGITS[(byte & 0x0f) as usize] as char);
    }
    result
}
