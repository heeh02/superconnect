import XCTest
import SuperconnectCore
@testable import superconnect_app_standard

final class SystemPermissionsTests: XCTestCase {
    func testAdHocDeniedIsExplainedAsTemporaryPreviewIdentity() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: false,
            accessibility: false,
            infoDictionary: [
                "SuperconnectSigningMode": "ad-hoc",
                "SuperconnectEdition": "standard",
            ]
        )

        XCTAssertEqual(diagnostics.signingMode, .adHoc)
        XCTAssertEqual(diagnostics.screenRecording, .temporaryPreviewIdentity)
        XCTAssertEqual(diagnostics.accessibility, .temporaryPreviewIdentity)
        XCTAssertTrue(diagnostics.isTemporaryPreview)
        XCTAssertTrue(diagnostics.hasTemporaryPreviewDenial)
        XCTAssertEqual(diagnostics.installedApplicationPath, "/Applications/Superconnect.app")
    }

    func testInternalRootIdentityUsesItsOwnInstalledApplicationPath() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: false,
            accessibility: false,
            infoDictionary: [
                "CFBundleIdentifier": "com.superconnect.root",
                "SuperconnectEdition": "internal-root",
                "SuperconnectSigningMode": "apple-team",
            ]
        )

        XCTAssertEqual(diagnostics.signingMode, .appleTeam)
        XCTAssertEqual(diagnostics.screenRecording, .denied)
        XCTAssertEqual(diagnostics.accessibility, .denied)
        XCTAssertFalse(diagnostics.isTemporaryPreview)
        XCTAssertEqual(diagnostics.installedApplicationPath, "/Applications/superconnect_root.app")
    }

    func testSignedDeniedContinuesToReportDeniedPreflight() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: false,
            accessibility: false,
            infoDictionary: ["SuperconnectSigningMode": "apple-team"]
        )

        XCTAssertEqual(diagnostics.signingMode, .appleTeam)
        XCTAssertEqual(diagnostics.screenRecording, .denied)
        XCTAssertEqual(diagnostics.accessibility, .denied)
        XCTAssertFalse(diagnostics.isTemporaryPreview)
        XCTAssertFalse(diagnostics.hasTemporaryPreviewDenial)

        let unknown = SystemPermissions.identityDiagnostics(
            screenRecording: false,
            accessibility: false,
            infoDictionary: [:]
        )
        XCTAssertEqual(unknown.signingMode, .unknown)
        XCTAssertEqual(unknown.screenRecording, .denied)
        XCTAssertFalse(unknown.hasTemporaryPreviewDenial)
    }

    func testUnknownProbeIsNotReportedAsDenied() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: true,
            accessibility: true,
            infoDictionary: ["SuperconnectSigningMode": "apple-team"],
            applicationPath: "/tmp/current/Superconnect.app",
            permissionObservationAuthority: .unknown
        )

        XCTAssertEqual(diagnostics.screenRecording, .unknown)
        XCTAssertEqual(diagnostics.accessibility, .unknown)
        XCTAssertTrue(diagnostics.hasUnknownPermissionState)
        XCTAssertEqual(diagnostics.installedApplicationPath, "/tmp/current/Superconnect.app")
    }

    func testMissingSigningMetadataDoesNotEraseAuthoritativeDeniedFact() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: false,
            accessibility: false,
            infoDictionary: [:],
            permissionObservationAuthority: .authoritative
        )

        XCTAssertEqual(diagnostics.screenRecording, .denied)
        XCTAssertEqual(diagnostics.accessibility, .denied)
        XCTAssertTrue(diagnostics.identityUnverified)
    }

    func testGrantedPreflightWinsEvenForAdHocPreview() {
        let diagnostics = SystemPermissions.identityDiagnostics(
            screenRecording: true,
            accessibility: true,
            infoDictionary: ["SuperconnectSigningMode": "ad-hoc"]
        )

        XCTAssertEqual(diagnostics.screenRecording, .granted)
        XCTAssertEqual(diagnostics.accessibility, .granted)
        XCTAssertFalse(diagnostics.hasTemporaryPreviewDenial)
    }

    func testAccessibilityRequirementFollowsAuthorizedInputIntent() {
        XCTAssertFalse(SystemPermissions.requiresAccessibility(
            for: .host,
            intent: ProjectionIntent(inputPolicy: .viewOnly)
        ))
        XCTAssertTrue(SystemPermissions.requiresAccessibility(
            for: .host,
            intent: ProjectionIntent(inputPolicy: .remoteControl)
        ))
        XCTAssertFalse(SystemPermissions.requiresAccessibility(
            for: .receiver,
            intent: ProjectionIntent(inputPolicy: .remoteControl)
        ))
    }

    func testRequestControlFailsClosedWithoutImmediateInputPermission() {
        XCTAssertFalse(SystemPermissions.requiresAccessibility(
            for: .host,
            intent: ProjectionIntent(inputPolicy: .requestControl)
        ))
    }

    func testHostPermissionRequestAlwaysSerializesScreenRecordingBeforeAccessibility() {
        XCTAssertEqual(SystemPermissions.nextHostRequest(
            screenRecording: false,
            accessibility: false,
            includeInput: true
        ), .screenRecording)
        XCTAssertEqual(SystemPermissions.nextHostRequest(
            screenRecording: true,
            accessibility: false,
            includeInput: true
        ), .accessibility)
        XCTAssertEqual(SystemPermissions.nextHostRequest(
            screenRecording: true,
            accessibility: false,
            includeInput: false
        ), .none)
        XCTAssertEqual(SystemPermissions.nextHostRequest(
            screenRecording: true,
            accessibility: true,
            includeInput: true
        ), .none)
    }
}
