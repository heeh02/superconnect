import Combine
import XCTest
import SuperconnectCore
@testable import superconnect_app_standard

@MainActor
final class AppViewModelSourceWorkspaceTests: XCTestCase {
    func testRemoteControlRequiresAnExplicitSavedChoice() {
        for raw in [nil, "", "invalid", InputPolicy.requestControl.rawValue, InputPolicy.viewOnly.rawValue] {
            XCTAssertEqual(AppViewModel.restoredInputPolicy(raw), .viewOnly)
        }
        XCTAssertEqual(AppViewModel.restoredInputPolicy(InputPolicy.remoteControl.rawValue), .remoteControl)
    }

    func testFirstAppearanceStartsDiscoveryExactlyOnce() {
        let discovery = RecordingDiscovery()
        let permissions = RecordingHostPermissions(
            snapshot: .init(screenRecording: true, accessibility: true)
        )
        let polling = RecordingPermissionPolling()
        let viewModel = AppViewModel(
            store: DeviceStore(sources: [discovery]),
            coordinator: ConnectionCoordinator(
                tunnelFor: { _ in fatalError("unused tunnel") },
                engineFor: { _ in fatalError("unused engine") },
                policy: DefaultConnectionPolicy()
            ),
            manual: ManualDiscovery(),
            hostPermissions: permissions.driver,
            permissionPollingScheduler: polling.scheduler
        )

        XCTAssertEqual(discovery.startCount, 0)
        viewModel.onAppear()
        viewModel.onAppear()
        XCTAssertEqual(discovery.startCount, 1)
        XCTAssertEqual(permissions.requestCount, 0)
        XCTAssertEqual(polling.scheduleCount, 0)
    }

    func testPreparingSourceRefreshesRevokedPermissionWithoutRequestingIt() {
        let permissions = RecordingHostPermissions(
            snapshot: .init(screenRecording: true, accessibility: true)
        )
        let polling = RecordingPermissionPolling()
        let viewModel = makeViewModel(permissions: permissions, polling: polling)

        viewModel.prepareSourceWorkspace()
        XCTAssertTrue(viewModel.hostReady)
        XCTAssertEqual(polling.scheduleCount, 0)

        permissions.snapshot = .init(screenRecording: false, accessibility: true)
        viewModel.prepareSourceWorkspace()

        XCTAssertFalse(viewModel.hostReady, "source navigation must not retain a revoked capture grant")
        XCTAssertEqual(polling.scheduleCount, 1, "a missing requirement must resume polling")
        XCTAssertEqual(permissions.requestCount, 0)
        XCTAssertEqual(permissions.screenRecordingResetCount, 0)
        XCTAssertEqual(permissions.accessibilityResetCount, 0)
    }

    func testUnknownPermissionObservationFailsClosedAndOffersOnlyRecheck() {
        let permissions = RecordingHostPermissions(
            snapshot: .init(screenRecording: true, accessibility: true, authority: .unknown)
        )
        let polling = RecordingPermissionPolling()
        let viewModel = makeViewModel(permissions: permissions, polling: polling)

        viewModel.refreshPermissions()

        XCTAssertFalse(viewModel.hostReady)
        XCTAssertTrue(viewModel.permissionStateUnknown)
        XCTAssertFalse(viewModel.canRequestHostPermissions)
        viewModel.requestPermissions()
        XCTAssertEqual(permissions.requestCount, 0)
    }

    func testRepeatedSourcePreparationReusesOnePollingTimer() {
        let permissions = RecordingHostPermissions(
            snapshot: .init(screenRecording: false, accessibility: false)
        )
        let polling = RecordingPermissionPolling()
        let viewModel = makeViewModel(permissions: permissions, polling: polling)

        viewModel.prepareSourceWorkspace()
        viewModel.prepareSourceWorkspace()

        XCTAssertEqual(permissions.readCount, 2, "each explicit entry refreshes the snapshot")
        XCTAssertEqual(polling.scheduleCount, 1, "reselecting source must not duplicate the timer")
        XCTAssertEqual(polling.tokens.count, 1)
        XCTAssertEqual(polling.tokens[0].invalidateCount, 0)
        XCTAssertEqual(permissions.requestCount, 0)
        XCTAssertEqual(permissions.screenRecordingResetCount, 0)
        XCTAssertEqual(permissions.accessibilityResetCount, 0)

        permissions.snapshot = .init(screenRecording: true, accessibility: true)
        viewModel.prepareSourceWorkspace()
        XCTAssertEqual(polling.tokens[0].invalidateCount, 1, "a fresh ready snapshot stops polling")
    }

    func testScreenRecordingRegrantUsesOnlyItsTargetedResetAndStartsPolling() {
        let permissions = RecordingHostPermissions(
            snapshot: .init(screenRecording: false, accessibility: true)
        )
        let polling = RecordingPermissionPolling()
        let viewModel = makeViewModel(permissions: permissions, polling: polling)

        viewModel.regrantScreenRecording()

        XCTAssertEqual(permissions.screenRecordingResetCount, 1)
        XCTAssertEqual(permissions.accessibilityResetCount, 0)
        XCTAssertEqual(permissions.requestCount, 0)
        XCTAssertEqual(polling.scheduleCount, 1)
    }

    private func makeViewModel(
        permissions: RecordingHostPermissions,
        polling: RecordingPermissionPolling
    ) -> AppViewModel {
        AppViewModel(
            store: DeviceStore(sources: []),
            coordinator: ConnectionCoordinator(
                tunnelFor: { _ in fatalError("unused tunnel") },
                engineFor: { _ in fatalError("unused engine") },
                policy: DefaultConnectionPolicy()
            ),
            manual: ManualDiscovery(),
            hostPermissions: permissions.driver,
            permissionPollingScheduler: polling.scheduler
        )
    }
}

private final class RecordingDiscovery: DeviceDiscovery {
    let kind: TransportKind = .wireless
    private let subject = CurrentValueSubject<[Device], Never>([])
    private(set) var startCount = 0

    var devices: AnyPublisher<[Device], Never> { subject.eraseToAnyPublisher() }
    func start() { startCount += 1 }
    func stop() {}
}

private final class RecordingHostPermissions {
    var snapshot: HostPermissionSnapshot
    private(set) var readCount = 0
    private(set) var requestCount = 0
    private(set) var screenRecordingResetCount = 0
    private(set) var accessibilityResetCount = 0

    init(snapshot: HostPermissionSnapshot) {
        self.snapshot = snapshot
    }

    var driver: HostPermissionDriver {
        HostPermissionDriver(
            readStatus: { [unowned self] in
                readCount += 1
                return snapshot
            },
            requestHost: { [unowned self] _ in requestCount += 1 },
            resetScreenRecording: { [unowned self] in screenRecordingResetCount += 1 },
            resetAccessibility: { [unowned self] in accessibilityResetCount += 1 }
        )
    }
}

private final class RecordingPermissionPolling {
    private(set) var scheduleCount = 0
    private(set) var tokens = [RecordingPermissionPollingToken]()

    var scheduler: PermissionPollingScheduler {
        PermissionPollingScheduler { [unowned self] _ in
            scheduleCount += 1
            let token = RecordingPermissionPollingToken()
            tokens.append(token)
            return token
        }
    }
}

private final class RecordingPermissionPollingToken: PermissionPollingToken {
    private(set) var invalidateCount = 0
    func invalidate() { invalidateCount += 1 }
}
