use superconnect_license_service_domain::{
    start_huawei_account_authentication, HuaweiAccountJwksRefreshConfig, SystemUnixClock,
};

fn main() {
    let configuration = HuaweiAccountJwksRefreshConfig::new(6 * 60 * 60, 60)
        .expect("fixed JWKS refresh configuration must be valid");
    let runtime = start_huawei_account_authentication(
        "superconnect-jwks-connectivity-probe".to_owned(),
        SystemUnixClock,
        configuration,
    )
    .expect("fixed Huawei Account Kit JWKS endpoint must fetch and validate");
    let (_authenticator, refresh) = runtime.into_parts();
    let report = refresh
        .shutdown_and_join()
        .expect("refresh thread must stop and join");
    assert_eq!(0, report.attempted());
    println!(
        "huawei_account_jwks_probe:PASS:fixed-https-endpoint:initial-fetch-validated:refresh-thread-joined"
    );
}
