import Foundation

public final class ModeController: ModeControlling {
    private let nativeWork: NativeWorkControlling
    private enum WorkSession {
        case inactive(reason: String? = nil)
        case active(OwnedSessionSignature)
    }
    private var workSession = WorkSession.inactive()
    private let amphetamine: AmphetamineControlling
    private let screenLock: ScreenLockPolicyChecking
    private let screenLockState: ScreenLockStateInspecting
    private let powerProtect: PowerProtectInspecting
    private let clamshellContext: ClamshellContextInspecting
    private let display: DisplaySleeping
    private let displayState: DisplayStateInspecting
    private let store: ModeStateStoring
    private let batteryProtection: AmphetamineBatteryProtectionInspecting
    private let batteryProtectionRequirement: BatteryProtectionRequirementStoring
    private let batteryLevel: BatteryLevelInspecting
    private let clock: TimeProviding
    private let monotonicClock: MonotonicTimeProviding
    private let safetyPollWaiter: SafetyPollWaiting
    private let operationTimeout: TimeInterval
    private let readinessTimeout: TimeInterval
    private let mutationRecoveryReserve: TimeInterval = 0.5
    private let safetyPollInterval: TimeInterval = 0.05
    private var lastMutationFailure: String?
    // Entry points share a nonrecursive lock across the setup, menu and lifecycle queues.
    private let entryLock = NSLock()

    public init(
        nativeWork: NativeWorkControlling,
        amphetamine: AmphetamineControlling,
        screenLock: ScreenLockPolicyChecking,
        screenLockState: ScreenLockStateInspecting,
        powerProtect: PowerProtectInspecting,
        clamshellContext: ClamshellContextInspecting,
        display: DisplaySleeping,
        displayState: DisplayStateInspecting,
        store: ModeStateStoring,
        batteryProtection: AmphetamineBatteryProtectionInspecting,
        batteryProtectionRequirement: BatteryProtectionRequirementStoring,
        batteryLevel: BatteryLevelInspecting = UnknownBatteryLevel(),
        clock: TimeProviding = SystemTimeProvider(),
        monotonicClock: MonotonicTimeProviding = SystemMonotonicTimeProvider(),
        safetyPollWaiter: SafetyPollWaiting = SystemSafetyPollWaiter(),
        operationTimeout: TimeInterval = 2,
        readinessTimeout: TimeInterval = 45
    ) {
        self.nativeWork = nativeWork
        self.amphetamine = amphetamine
        self.screenLock = screenLock
        self.screenLockState = screenLockState
        self.powerProtect = powerProtect
        self.clamshellContext = clamshellContext
        self.display = display
        self.displayState = displayState
        self.store = store
        self.batteryProtection = batteryProtection
        self.batteryProtectionRequirement = batteryProtectionRequirement
        self.batteryLevel = batteryLevel
        self.clock = clock
        self.monotonicClock = monotonicClock
        self.safetyPollWaiter = safetyPollWaiter
        self.operationTimeout = operationTimeout
        self.readinessTimeout = readinessTimeout
    }

    private var workMarker: OwnedSessionSignature? {
        if case let .active(marker) = workSession { return marker }
        return nil
    }

    private func requireWorkPower() throws {
        switch nativeWork.powerSource() {
        case .external: return
        case let .battery(percent):
            let limit = WorkPowerSource.minimumBatteryPercent
            guard percent >= limit else {
                throw ModeControlError.batteryBelowProtectionLimit(
                    mode: .work, chargePercent: percent, limitPercent: limit
                )
            }
        case .unavailable:
            throw ModeControlError.backend("Work needs a power source that macOS can verify. Check your charger or battery.")
        }
    }

    private func maintainWork() throws {
        try requireWorkPower()
        let unlocked = (try? screenLockState.screenIsLocked()) == false
        try nativeWork.maintain(keepDisplayAwake: unlocked)
    }

    private func stopWork(reason: String? = nil) {
        nativeWork.stop()
        workSession = .inactive(reason: reason)
    }

    private func refreshWork() {
        guard workMarker != nil else { return }
        do {
            try maintainWork()
        } catch {
            stopWork(reason: "Work stopped. \(error.localizedDescription)")
        }
    }

    public func updateWorkForSystemEvent() -> Bool {
        entryLock.lock()
        defer { entryLock.unlock() }
        guard workMarker != nil else { return false }
        refreshWork()
        return workMarker == nil
    }

    private func snapshotWithoutAmphetamineSession(_ state: AmphetamineState?) -> ModeSnapshot {
        finalizeVerifiedOff()
        if case let .inactive(reason) = workSession {
            return snapshot(.off, state, .ready, detail: reason)
        }
        return snapshot(.work, state, .ready, marker: workMarker)
    }

    public func reconcile() -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        return reconcile(deadline: makeDeadline())
    }

    private func reconcile(deadline: OperationDeadline) -> ModeSnapshot {
        refreshWork()
        if store.ownedSessionSignature?.mode == .work {
            store.ownedSessionSignature = nil
        }
        if case .inactive(.some) = workSession, !amphetamine.isRunning {
            return snapshotWithoutAmphetamineSession(nil)
        }
        if let marker = workMarker, !amphetamine.isRunning || !amphetamine.isInstalled
            || !VersionSupport.isSupported(amphetamine.installedVersion) {
            return snapshot(.work, nil, .ready, marker: marker)
        }
        guard amphetamine.isInstalled else {
            return snapshot(.off, nil, .amphetamineMissing, detail: ModeControlError.amphetamineMissing.localizedDescription)
        }
        guard VersionSupport.isSupported(amphetamine.installedVersion) else {
            let error = ModeControlError.unsupportedVersion(found: amphetamine.installedVersion)
            return snapshot(.off, nil, .unsupportedVersion, detail: error.localizedDescription)
        }
        guard amphetamine.isRunning else {
            return snapshotWithoutAmphetamineSession(.inactive)
        }

        do {
            let state = try readAmphetamineState(deadline: deadline)
            if !state.sessionIsActive {
                return snapshotWithoutAmphetamineSession(state)
            }
            if workMarker != nil { stopWork() }
            workSession = .inactive()
            if let failure = lastMutationFailure {
                if let signature = store.ownedSessionSignature,
                   signature.purpose == .activeMode,
                   stateMatchesOwnedSignature(state, signature: signature) {
                    // The caller already saw the error and the original session is still intact.
                    lastMutationFailure = nil
                } else {
                    if let signature = store.ownedSessionSignature,
                       !stateMatchesOwnedSignature(state, signature: signature) {
                        store.ownedSessionSignature = nil
                    }
                    store.lastRequestedMode = .custom
                    return snapshot(.custom, state, .backendMismatch, detail: failure)
                }
            }

            guard var signature = store.ownedSessionSignature else {
                store.ownedSessionSignature = nil
                store.lastRequestedMode = .custom
                return snapshot(.custom, state, .conflicted, detail: "The active Amphetamine session does not match a stored Caffeine Modes projection.")
            }

            if let migratedSignature = migratedLegacyTravelSignature(signature, observed: state) {
                signature = migratedSignature
                store.ownedSessionSignature = migratedSignature
            }

            if case .pendingCleanup = signature.purpose {
                guard stateMatchesOwnedSignature(state, signature: signature) else {
                    store.ownedSessionSignature = nil
                    store.lastRequestedMode = .custom
                    return snapshot(.custom, state, .conflicted, detail: "The active Amphetamine session does not match a stored Caffeine Modes projection.")
                }
                store.lastRequestedMode = .custom
                return snapshot(
                    .custom,
                    state,
                    .backendMismatch,
                    detail: "Caffeine Modes must clean up a session from an incomplete operation.",
                    marker: signature
                )
            }

            if case .readinessTest = signature.purpose {
                if case let .travel(_, expiresAt) = signature.mode,
                   expiresAt.addingTimeInterval(5) < clock.now {
                    store.ownedSessionSignature = nil
                    store.lastRequestedMode = .custom
                    return snapshot(.custom, state, .backendMismatch, detail: "The closed-lid diagnostic is still active after its timer ended.")
                }
                guard stateMatchesOwnedSignature(state, signature: signature) else {
                    store.ownedSessionSignature = nil
                    store.lastRequestedMode = .custom
                    return snapshot(.custom, state, .conflicted, detail: "The Amphetamine diagnostic session changed outside Caffeine Modes.")
                }
                store.lastRequestedMode = .custom
                return snapshot(
                    .custom,
                    state,
                    .ready,
                    detail: "Closed-lid diagnostic passed. The temporary session ends automatically.",
                    marker: signature
                )
            }

            if case let .travel(_, expiresAt) = signature.mode,
               expiresAt.addingTimeInterval(5) < clock.now {
                store.ownedSessionSignature = nil
                store.lastRequestedMode = .custom
                return snapshot(.custom, state, .backendMismatch, detail: "The Travel session is active after its expected expiry.")
            }

            if let problem = state.mismatch(for: signature.mode, check: .ongoing(clock.now)) {
                store.ownedSessionSignature = nil
                store.lastRequestedMode = .custom
                return snapshot(.custom, state, .conflicted, detail: problem)
            }

            store.lastRequestedMode = signature.mode
            return snapshot(
                signature.mode,
                state,
                .ready,
                safety: currentSafety(for: signature.mode),
                marker: signature
            )
        } catch {
            if let marker = workMarker {
                return snapshot(.work, nil, .ready, detail: error.localizedDescription, marker: marker)
            }
            return snapshotFrom(error: error)
        }
    }

    public func transition(
        to mode: OperatingMode,
        replacingActiveSession: Bool = false
    ) throws -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        try validate(mode)
        if mode == .off, workMarker != nil {
            stopWork()
            return reconcile(deadline: deadline)
        }
        let before = reconcile(deadline: deadline)
        if mode == .work { try requireWorkPower() }
        let preflightState = mode == .work && (!amphetamine.isInstalled || !amphetamine.isRunning)
            ? AmphetamineState.inactive
            : try preflight(mode, deadline: deadline)
        let preflightMatchesStoredSignature = before.ownershipMarker.map {
            stateMatchesOwnedSignature(preflightState, signature: $0)
        } ?? false
        let preflightSourceMode = preflightMatchesStoredSignature
            ? before.requestedMode
            : .custom
        if mode != .off {
            try requireSafeContextBeforeReplacingActiveClosedDisplaySession(
                preflightState,
                sourceMode: preflightSourceMode,
                targetMode: mode
            )
        }
        if preflightState.sessionIsActive, !replacingActiveSession {
            throw ModeControlError.activeSessionRequiresConfirmation
        }
        if mode != .off, !replacingActiveSession {
            throw ModeControlError.sessionStartRequiresConfirmation
        }
        let targetMode = mode
        var signatureBeforeMutation = preflightMatchesStoredSignature ? before.ownershipMarker : nil
        var preStartMutationWasAttempted = false
        var sessionStartWasAttempted = false
        var sessionStartCompleted = false
        var fallbackCleanupSignature: OwnedSessionSignature?

        do {
            var startState = preflightState
            if mode != .work, workMarker != nil {
                if mode.policy.requiresBatteryProtection {
                    try requireBatteryProtection(for: mode, deadline: deadline)
                }
                _ = try remainingMutationTime(deadline)
                stopWork()
            }
            if mode != .work { workSession = .inactive() }
            if targetMode != .off, startState.sessionIsActive {
                try requireSafeContextBeforeReplacingActiveClosedDisplaySession(
                    startState,
                    sourceMode: preflightSourceMode,
                    targetMode: targetMode
                )
                if targetMode.policy.requiresBatteryProtection {
                    try requireBatteryProtection(for: targetMode, deadline: deadline)
                }
                if targetMode == .work { try requireWorkPower() }
                preStartMutationWasAttempted = true
                try endAmphetamineSession(deadline: deadline)
                startState = try readAmphetamineState(deadline: deadline)
                guard !startState.sessionIsActive else {
                    throw ModeControlError.verificationFailed(
                        "Amphetamine did not end the previous session before \(targetMode.displayName) started."
                    )
                }
                signatureBeforeMutation = nil
                store.ownedSessionSignature = nil
                store.lastRequestedMode = .custom
            }

            switch targetMode {
            case .off:
                if preflightState.sessionIsActive {
                    preStartMutationWasAttempted = true
                    try endAmphetamineSession(deadline: deadline)
                }
            case .work:
                do {
                    try checkDeadline(deadline)
                    try maintainWork()
                    let observed = amphetamine.isInstalled && amphetamine.isRunning
                        ? try readAmphetamineState(deadline: deadline) : nil
                    guard observed?.sessionIsActive != true else {
                        throw ModeControlError.verificationFailed("An Amphetamine session started while Work was starting. It was left running.")
                    }
                    guard observed?.triggersEnabled != true else { throw ModeControlError.triggersEnabled }
                    try requireWorkPower()
                    try checkDeadline(deadline)
                    workSession = .active(OwnedSessionSignature(mode: .work, startedAt: clock.now))
                    return snapshotWithoutAmphetamineSession(observed)
                } catch {
                    stopWork()
                    throw error
                }
            case .night:
                try requireBatteryProtection(for: targetMode, deadline: deadline)
                sessionStartWasAttempted = true
                try amphetamine.startInfiniteSession(
                    displaySleepAllowed: true,
                    timeout: try remainingMutationTime(deadline)
                )
                sessionStartCompleted = true
                let startedMode = modeAnchoredAfterConfirmedStart(targetMode)
                fallbackCleanupSignature = persistProvisionalCleanupSignature(
                    for: startedMode,
                    preflightState: startState
                )
                try checkDeadline(deadline)
                try amphetamine.setClosedDisplayMode(
                    enabled: true,
                    timeout: try remainingMutationTime(deadline)
                )
                fallbackCleanupSignature = persistProvisionalCleanupSignature(
                    for: startedMode,
                    preflightState: preflightState,
                    closedDisplayModeEnabled: true
                )
                try checkDeadline(deadline)
            case let .travel(durationMinutes, _):
                try requireBatteryProtection(for: targetMode, deadline: deadline)
                sessionStartWasAttempted = true
                try amphetamine.startTimedSession(
                    minutes: durationMinutes,
                    displaySleepAllowed: true,
                    timeout: try remainingMutationTime(deadline)
                )
                sessionStartCompleted = true
                let startedMode = modeAnchoredAfterConfirmedStart(targetMode)
                fallbackCleanupSignature = persistProvisionalCleanupSignature(
                    for: startedMode,
                    preflightState: startState
                )
                try checkDeadline(deadline)
                try amphetamine.setClosedDisplayMode(
                    enabled: true,
                    timeout: try remainingMutationTime(deadline)
                )
                fallbackCleanupSignature = persistProvisionalCleanupSignature(
                    for: startedMode,
                    preflightState: preflightState,
                    closedDisplayModeEnabled: true
                )
                try checkDeadline(deadline)
            case .custom:
                throw ModeControlError.verificationFailed("Custom is an observed state and cannot be selected.")
            }

            let observed = try readAmphetamineState(deadline: deadline)
            let committedMode = modeAnchoredToObservedTimer(targetMode, observed: observed)
            try verifySession(observed, for: targetMode, check: .start)

            let marker: OwnedSessionSignature?
            if committedMode == .off {
                marker = nil
            } else {
                marker = OwnedSessionSignature(mode: committedMode, startedAt: clock.now)
            }
            lastMutationFailure = nil

            store.lastRequestedMode = committedMode
            store.ownedSessionSignature = marker

            var safety = ModeSafety.ready
            var safetyDetail: String?
            if committedMode.policy.requiresLockVerification, marker != nil {
                do {
                    try display.sleepDisplay(timeout: try remainingTime(deadline))
                    try checkDeadline(deadline)
                    safety = waitForReadySafety(for: committedMode, deadline: deadline)
                } catch {
                    safety = waitForReadySafety(for: committedMode, deadline: deadline)
                    if safety != .ready {
                        safetyDetail = "The mode is active, but Caffeine Modes could not verify its safety state."
                    }
                }
            }

            return snapshot(
                committedMode,
                observed,
                .ready,
                safety: safety,
                detail: safetyDetail,
                marker: marker
            )
        } catch {
            if !preStartMutationWasAttempted, !sessionStartWasAttempted {
                if let modeError = error as? ModeControlError {
                    throw modeError
                }
                let detail = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                throw ModeControlError.backend(detail)
            }
            if targetMode == .off {
                store.ownedSessionSignature = verifiedPriorSignatureAfterFailedMutation(
                    signatureBeforeMutation,
                    deadline: deadline
                )
            } else if sessionStartWasAttempted {
                store.ownedSessionSignature = signatureAfterFailedSessionStart(
                    targetMode,
                    priorSignature: signatureBeforeMutation,
                    startCompleted: sessionStartCompleted,
                    fallbackSignature: fallbackCleanupSignature,
                    deadline: deadline
                )
            } else if preStartMutationWasAttempted {
                store.ownedSessionSignature = verifiedPriorSignatureAfterFailedMutation(
                    signatureBeforeMutation,
                    deadline: deadline
                )
            } else {
                store.ownedSessionSignature = signatureBeforeMutation
            }
            store.lastRequestedMode = .custom
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastMutationFailure = detail
            throw ModeControlError.backend(detail)
        }
    }

    public func setupReport() -> SetupReport {
        entryLock.lock()
        defer { entryLock.unlock() }
        let installed = amphetamine.isInstalled
        let version = amphetamine.installedVersion
        let supported = VersionSupport.isSupported(version)

        var automation = SetupCheckState.unchecked(reason: nil)
        var triggers = SetupCheckState.unchecked(reason: nil)
        var sessionIsActive: Bool?
        var developerDiagnosticIsActive = false

        if installed, supported {
            do {
                let state = try readAmphetamineState(deadline: makeDeadline())
                automation = .passed
                triggers = state.triggersEnabled ? .needsAction : .passed
                sessionIsActive = state.sessionIsActive
                developerDiagnosticIsActive = store.ownedSessionSignature.map {
                    $0.purpose == .readinessTest
                        && stateMatchesOwnedSignature(state, signature: $0)
                } ?? false
            } catch ModeControlError.automationDenied {
                automation = .needsAction
            } catch {
                automation = .unchecked(reason: error.localizedDescription)
            }
        }

        var screenLockState = SetupCheckState.unchecked(reason: nil)
        do {
            let screenLockDeadline = makeDeadline()
            let immediate = try screenLock.hasImmediateScreenLock(
                timeout: try remainingTime(screenLockDeadline)
            )
            try checkDeadline(screenLockDeadline)
            screenLockState = immediate ? .passed : .needsAction
        } catch {
            screenLockState = .unchecked(reason: error.localizedDescription)
        }

        let batteryProtectionStatus: BatteryProtectionStatus
        do {
            batteryProtectionStatus = try currentBatteryProtectionStatus(
                allowInspection: installed && supported,
                deadline: makeDeadline()
            )
        } catch {
            batteryProtectionStatus = BatteryProtectionStatus(
                requirement: batteryProtectionRequirement.batteryProtectionRequirement,
                configuration: nil
            )
        }

        return SetupReport(
            amphetamineInstalled: installed,
            supportedVersion: supported,
            detectedVersion: version,
            automation: automation,
            triggers: triggers,
            screenLock: screenLockState,
            powerProtect: powerProtect.inspect(for: AmphetamineGeneration(version: version)),
            batteryProtection: batteryProtectionStatus,
            developerDiagnosticPassed: store.closedDisplayReadinessPassed,
            developerDiagnosticIsActive: developerDiagnosticIsActive,
            amphetamineSessionIsActive: sessionIsActive,
            nativeWorkIsActive: workMarker != nil
        )
    }

    public func disableTriggers() throws {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        try requireAmphetamine()
        do {
            try setTriggers(enabled: false, deadline: deadline)
            guard try !readAmphetamineState(deadline: deadline).triggersEnabled else {
                throw ModeControlError.verificationFailed("Amphetamine Triggers are still enabled.")
            }
        } catch {
            if let recovered = readStateForCleanup(deadline: deadline),
               !recovered.triggersEnabled {
                return
            }
            throw error
        }
    }

    public func runClosedDisplayReadinessTest(
        authorizingSessionReplacement: Bool
    ) throws {
        entryLock.lock()
        defer { entryLock.unlock() }
        let preflightDeadline = makeDeadline()
        guard workMarker == nil else {
            throw ModeControlError.verificationFailed("Turn Work off before the diagnostic.")
        }
        let preflightState = try preflight(.work, deadline: preflightDeadline)
        guard powerProtect.inspect(for: AmphetamineGeneration(version: amphetamine.installedVersion)).isReady else {
            throw ModeControlError.powerProtectMissing
        }
        let current = reconcile(deadline: preflightDeadline)
        guard current.requestedMode == .off else {
            throw ModeControlError.verificationFailed("Turn the current session Off before the diagnostic.")
        }
        guard authorizingSessionReplacement else {
            throw ModeControlError.sessionStartRequiresConfirmation
        }

        let deadline = makeDeadline(timeout: readinessTimeout)
        let targetMode = OperatingMode.travel(
            durationMinutes: 1,
            expiresAt: clock.now.addingTimeInterval(60)
        )
        try requireBatteryProtection(for: targetMode, deadline: deadline)
        var fallbackSignature: OwnedSessionSignature?
        do {
            try amphetamine.startTimedSession(
                minutes: 1,
                displaySleepAllowed: true,
                timeout: try remainingMutationTime(deadline)
            )
            fallbackSignature = persistProvisionalCleanupSignature(
                for: targetMode,
                preflightState: preflightState
            )
            try checkDeadline(deadline)
            try amphetamine.setClosedDisplayMode(
                enabled: true,
                timeout: try remainingMutationTime(deadline)
            )
            fallbackSignature = persistProvisionalCleanupSignature(
                for: targetMode,
                preflightState: preflightState,
                closedDisplayModeEnabled: true
            )
            try checkDeadline(deadline)
            let state = try readAmphetamineState(deadline: deadline)
            let committedMode = modeAnchoredToObservedTimer(targetMode, observed: state)
            try verifySession(state, for: targetMode, check: .diagnostic)
            fallbackSignature = OwnedSessionSignature(
                mode: committedMode,
                startedAt: clock.now,
                purpose: .readinessTest,
                expectedState: state
            )
            store.lastRequestedMode = .custom
            store.ownedSessionSignature = fallbackSignature
            store.closedDisplayReadinessPassed = true
            lastMutationFailure = nil
        } catch {
            store.closedDisplayReadinessPassed = false
            store.lastRequestedMode = .custom
            store.ownedSessionSignature = readinessCleanupSignature(
                fallbackSignature,
                targetMode: targetMode,
                deadline: deadline
            )
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastMutationFailure = detail
            throw error
        }
    }

    public func handleScreenUnlocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        let current = reconcile(deadline: deadline)
        guard current.health == .ready,
              current.requestedMode.isAwayMode,
              let marker = current.ownershipMarker,
              marker.purpose == .activeMode,
              marker.id == expectedOwnershipID,
              let observed = current.observedState,
              stateMatchesOwnedSignature(observed, signature: marker)
        else { return current }
        guard try !screenLockState.screenIsLocked() else { return current }
        return postUnlockChoiceSnapshot(current)
    }

    public func sleepDisplaysIfLocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        let current = reconcile(deadline: deadline)
        let mode = current.requestedMode
        guard current.health == .ready,
              mode.turnsDisplaysOffWhileLocked,
              let marker = current.ownershipMarker,
              marker.purpose == .activeMode,
              marker.id == expectedOwnershipID,
              ownsDisplaySession(current, marker: marker)
        else { return current }

        guard try screenLockState.screenIsLocked() else {
            return mode.isAwayMode ? postUnlockChoiceSnapshot(current) : current
        }
        let refreshed = reconcile(deadline: deadline)
        guard refreshed.health == .ready,
              refreshed.requestedMode == mode,
              let refreshedMarker = refreshed.ownershipMarker,
              refreshedMarker.id == marker.id,
              refreshedMarker.purpose == .activeMode,
              ownsDisplaySession(refreshed, marker: refreshedMarker)
        else { return refreshed }
        if refreshed.safety == .nightUnlocked {
            return postUnlockChoiceSnapshot(refreshed)
        }
        guard refreshed.safety != .nightLockStateUnavailable else {
            return refreshed
        }
        guard try screenLockState.screenIsLocked() else {
            return mode.isAwayMode ? postUnlockChoiceSnapshot(refreshed) : refreshed
        }
        // Sleeping monitors can disconnect, triggering another display change.
        if displayState.currentState() == .allAsleep {
            let safety = currentSafety(for: mode)
            if safety == .nightUnlocked {
                return postUnlockChoiceSnapshot(refreshed)
            }
            return snapshot(
                refreshed.requestedMode,
                refreshed.observedState,
                refreshed.health,
                safety: safety,
                marker: refreshedMarker
            )
        }
        do {
            try display.sleepDisplay(timeout: try remainingTime(deadline))
            try checkDeadline(deadline)
        } catch {
            let safety = waitForReadySafety(for: mode, deadline: deadline)
            if safety == .nightUnlocked {
                return postUnlockChoiceSnapshot(refreshed)
            }
            return snapshot(
                refreshed.requestedMode,
                refreshed.observedState,
                refreshed.health,
                safety: safety,
                detail: safety == .ready
                    ? nil
                    : "\(mode.displayName) is active, but Caffeine Modes could not verify that every display is off.",
                marker: refreshedMarker
            )
        }
        let safety = waitForReadySafety(for: mode, deadline: deadline)
        if safety == .nightUnlocked {
            return postUnlockChoiceSnapshot(refreshed)
        }
        return snapshot(
            refreshed.requestedMode,
            refreshed.observedState,
            refreshed.health,
            safety: safety,
            marker: refreshedMarker
        )
    }

    public func retryNightDisplaySleep(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        try retrySafetyAction(for: .night, expectedOwnershipID: expectedOwnershipID)
    }

    public func retryTravelLock(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        return try retrySafetyActionLocked(for: .travel, expectedOwnershipID: expectedOwnershipID)
    }

    private func retrySafetyAction(
        for target: SafetyRetryTarget,
        expectedOwnershipID: UUID?
    ) throws -> ModeSnapshot {
        entryLock.lock()
        defer { entryLock.unlock() }
        return try retrySafetyActionLocked(for: target, expectedOwnershipID: expectedOwnershipID)
    }

    private func retrySafetyActionLocked(
        for target: SafetyRetryTarget,
        expectedOwnershipID: UUID?
    ) throws -> ModeSnapshot {
        let deadline = makeDeadline()
        let current = reconcile(deadline: deadline)
        guard current.health == .ready,
              target.matches(current.requestedMode),
              let marker = current.ownershipMarker,
              marker.purpose == .activeMode,
              marker.id == expectedOwnershipID,
              let observed = current.observedState,
              stateMatchesOwnedSignature(observed, signature: marker)
        else { return current }

        do {
            try display.sleepDisplay(timeout: try remainingTime(deadline))
            try checkDeadline(deadline)
            return snapshot(
                current.requestedMode,
                observed,
                .ready,
                safety: waitForReadySafety(for: current.requestedMode, deadline: deadline),
                marker: marker
            )
        } catch {
            let safety = waitForReadySafety(for: current.requestedMode, deadline: deadline)
            return snapshot(
                current.requestedMode,
                observed,
                .ready,
                safety: safety,
                detail: safety == .ready
                    ? nil
                    : "The mode is active, but Caffeine Modes could not verify its safety state.",
                marker: marker
            )
        }
    }

    private func ownsDisplaySession(_ current: ModeSnapshot, marker: OwnedSessionSignature) -> Bool {
        if current.requestedMode == .work { return workMarker?.id == marker.id }
        guard let observed = current.observedState else { return false }
        return stateMatchesOwnedSignature(observed, signature: marker)
    }

    private func postUnlockChoiceSnapshot(_ current: ModeSnapshot) -> ModeSnapshot {
        snapshot(
            current.requestedMode,
            current.observedState,
            current.health,
            safety: unlockedSafety(for: current.requestedMode),
            detail: "You unlocked your Mac. Choose Off or Work.",
            marker: current.ownershipMarker,
            requiresPostUnlockChoice: true
        )
    }

    public func hasActiveSessionForQuit() throws -> Bool {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        guard amphetamine.isInstalled else {
            store.ownedSessionSignature = nil
            store.lastRequestedMode = .off
            lastMutationFailure = nil
            return false
        }
        try requireAmphetamine()
        guard amphetamine.isRunning else {
            finalizeVerifiedOff()
            return false
        }
        let before = try readAmphetamineState(deadline: deadline)
        if !before.sessionIsActive {
            store.ownedSessionSignature = nil
            store.lastRequestedMode = .off
            lastMutationFailure = nil
            return false
        }
        return true
    }

    public func endActiveSessionForQuit() throws {
        entryLock.lock()
        defer { entryLock.unlock() }
        let deadline = makeDeadline()
        try requireAmphetamine()
        let before = try readAmphetamineState(deadline: deadline)
        guard before.sessionIsActive else {
            store.ownedSessionSignature = nil
            store.lastRequestedMode = .off
            lastMutationFailure = nil
            return
        }

        let priorSignature = store.ownedSessionSignature.flatMap { signature in
            stateMatchesOwnedSignature(before, signature: signature) ? signature : nil
        }
        do {
            try endAmphetamineSession(deadline: deadline)
            let observed = try readAmphetamineState(deadline: deadline)
            guard !observed.sessionIsActive else {
                throw ModeControlError.verificationFailed("Amphetamine still reports an active session. Caffeine Modes will stay open.")
            }
            finalizeVerifiedOff()
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if let recovered = readStateForCleanup(deadline: deadline) {
                if !recovered.sessionIsActive {
                    finalizeVerifiedOff()
                    return
                }
                store.ownedSessionSignature = failedQuitCleanupSignature(
                    priorSignature,
                    observed: recovered
                )
            } else {
                store.ownedSessionSignature = failedQuitCleanupSignature(
                    priorSignature,
                    observed: before
                )
            }
            store.lastRequestedMode = .custom
            lastMutationFailure = detail
            throw ModeControlError.backend(detail)
        }
    }

    private func finalizeVerifiedOff() {
        store.ownedSessionSignature = nil
        store.lastRequestedMode = .off
        lastMutationFailure = nil
    }

    private func failedQuitCleanupSignature(
        _ priorSignature: OwnedSessionSignature?,
        observed: AmphetamineState
    ) -> OwnedSessionSignature? {
        guard let priorSignature,
              stateMatchesOwnedSignature(observed, signature: priorSignature)
        else { return nil }
        let recoveredMode = modeAnchoredToObservedTimer(
            priorSignature.mode,
            observed: observed
        )
        return cleanupSignature(
            id: priorSignature.id,
            mode: recoveredMode,
            startedAt: priorSignature.startedAt,
            observed: observed
        )
    }

    private func preflight(
        _ mode: OperatingMode,
        deadline: OperationDeadline
    ) throws -> AmphetamineState {
        try requireAmphetamine()
        let state: AmphetamineState
        do {
            state = try readAmphetamineState(deadline: deadline)
        } catch let error as ModeControlError {
            throw error
        } catch {
            throw ModeControlError.backend(error.localizedDescription)
        }

        if mode != .off {
            guard !state.triggersEnabled else { throw ModeControlError.triggersEnabled }
        }

        if mode.policy.requiresBatteryProtection {
            try requireBatteryProtection(for: mode, deadline: deadline)
            guard powerProtect.inspect(for: AmphetamineGeneration(version: amphetamine.installedVersion)).isReady else {
                throw ModeControlError.powerProtectMissing
            }
        }
        if mode.policy.requiresImmediateLockPolicy {
            guard try screenLock.hasImmediateScreenLock(timeout: try remainingTime(deadline)) else {
                throw ModeControlError.screenLockNotImmediate
            }
            try checkDeadline(deadline)
        }
        return state
    }

    private func currentBatteryProtectionStatus(
        allowInspection: Bool = true,
        deadline: OperationDeadline
    ) throws -> BatteryProtectionStatus {
        let requirement = batteryProtectionRequirement.batteryProtectionRequirement
        guard allowInspection else {
            return BatteryProtectionStatus(requirement: requirement, configuration: nil)
        }
        guard requirement.isRequired else {
            return BatteryProtectionStatus(
                requirement: batteryProtectionRequirement.batteryProtectionRequirement,
                configuration: nil
            )
        }
        guard AmphetamineGeneration(version: amphetamine.installedVersion) == .five else {
            var status = BatteryProtectionStatus(requirement: requirement, configuration: nil)
            status.observation = .unsupportedSettings
            return status
        }
        let configuration: AmphetamineBatteryProtectionConfiguration?
        do {
            configuration = try batteryProtection.inspect(timeout: try remainingTime(deadline))
        } catch AmphetaminePreferencesError.accessDenied {
            try checkDeadline(deadline)
            var status = BatteryProtectionStatus(
                requirement: batteryProtectionRequirement.batteryProtectionRequirement,
                configuration: nil
            )
            if status.requirement.isRequired {
                status.observation = .accessDenied
            }
            return status
        }
        try checkDeadline(deadline)
        return BatteryProtectionStatus(
            requirement: batteryProtectionRequirement.batteryProtectionRequirement,
            configuration: configuration
        )
    }

    private func requireBatteryProtection(
        for mode: OperatingMode,
        deadline: OperationDeadline
    ) throws {
        guard mode.policy.requiresBatteryProtection else { return }
        let status = try currentBatteryProtectionStatus(deadline: deadline)
        guard status.isReady else {
            throw ModeControlError.batteryProtectionNotConfigured(mode, status)
        }
        if let error = lowBatteryError(for: mode, requirement: status.requirement) {
            throw error
        }
    }

    private func lowBatteryError(
        for mode: OperatingMode, requirement: BatteryProtectionRequirement
    ) -> ModeControlError? {
        guard requirement.isRequired, let charge = batteryLevel.currentChargePercent(),
              charge < requirement.thresholdPercent else { return nil }
        return .batteryBelowProtectionLimit(
            mode: mode, chargePercent: charge, limitPercent: requirement.thresholdPercent
        )
    }

    private func verifySession(
        _ state: AmphetamineState, for mode: OperatingMode, check: AmphetamineState.Check
    ) throws {
        guard var problem = state.mismatch(for: mode, check: check) else { return }
        if !state.sessionIsActive, mode.policy.requiresBatteryProtection,
           let error = lowBatteryError(for: mode, requirement: batteryProtectionRequirement.batteryProtectionRequirement) {
            problem += " " + error.localizedDescription
        }
        throw ModeControlError.verificationFailed(problem)
    }

    private func requireSafeContextBeforeReplacingActiveClosedDisplaySession(
        _ state: AmphetamineState,
        sourceMode: OperatingMode,
        targetMode: OperatingMode
    ) throws {
        guard case .activeSession(enabled: true) = state.closedDisplayPolicy else {
            return
        }
        guard clamshellContext.currentContext().permitsActiveClosedDisplaySessionReplacement else {
            throw ModeControlError.openLidBeforeReplacingClosedDisplaySession(
                from: sourceMode,
                to: targetMode
            )
        }
    }

    private func makeDeadline(timeout: TimeInterval? = nil) -> OperationDeadline {
        OperationDeadline(expiresAt: monotonicClock.now + (timeout ?? operationTimeout))
    }

    private func remainingTime(_ deadline: OperationDeadline) throws -> TimeInterval {
        let remaining = deadline.expiresAt - monotonicClock.now
        guard remaining > 0 else { throw ModeControlError.operationTimedOut }
        return remaining
    }

    private func checkDeadline(_ deadline: OperationDeadline) throws {
        _ = try remainingTime(deadline)
    }

    private func remainingMutationTime(_ deadline: OperationDeadline) throws -> TimeInterval {
        let mutationTime = try remainingTime(deadline) - mutationRecoveryReserve
        guard mutationTime > 0 else { throw ModeControlError.operationTimedOut }
        return mutationTime
    }

    private func readAmphetamineState(deadline: OperationDeadline) throws -> AmphetamineState {
        let state = try amphetamine.readState(timeout: try remainingTime(deadline))
        try checkDeadline(deadline)
        return state
    }

    private func endAmphetamineSession(deadline: OperationDeadline) throws {
        try amphetamine.endSession(timeout: try remainingMutationTime(deadline))
        try checkDeadline(deadline)
    }

    private func setTriggers(enabled: Bool, deadline: OperationDeadline) throws {
        try amphetamine.setTriggers(enabled: enabled, timeout: try remainingMutationTime(deadline))
        try checkDeadline(deadline)
    }

    private func signatureAfterFailedSessionStart(
        _ targetMode: OperatingMode,
        priorSignature: OwnedSessionSignature?,
        startCompleted: Bool,
        fallbackSignature: OwnedSessionSignature?,
        deadline: OperationDeadline
    ) -> OwnedSessionSignature? {
        guard let observed = readStateForCleanup(deadline: deadline) else {
            return startCompleted ? fallbackSignature : nil
        }
        guard observed.sessionIsActive else { return nil }

        guard startCompleted else { return nil }

        if let priorSignature,
           !sameModePolicy(targetMode, priorSignature.mode),
           stateMatchesOwnedSignature(observed, signature: priorSignature) {
            return priorSignature
        }

        guard stateMatchesStartedSession(observed, targetMode: targetMode) else { return nil }

        let cleanupMode = modeAnchoredToObservedTimer(targetMode, observed: observed)
        return cleanupSignature(mode: cleanupMode, observed: observed)
    }

    private func sameModePolicy(_ lhs: OperatingMode, _ rhs: OperatingMode) -> Bool {
        switch (lhs, rhs) {
        case (.night, .night):
            return true
        case let (.travel(lhsDuration, _), .travel(rhsDuration, _)):
            return lhsDuration == rhsDuration
        default:
            return false
        }
    }

    private func verifiedPriorSignatureAfterFailedMutation(
        _ priorSignature: OwnedSessionSignature?,
        deadline: OperationDeadline
    ) -> OwnedSessionSignature? {
        guard let priorSignature,
              let observed = readStateForCleanup(deadline: deadline),
              stateMatchesOwnedSignature(observed, signature: priorSignature)
        else { return nil }
        return priorSignature
    }

    private func readStateForCleanup(deadline: OperationDeadline) -> AmphetamineState? {
        try? readAmphetamineState(deadline: deadline)
    }

    private func readinessCleanupSignature(
        _ signature: OwnedSessionSignature?,
        targetMode: OperatingMode,
        deadline: OperationDeadline
    ) -> OwnedSessionSignature? {
        guard let observed = readStateForCleanup(deadline: deadline),
              let signature
        else { return nil }
        let recoveredMode = modeAnchoredToObservedTimer(targetMode, observed: observed)
        guard observedReadinessDurationMatchesRequest(observed, mode: targetMode),
              stateMatchesRecoverableReadinessSession(observed, mode: recoveredMode)
        else { return nil }
        return cleanupSignature(
            id: signature.id,
            mode: recoveredMode,
            startedAt: signature.startedAt,
            observed: observed
        )
    }

    @discardableResult
    private func persistProvisionalCleanupSignature(
        for targetMode: OperatingMode,
        preflightState: AmphetamineState,
        closedDisplayModeEnabled: Bool? = nil
    ) -> OwnedSessionSignature {
        let remainingSeconds: Int
        if case let .travel(_, expiresAt) = targetMode {
            remainingSeconds = max(1, Int(expiresAt.timeIntervalSince(clock.now).rounded(.up)))
        } else {
            remainingSeconds = 0
        }
        let expectedState = AmphetamineState(
            sessionIsActive: true,
            displaySleepAllowed: true,
            closedDisplayModeEnabled: closedDisplayModeEnabled
                ?? preflightState.closedDisplayModeEnabled,
            triggersEnabled: false,
            sessionTimeRemainingSeconds: remainingSeconds
        )
        let signature = cleanupSignature(
            mode: targetMode,
            observed: expectedState
        )
        store.lastRequestedMode = .custom
        store.ownedSessionSignature = signature
        return signature
    }

    private func stateMatchesStartedSession(
        _ state: AmphetamineState,
        targetMode: OperatingMode
    ) -> Bool {
        guard state.sessionIsActive else { return false }
        switch targetMode {
        case .work:
            return false
        case .night:
            return state.displaySleepAllowed && state.sessionTimeRemainingSeconds == 0
        case let .travel(durationMinutes, _):
            let requestedSeconds = durationMinutes * 60
            return state.displaySleepAllowed
                && state.sessionTimeRemainingSeconds > 0
                && state.sessionTimeRemainingSeconds <= requestedSeconds
                && state.sessionTimeRemainingSeconds >= requestedSeconds - 30
        case .off, .custom:
            return false
        }
    }

    private func stateMatchesRecoverableReadinessSession(
        _ state: AmphetamineState,
        mode: OperatingMode
    ) -> Bool {
        guard case let .travel(_, expiresAt) = mode,
              state.sessionIsActive,
              state.displaySleepAllowed,
              !state.triggersEnabled,
              state.sessionTimeRemainingSeconds > 0
        else { return false }
        let expectedRemaining = Int(expiresAt.timeIntervalSince(clock.now).rounded(.up))
        return expectedRemaining > 0
            && abs(state.sessionTimeRemainingSeconds - expectedRemaining) <= 5
    }

    private func observedReadinessDurationMatchesRequest(
        _ state: AmphetamineState,
        mode: OperatingMode
    ) -> Bool {
        guard case let .travel(durationMinutes, _) = mode else { return false }
        return state.sessionTimeRemainingSeconds > 0
            && state.sessionTimeRemainingSeconds <= durationMinutes * 60
    }

    private func cleanupSignature(
        id: UUID = UUID(),
        mode: OperatingMode,
        startedAt: Date? = nil,
        observed: AmphetamineState
    ) -> OwnedSessionSignature {
        OwnedSessionSignature(
            id: id,
            mode: mode,
            startedAt: startedAt ?? clock.now,
            purpose: .pendingCleanup,
            expectedState: observed
        )
    }

    private func requireAmphetamine() throws {
        guard amphetamine.isInstalled else { throw ModeControlError.amphetamineMissing }
        guard VersionSupport.isSupported(amphetamine.installedVersion) else {
            throw ModeControlError.unsupportedVersion(found: amphetamine.installedVersion)
        }
    }

    private func validate(_ mode: OperatingMode) throws {
        if mode == .custom {
            throw ModeControlError.verificationFailed(
                "Custom is an observed state and cannot be selected."
            )
        }
        if case let .travel(durationMinutes, _) = mode,
           !OperatingMode.allowedTravelDurations.contains(durationMinutes) {
            throw ModeControlError.invalidTravelDuration(durationMinutes)
        }
    }

    private func modeAnchoredToObservedTimer(
        _ mode: OperatingMode,
        observed: AmphetamineState
    ) -> OperatingMode {
        guard case let .travel(durationMinutes, _) = mode,
              observed.sessionTimeRemainingSeconds > 0
        else { return mode }
        return .travel(
            durationMinutes: durationMinutes,
            expiresAt: clock.now.addingTimeInterval(TimeInterval(observed.sessionTimeRemainingSeconds))
        )
    }

    private func modeAnchoredAfterConfirmedStart(_ mode: OperatingMode) -> OperatingMode {
        guard case let .travel(durationMinutes, _) = mode else { return mode }
        return .travel(
            durationMinutes: durationMinutes,
            expiresAt: clock.now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        )
    }

    private func stateMatchesOwnedSignature(
        _ state: AmphetamineState,
        signature: OwnedSessionSignature
    ) -> Bool {
        guard signature.mode != .work else { return false }
        guard signature.purpose != .activeMode else {
            return state.mismatch(for: signature.mode, check: .ongoing(clock.now)) == nil
        }
        guard let expected = signature.expectedState else { return false }
        return state.sessionIsActive == expected.sessionIsActive
            && state.displaySleepAllowed == expected.displaySleepAllowed
            && state.closedDisplayModeEnabled == expected.closedDisplayModeEnabled
            && cleanupTimerMatches(state, expected: expected, mode: signature.mode)
    }

    private func migratedLegacyTravelSignature(
        _ signature: OwnedSessionSignature,
        observed state: AmphetamineState
    ) -> OwnedSessionSignature? {
        guard signature.usesLegacyProjectionFormat,
              signature.purpose == .activeMode,
              case let .travel(durationMinutes, _) = signature.mode,
              state.sessionIsActive,
              state.displaySleepAllowed,
              state.closedDisplayModeEnabled,
              state.sessionTimeRemainingSeconds > 0,
              state.sessionTimeRemainingSeconds <= durationMinutes * 60
        else { return nil }

        let migratedMode = OperatingMode.travel(
            durationMinutes: durationMinutes,
            expiresAt: clock.now.addingTimeInterval(TimeInterval(state.sessionTimeRemainingSeconds))
        )
        return OwnedSessionSignature(
            id: signature.id,
            mode: migratedMode,
            startedAt: signature.startedAt
        )
    }

    private func cleanupTimerMatches(
        _ state: AmphetamineState,
        expected: AmphetamineState,
        mode: OperatingMode
    ) -> Bool {
        guard expected.sessionTimeRemainingSeconds > 0 else {
            return state.sessionTimeRemainingSeconds == expected.sessionTimeRemainingSeconds
        }
        guard case let .travel(_, expiresAt) = mode,
              state.sessionTimeRemainingSeconds > 0
        else { return false }
        let expectedRemaining = Int(expiresAt.timeIntervalSince(clock.now).rounded(.up))
        return expectedRemaining > 0
            && abs(state.sessionTimeRemainingSeconds - expectedRemaining) <= 5
    }

    private func snapshot(
        _ mode: OperatingMode,
        _ state: AmphetamineState?,
        _ health: ControlHealth,
        safety: ModeSafety = .ready,
        detail: String? = nil,
        marker: OwnedSessionSignature? = nil,
        requiresPostUnlockChoice: Bool = false
    ) -> ModeSnapshot {
        ModeSnapshot(
            requestedMode: mode,
            observedState: state,
            ownershipMarker: marker ?? store.ownedSessionSignature,
            health: health,
            safety: safety,
            detail: detail,
            requiresPostUnlockChoice: requiresPostUnlockChoice
        )
    }

    private func snapshotFrom(error: Error) -> ModeSnapshot {
        let controlError = error as? ModeControlError
        let health: ControlHealth
        switch controlError {
        case .automationDenied: health = .automationDenied
        case .amphetamineMissing: health = .amphetamineMissing
        case .unsupportedVersion: health = .unsupportedVersion
        default: health = .backendMismatch
        }
        return snapshot(.custom, nil, health, detail: error.localizedDescription)
    }

    private func currentSafety(for mode: OperatingMode) -> ModeSafety {
        switch mode {
        case .night:
            do {
                guard try screenLockState.screenIsLocked() else { return .nightUnlocked }
            } catch {
                return .nightLockStateUnavailable
            }
            switch displayState.currentState() {
            case .allAsleep: return .ready
            case .visible: return .nightDisplaysVisible
            case .unavailable: return .nightDisplayStateUnavailable
            }
        case .travel:
            do {
                return try screenLockState.screenIsLocked() ? .ready : .travelUnlocked
            } catch {
                return .travelLockStateUnavailable
            }
        case .off, .work, .custom:
            return .ready
        }
    }

    private func waitForReadySafety(
        for mode: OperatingMode,
        deadline: OperationDeadline
    ) -> ModeSafety {
        var safety = currentSafety(for: mode)
        while safety != .ready {
            let remaining = deadline.expiresAt - monotonicClock.now
            guard remaining > 0 else { return safety }
            safetyPollWaiter.wait(for: min(safetyPollInterval, remaining))
            safety = currentSafety(for: mode)
        }
        return safety
    }

    private func unlockedSafety(for mode: OperatingMode) -> ModeSafety {
        switch mode {
        case .night: .nightUnlocked
        case .travel: .travelUnlocked
        case .off, .work, .custom: .ready
        }
    }
}

private enum SafetyRetryTarget {
    case night
    case travel

    func matches(_ mode: OperatingMode) -> Bool {
        switch (self, mode) {
        case (.night, .night), (.travel, .travel): true
        default: false
        }
    }
}

private struct OperationDeadline {
    let expiresAt: TimeInterval
}
