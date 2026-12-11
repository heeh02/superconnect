import SuperconnectCore

extension AppViewModel {
    func setPrimaryDisplayEnabled(_ enabled: Bool, for deviceID: String) {
        primaryDisplayNotices[deviceID] = nil
        if enabled {
            guard primaryDisplayAvailable, effectiveProjectionMode != .mirror,
                  let intent = authorizedProjectionIntent(mode: .primary) else { return }
            primaryDisplayTargetsAwaitingDisable.remove(deviceID)
            storePrimaryDisplayTarget(deviceID)
            coordinator.applyPrimaryDisplay(
                true, preferredDeviceID: deviceID, primaryIntent: intent
            )
        } else {
            guard primaryDisplayTargetID == deviceID else { return }
            primaryDisplayTargetsAwaitingDisable.insert(deviceID)
            coordinator.applyPrimaryDisplay(false, preferredDeviceID: deviceID)
        }
    }

    func reconcilePrimaryDisplay(_ states: [String: PrimaryDisplayActivationState]) {
        primaryDisplayStates = states
        for (deviceID, state) in states {
            switch state {
            case .restorationFailed:
                primaryDisplayTargetsAwaitingDisable.remove(deviceID)
                primaryDisplayNotices[deviceID] = .restorationFailed
                storePrimaryDisplayTarget(deviceID)
            case .promotionFailed:
                primaryDisplayTargetsAwaitingDisable.remove(deviceID)
                primaryDisplayNotices[deviceID] = .promotionFailed
                if primaryDisplayTargetID == deviceID {
                    storePrimaryDisplayTarget(nil)
                    coordinator.applyPrimaryDisplay(false, preferredDeviceID: deviceID)
                }
            case .busy:
                primaryDisplayTargetsAwaitingDisable.remove(deviceID)
                primaryDisplayNotices[deviceID] = .promotionFailed
                let holder = states
                    .filter { $0.value == .active && $0.key != deviceID }
                    .map(\.key).sorted().first
                if primaryDisplayTargetID == deviceID || holder != nil {
                    storePrimaryDisplayTarget(holder)
                }
            case .inactive where primaryDisplayTargetsAwaitingDisable.remove(deviceID) != nil:
                if primaryDisplayTargetID == deviceID { storePrimaryDisplayTarget(nil) }
            case .active:
                storePrimaryDisplayTarget(deviceID)
            case .inactive, .waitingForDisplay:
                break
            }
        }
    }

    private func storePrimaryDisplayTarget(_ deviceID: String?) {
        if primaryDisplayTargetID != deviceID { primaryDisplayTargetID = deviceID }
        if let deviceID {
            preferenceStore.set(deviceID, forKey: AppViewModel.primaryDisplayTargetKey)
        } else {
            preferenceStore.removeObject(forKey: AppViewModel.primaryDisplayTargetKey)
        }
    }

    func authorizedProjectionIntent(mode: ProjectionMode) -> ProjectionIntent? {
        let requested = ProjectionIntent(
            localRole: .source,
            mode: mode,
            inputPolicy: inputPolicy,
            transportProfile: effectiveLowLatency ? .udpV2 : .tcp
        )
        return try? SessionIntentAuthorizer(entitlements: entitlements).authorize(requested)
    }
}
