import AppKit
import SwiftUI
import XCTest
import SuperconnectBaselineEntitlement
import SuperconnectCore
import SuperconnectPrivateReverseSink
@testable import superconnect_app_standard

final class MacPrivateReceiverViewModelTests: XCTestCase {
#if SC_MAC_PRIVATE_RECEIVER
    func testViewOnlyReceiverCopyNeverClaimsActiveControl() {
        XCTAssertEqual(
            MacReceiverExperienceCopy.streamingMode(
                inputPolicy: .viewOnly,
                ownership: .local
            ),
            "仅查看"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.controlToggleLabel(
                inputPolicy: .viewOnly,
                ownership: .local
            ),
            "仅查看"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.degradedMode(
                inputPolicy: .viewOnly,
                ownership: .local
            ),
            "仅查看"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.streamingMode(
                inputPolicy: .remoteControl,
                ownership: .local
            ),
            "仅查看"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.controlToggleLabel(
                inputPolicy: .remoteControl,
                ownership: .local
            ),
            "控制此设备"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.degradedMode(
                inputPolicy: .remoteControl,
                ownership: .local
            ),
            "仅查看"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.streamingMode(
                inputPolicy: .remoteControl,
                ownership: .remote
            ),
            "正在控制"
        )
        XCTAssertEqual(
            MacReceiverExperienceCopy.degradedMode(
                inputPolicy: .remoteControl,
                ownership: .remote
            ),
            "控制已暂停"
        )
    }

    @MainActor
    func testReceiverDashboardHostingHierarchyFitsDesktopHome() {
        let appModel = AppViewModel(
            store: DeviceStore(sources: []),
            coordinator: ConnectionCoordinator(
                tunnelFor: { _ in fatalError("unused tunnel") },
                engineFor: { _ in fatalError("unused engine") },
                policy: DefaultConnectionPolicy()
            ),
            manual: ManualDiscovery(),
            entitlements: StandardEntitlementProvider(.allDevice)
        )
        let receiverModel = MacPrivateReceiverViewModel()
        let root = DashboardView(
            vm: appModel,
            commercialAccess: CommercialAccessViewModel(),
            receiverModel: receiverModel,
            receiverMirrorPresenter: MacPrivateReceiverMirrorWindowPresenter(model: receiverModel)
        )
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .resizable]
        window.minSize = NSSize(width: 720, height: 520)
        window.setContentSize(NSSize(width: 960, height: 680))
        hosting.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(window.contentView?.bounds.width ?? 0, 960, accuracy: 0.5)
        XCTAssertLessThanOrEqual(hosting.view.fittingSize.width, 960.5)
    }

    @MainActor
    func testMirrorPresentationPublisherUpdatesOneWindowWithoutReactivatingIt() {
        let model = MacPrivateReceiverViewModel()
        let presenter = MacPrivateReceiverMirrorWindowPresenter(model: model)
        let first = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 41)
        )
        let second = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 41)
        )

        model.receivePresentation(first)
        XCTAssertTrue(presenter.isOpen)
        let firstWindow = NSApp?.windows.first { window in
            (window.delegate as AnyObject?) === presenter
        }

        model.receivePresentation(second)
        XCTAssertTrue(presenter.isOpen)
        let secondWindow = NSApp?.windows.first { window in
            (window.delegate as AnyObject?) === presenter
        }
        XCTAssertTrue(firstWindow === secondWindow, "published stream updates must reuse the mirror window")
        presenter.closeWithoutStopping()
        XCTAssertFalse(presenter.isOpen)
    }

    @MainActor
    func testStopClosesBeforeByeCompletionAndSuppressesOldStreamingUntilNewSession() {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        let presenter = MacPrivateReceiverMirrorWindowPresenter(model: model)
        let old = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 41)
        )

        model.receivePresentation(old)
        XCTAssertTrue(presenter.isOpen)
        presenter.stopAndClose()
        XCTAssertFalse(presenter.isOpen)

        // The in-flight Bye has not produced a terminal presentation yet. A stale streaming
        // publisher value must not recreate the just-stopped window.
        model.receivePresentation(old)
        XCTAssertFalse(presenter.isOpen)

        let next = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 42)
        )
        model.receivePresentation(next)
        XCTAssertTrue(presenter.isOpen, "a new authenticated session may open a fresh mirror")
        presenter.closeWithoutStopping()
    }

    @MainActor
    func testApprovalRemainsAvailableBeforeMirrorWindowAndLateResolutionIsSingleShot() throws {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        model.start()
        let presenter = MacPrivateReceiverMirrorWindowPresenter(model: model)
        model.receivePresentation(.init(
            snapshot: presentationSnapshot(.awaitingApproval),
            connection: .init(sessionGeneration: 41)
        ))
        XCTAssertFalse(presenter.isOpen, "approval must not depend on a first decoded frame")

        var results = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 77)) { results.append($0) }
        XCTAssertEqual(model.approval?.peerName, "tablet-host")
        XCTAssertEqual(model.approval?.sessionGeneration, 21)

        model.resolveApproval(approved: true)
        model.resolveApproval(approved: false)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(try results[0].get(), true)
        presenter.closeWithoutStopping()
    }

    @MainActor
    func testApprovalDismissBeforeActionAndLateOldActionCannotResolveReplacement() throws {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        model.start()

        var firstResults = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 81)) { firstResults.append($0) }
        let firstID = try XCTUnwrap(model.approval?.id)

        // Mirrors SwiftUI's isPresented=false write during dismissal; the binding is passive and
        // must not cancel the pending owner before the captured Connect action runs.
        model.resolveApproval(approvalID: firstID, approved: true)
        XCTAssertEqual(try XCTUnwrap(firstResults.first).get(), true)

        var secondResults = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 82)) { secondResults.append($0) }
        let secondID = try XCTUnwrap(model.approval?.id)
        model.resolveApproval(approvalID: firstID, approved: false)
        XCTAssertEqual(model.approval?.id, secondID, "a late old alert action must not resolve a replacement")
        model.resolveApproval(approvalID: secondID, approved: false)
        XCTAssertEqual(try XCTUnwrap(secondResults.first).get(), false)
    }

    @MainActor
    func testApprovalIDFencesRebuiltServiceWhenContextTripleRepeats() throws {
        let model = MacPrivateReceiverViewModel()
        let firstService = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(firstService))
        model.start()

        var firstResults = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 83)) { firstResults.append($0) }
        let firstID = try XCTUnwrap(model.approval?.id)
        XCTAssertEqual(model.approval?.serviceLifetimeID, 1)

        // Stopping retires the first lifetime while an alert action may still be queued by the
        // host UI. The replacement service deliberately reuses the same owner/session/operation
        // triple to prove that the lifetime component, not a fresh global nonce, is the fence.
        model.stop()
        XCTAssertTrue(try XCTUnwrap(firstResults.first).isFailure)
        let replacement = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(replacement))
        model.start()

        var secondResults = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 83)) { secondResults.append($0) }
        let secondID = try XCTUnwrap(model.approval?.id)
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertEqual(model.approval?.serviceLifetimeID, 2)

        model.resolveApproval(approvalID: firstID, approved: true)
        XCTAssertEqual(secondResults.count, 0, "an old service lifetime must not resolve replacement approval")
        XCTAssertEqual(model.approval?.id, secondID)
        model.resolveApproval(approvalID: secondID, approved: true)
        XCTAssertEqual(try XCTUnwrap(secondResults.first).get(), true)
    }

    @MainActor
    func testRebuiltServiceMayReuseSessionGenerationAfterOldMirrorStop() {
        let model = MacPrivateReceiverViewModel()
        let first = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(first))
        let presenter = MacPrivateReceiverMirrorWindowPresenter(model: model)
        let old = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 1)
        )
        model.receivePresentation(old)
        XCTAssertTrue(presenter.isOpen)
        presenter.stopAndClose()
        model.stop()

        let replacement = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(replacement))
        model.receivePresentation(old)

        XCTAssertTrue(presenter.isOpen, "a rebuilt service owns a fresh generation namespace")
        presenter.closeWithoutStopping()
    }

    @MainActor
    func testLateCloseNotificationFromOldWindowCannotStopReplacementWindow() throws {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        let presenter = MacPrivateReceiverMirrorWindowPresenter(model: model)
        let old = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 1)
        )
        let next = MacPrivateReceiverDashboardPresentation(
            snapshot: presentationSnapshot(.streaming),
            connection: .init(sessionGeneration: 2)
        )
        model.receivePresentation(old)
        let oldWindow = try XCTUnwrap(NSApp?.windows.first { window in
            (window.delegate as AnyObject?) === presenter
        })
        presenter.closeWithoutStopping()
        model.receivePresentation(next)
        XCTAssertTrue(presenter.isOpen)

        presenter.windowWillClose(.init(name: NSWindow.willCloseNotification, object: oldWindow))

        XCTAssertTrue(presenter.isOpen)
        XCTAssertEqual(service.stopCount, 0)
        presenter.closeWithoutStopping()
    }

    @MainActor
    func testMirrorSizingKeepsPortraitDefaultAndShrinksProportionallyAtHeightCap() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let defaultPortrait = MacPrivateReceiverMirrorWindowSizing.contentSize(
            videoWidth: 1080,
            videoHeight: 1920,
            visibleFrame: visible
        )
        XCTAssertEqual(defaultPortrait.width, 360, accuracy: 0.5)
        XCTAssertEqual(defaultPortrait.height, 640, accuracy: 0.5)

        let cappedPortrait = MacPrivateReceiverMirrorWindowSizing.contentSize(
            videoWidth: 1080,
            videoHeight: 2400,
            visibleFrame: visible
        )
        XCTAssertLessThanOrEqual(cappedPortrait.height, 900 * 0.84 + 0.5)
        XCTAssertEqual(
            cappedPortrait.width / cappedPortrait.height,
            1080.0 / 2400.0,
            accuracy: 0.001
        )
    }
#endif

#if SC_INTERNAL_ROOT_TEST_ACCESS
    @MainActor
    func testRootDashboardHostingHierarchyFitsDesktopHome() {
        let appModel = AppViewModel(
            store: DeviceStore(sources: []),
            coordinator: ConnectionCoordinator(
                tunnelFor: { _ in fatalError("unused tunnel") },
                engineFor: { _ in fatalError("unused engine") },
                policy: DefaultConnectionPolicy()
            ),
            manual: ManualDiscovery(),
            entitlements: StandardEntitlementProvider(.allDevice)
        )
        let receiverModel = MacPrivateReceiverViewModel()
        let root = DashboardView(
            vm: appModel,
            commercialAccess: CommercialAccessViewModel(),
            receiverModel: receiverModel,
            receiverMirrorPresenter: MacPrivateReceiverMirrorWindowPresenter(model: receiverModel)
        )
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .resizable]
        window.minSize = NSSize(width: 720, height: 520)
        window.setContentSize(NSSize(width: 960, height: 680))
        hosting.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.contentView?.bounds.width ?? 0, 960, accuracy: 0.5)
        XCTAssertLessThanOrEqual(hosting.view.fittingSize.width, 960.5)
    }
#endif

    @MainActor
    func testOneInlineSurfaceAndIdempotentLifecycle() {
        let windowsBefore = NSApp?.windows.count ?? 0
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)

        XCTAssertTrue(model.attach(service))
        XCTAssertTrue(service.videoView === model.videoView)
        XCTAssertEqual(NSApp?.windows.count ?? 0, windowsBefore)

        model.start()
        model.start()
        XCTAssertEqual(service.startCount, 1)
        XCTAssertEqual(model.lifecycle, .running)

        model.stop()
        model.stop()
        XCTAssertEqual(service.stopCount, 1)
        XCTAssertEqual(model.lifecycle, .stopped)
        XCTAssertEqual(NSApp?.windows.count ?? 0, windowsBefore)
    }

    @MainActor
    func testApprovalCompletesExactlyOnceAndDuplicateFailsClosed() throws {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        model.start()

        var first = [Result<Bool, MacPrivateResponderPlatformError>]()
        var duplicate = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 31)) { first.append($0) }
        model.requestApproval(approvalRequest(operation: 32)) { duplicate.append($0) }

        XCTAssertEqual(model.approval?.peerName, "tablet-host")
        XCTAssertTrue(try XCTUnwrap(duplicate.first).isFailure)
        model.resolveApproval(approved: true)
        model.resolveApproval(approved: false)

        XCTAssertEqual(try XCTUnwrap(first.first).get(), true)
        XCTAssertEqual(first.count, 1)
        XCTAssertNil(model.approval)
    }

    @MainActor
    func testCancelAndStopFailClosedWithoutLateApproval() throws {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        model.start()

        var cancelled = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 41)) { cancelled.append($0) }
        model.cancelApproval()
        XCTAssertEqual(try XCTUnwrap(cancelled.first).get(), false)
        XCTAssertEqual(cancelled.count, 1)

        var stopped = [Result<Bool, MacPrivateResponderPlatformError>]()
        model.requestApproval(approvalRequest(operation: 42)) { stopped.append($0) }
        model.stop()
        XCTAssertTrue(try XCTUnwrap(stopped.first).isFailure)
        model.resolveApproval(approved: true)
        XCTAssertEqual(stopped.count, 1)
        XCTAssertNil(model.approval)
    }

    @MainActor
    func testTypedStageDrivesReceiverActivityWithoutStringInference() {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))

        model.receivePresentation(.init(snapshot: presentationSnapshot(.streaming)))
        XCTAssertTrue(model.isConnectionActive)
        model.receivePresentation(.init(
            snapshot: presentationSnapshot(.failed),
            detail: "正在协同投屏"
        ))
        XCTAssertFalse(model.isConnectionActive, "copy must not manufacture active state")
    }

    @MainActor
    func testStandardAllDeviceProductAuthorizationIsIndependentFromOptionalFeatureTier() throws {
        let authorization = try XCTUnwrap(
            MacPrivateReceiverProductAuthorization.verifiedRuntimeGrant(.allDevice)
        )
        XCTAssertEqual(authorization.capabilities, [
            .mediaReceiver,
            .mediaHost,
            .projectionExtend,
            .projectionMirror,
            .transportTCP,
        ])
    }

    @MainActor
    func testRuntimeAuthorizationRejectsV2IncomingDirectionWithoutTrustedBinding() {
        let signedV2Incoming = Entitlements(
            commercialGrant: .allDevice,
            castingAuthorized: true,
            mirrorDisplay: true,
            lowLatency: true,
            symmetricRoles: true,
            primaryDisplay: true,
            effectiveDirectionCapabilities: [.androidToMacOS]
        )

        XCTAssertNil(
            MacPrivateReceiverProductAuthorization.verifiedRuntimeGrant(signedV2Incoming)
        )
        XCTAssertNotNil(
            MacPrivateReceiverProductAuthorization.verifiedRuntimeGrant(.allDevice)
        )
    }

    @MainActor
    func testReceiverCompositionUsesMutualAuthIdentityAndWirelessPort() throws {
        let identity = try PortableSessionIdentity("mac-shared-identity")
        let authorization = try XCTUnwrap(
            MacPrivateReceiverProductAuthorization.verifiedRuntimeGrant(.allDevice)
        )
        let configuration = try MacPrivateReceiverComposition.makeConfiguration(
            localIdentity: identity,
            authorization: authorization
        )

        XCTAssertEqual(configuration.connection.localIdentity, identity)
        XCTAssertEqual(configuration.connection.origin, .mutualAuthenticationRequired)
        XCTAssertEqual(configuration.connection.mediaRole, .receiver)
        XCTAssertNil(configuration.connection.transport.wired)
        XCTAssertEqual(configuration.connection.transport.wireless?.port, 8_888)
#if SC_INTERNAL_ROOT_TEST_ACCESS
        XCTAssertEqual(configuration.connection.transport.wireless?.networkScope, .allInterfaces)
#else
        XCTAssertEqual(configuration.connection.transport.wireless?.networkScope, .automatic)
#endif
        XCTAssertEqual(configuration.dependencies.capability.projection, .mirror)
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        let expectedInputPolicy: CollaborationInputPolicy = .remoteControl
        #else
        let expectedInputPolicy: CollaborationInputPolicy = .viewOnly
        #endif
        XCTAssertEqual(
            configuration.dependencies.capability.collaborationIntent,
            CollaborationIntentDraft(
                localRole: .sink,
                sourceTopology: .mirror,
                sinkPresentation: .windowed,
                inputPolicy: expectedInputPolicy,
                transportPreference: .reliable,
                topology: .direct
            )
        )
        XCTAssertTrue(configuration.dependencies.capability.intentProductProfile.contains(.init(
            configuration.dependencies.capability.collaborationIntent
        )))
        var viewOnlyIntent = configuration.dependencies.capability.collaborationIntent
        viewOnlyIntent.inputPolicy = .viewOnly
        XCTAssertTrue(configuration.dependencies.capability.intentProductProfile.contains(.init(
            viewOnlyIntent
        )))
        var remoteControlIntent = configuration.dependencies.capability.collaborationIntent
        remoteControlIntent.inputPolicy = .remoteControl
#if SC_INTERNAL_ROOT_TEST_ACCESS
        XCTAssertTrue(configuration.dependencies.capability.intentProductProfile.contains(.init(
            remoteControlIntent
        )))
#else
        XCTAssertFalse(configuration.dependencies.capability.intentProductProfile.contains(.init(
            remoteControlIntent
        )))
#endif
        XCTAssertEqual(
            configuration.dependencies.capability.authorizedCapabilities,
            authorization.capabilities
        )
    }

    @MainActor
    func testInteractiveInputBridgeUsesTheAttachedService() {
        let model = MacPrivateReceiverViewModel()
        let service = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(service))
        model.start()
        let event = InputEvent(
            type: InputType.touchDown.rawValue,
            tool: InputTool.mouse.rawValue,
            buttons: InputButtons.primary.rawValue,
            timestampMs: 1,
            x: 0.5,
            y: 0.5,
            pointerId: 1
        )

        model.sendInput(event)
        model.sendInputReset(reason: "focus_lost")

        XCTAssertEqual(service.inputEvents, [event])
        XCTAssertEqual(service.inputResetReasons, ["focus_lost"])
    }

    @MainActor
    func testStoppedServiceCanBeReplacedForAnAuthorizedUpgrade() {
        let model = MacPrivateReceiverViewModel()
        let first = RecordingReceiverService(videoView: model.videoView)
        let replacement = RecordingReceiverService(videoView: model.videoView)

        XCTAssertTrue(model.attach(first))
        model.start()
        model.stop()
        XCTAssertEqual(model.lifecycle, .stopped)
        XCTAssertTrue(model.attach(replacement))
        XCTAssertEqual(model.lifecycle, .idle)
        model.start()
        XCTAssertEqual(replacement.startCount, 1)
    }

    @MainActor
    func testCredentialRecoveryBindsExactOfferAndServiceLifetime() throws {
        let model = MacPrivateReceiverViewModel()
        let first = RecordingReceiverService(videoView: model.videoView)
        XCTAssertTrue(model.attach(first))
        model.start()
        let failed = receiverContext(owner: 3, wire: 31, session: 41)
        let peer = try PortableSessionIdentity("android-peer-private")
        first.credentialRecovery = .init(failure: .init(context: failed, peer: peer))
        model.receivePresentation(model.presentation)

        let firstPresentation = try XCTUnwrap(model.credentialRecovery)
        XCTAssertFalse(firstPresentation.deviceLabel.contains(peer.rawValue))
        XCTAssertTrue(firstPresentation.peerFingerprint.range(
            of: #"^[0-9A-F]{4}-[0-9A-F]{4}$"#,
            options: .regularExpression
        ) != nil)
        XCTAssertEqual(
            model.forgetCredential(presentationID: firstPresentation.id),
            .removed
        )
        XCTAssertEqual(first.forgottenOfferIDs, [firstPresentation.offerID])
        XCTAssertNil(model.credentialRecovery)

        model.stop()
        let replacement = RecordingReceiverService(videoView: model.videoView)
        replacement.credentialRecovery = .init(failure: .init(context: failed, peer: peer))
        XCTAssertTrue(model.attach(replacement))
        model.receivePresentation(model.presentation)
        XCTAssertNotEqual(model.credentialRecovery?.id, firstPresentation.id)

        XCTAssertEqual(
            model.forgetCredential(presentationID: firstPresentation.id),
            .stale
        )
        XCTAssertTrue(replacement.forgottenOfferIDs.isEmpty)
    }

    func testCredentialRecoveryUIRequiresExplicitDestructiveConfirmation() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/superconnect-app/Views/MacPrivateReceiverMirrorWindow.swift"
            )
        let text = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(text.contains(".confirmationDialog("))
        XCTAssertTrue(text.contains("Button(\"忘记并重新配对\", role: .destructive)"))
        XCTAssertTrue(text.contains("receiver-forget-cached-peer"))
        XCTAssertTrue(text.contains("model.forgetCredential(presentationID:"))
        XCTAssertTrue(text.contains("不会影响其他已配对设备"))
        XCTAssertFalse(text.contains("security delete-generic-password"))
    }
}

@MainActor
private final class RecordingReceiverService: MacPrivateReceiverServiceDriving {
    private(set) var lifecycle: MacPrivateReceiverServiceLifecycle = .idle
    private(set) var presentation = MacPrivateReceiverDashboardPresentation.detached()
    let videoView: ReceiverVideoView
    var startCount = 0
    var stopCount = 0
    private(set) var inputEvents = [InputEvent]()
    private(set) var inputResetReasons = [String]()
    var credentialRecovery: MacPrivateReceiverCredentialRecoveryOffer?
    private(set) var forgottenOfferIDs = [String]()
    init(videoView: ReceiverVideoView) { self.videoView = videoView }

    func start() -> MacPrivateReceiverServiceCommandResult {
        guard lifecycle == .idle else { return .unchanged }
        startCount += 1
        lifecycle = .running
        return .applied
    }

    func stop(
        completion: (@MainActor () -> Void)?
    ) -> MacPrivateReceiverServiceCommandResult {
        guard lifecycle != .stopped else { completion?(); return .unchanged }
        stopCount += 1
        lifecycle = .stopped
        completion?()
        return .applied
    }

    func takeApplicationShutdownWork() -> MacPrivateReceiverApplicationShutdownWork? {
        _ = stop(completion: nil)
        return nil
    }

    func sendInput(
        _ event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        inputEvents.append(event)
        completion?(.applied)
    }

    func sendInputReset(
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        inputResetReasons.append(reason)
        completion?(.applied)
    }

    func forgetCredential(
        offerID: String
    ) -> MacPrivateReceiverCredentialForgetResult {
        guard credentialRecovery?.id == offerID else { return .stale }
        forgottenOfferIDs.append(offerID)
        credentialRecovery = nil
        return .removed
    }
}

@MainActor
private func presentationSnapshot(
    _ phase: MacPrivateReceiverPresentationPhase
) -> MacPrivateReceiverPresentationSnapshot {
    let runtime = try! MacPrivateReceiverPresentationRuntime(inputReturnSupported: true)
    if phase != .idle { _ = runtime.apply(.admissionAccepted(generation: 1)) }
    switch phase {
    case .idle: break
    case .awaitingApproval: _ = runtime.apply(.admissionAwaitingApproval(generation: 1))
    case .streaming: _ = runtime.apply(.mediaAnchorDecoded(generation: 1))
    case .failed: _ = runtime.apply(.sessionFailed(generation: 1))
    default: fatalError("unused test phase")
    }
    return runtime.snapshot
}

private extension Result where Success == Bool, Failure == MacPrivateResponderPlatformError {
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

private func approvalRequest(operation: UInt64) -> MacPrivateResponderEnrollmentApprovalRequest {
    let session = PortableSessionGeneration(rawValue: 21)!
    return .init(
        ownerContext: .init(
            owner: MacReceiverTransportOwnerID(rawValue: 1)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: 11)!,
            sessionGeneration: session
        ),
        operationContext: .init(
            generation: session,
            operation: PortableSessionOperationID(rawValue: operation)!
        ),
        peer: try! PortableSessionIdentity("tablet-host"),
        peerEnrollmentPublicKey: Data([4, 1, 2, 3])
    )
}

private func receiverContext(
    owner: UInt64,
    wire: UInt64,
    session: UInt64
) -> MacPrivateSessionControlWireContext {
    .init(
        owner: MacReceiverTransportOwnerID(rawValue: owner)!,
        wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
        sessionGeneration: PortableSessionGeneration(rawValue: session)!
    )
}
