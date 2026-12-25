import AppKit
import CaffeineModesAppSupport
import CaffeineModesCore

@MainActor
final class ScreenLifecycleController: NSObject {
    enum Operation {
        case unlockCheck(UUID)
        case resleep(UUID)

        var ownershipID: UUID {
            switch self {
            case let .unlockCheck(id), let .resleep(id): id
            }
        }

        var kind: Kind {
            switch self {
            case .unlockCheck: .unlockCheck
            case .resleep: .resleep
            }
        }

        enum Kind {
            case unlockCheck
            case resleep
        }
    }

    private let runner: ScreenLifecycleRunner
    private let didFinish: (ModeSnapshot?, Error?, Operation.Kind) -> Void
    private var enforcer: DisplayOffEnforcer
    private let makeEnforcer: () -> DisplayOffEnforcer
    private var activity = ScreenLifecycleActivity()
    private var enforcementTimer: Timer?
    private var unlockRetryTimer: Timer?
    private var activeOperation: Operation?
    private var observedMode: OperatingMode = .off
    private var observedOwnershipID: UUID?
    private var unlockEventIsPending = false
    private var observationInFlight = false
    private var observationPending = false

    var onUnlockEvent: (() -> Void)?

    var isBusy: Bool { activity.isBusy }

    static func completionSucceeded(
        for operation: Operation.Kind,
        snapshot: ModeSnapshot
    ) -> Bool {
        switch operation {
        case .unlockCheck:
            return true
        case .resleep:
            return snapshot.requiresPostUnlockChoice || snapshot.safety == .ready
        }
    }

    init(
        controller: ModeControlling,
        observer: LockedDisplayObserving,
        makeEnforcer: @escaping () -> DisplayOffEnforcer = { DisplayOffEnforcer() },
        didFinish: @escaping (ModeSnapshot?, Error?, Operation.Kind) -> Void
    ) {
        self.runner = ScreenLifecycleRunner(controller: controller, observer: observer)
        self.makeEnforcer = makeEnforcer
        self.enforcer = makeEnforcer()
        self.didFinish = didFinish
        super.init()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self,
            selector: #selector(displayMayHaveChanged),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(displayMayHaveChanged),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(displayMayHaveChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self,
            selector: #selector(screenDidUnlock),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
        distributed.addObserver(
            self,
            selector: #selector(screenDidLock),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private var lifecycleIsActive: Bool { observedOwnershipID != nil }

    func modeDidChange(snapshot: ModeSnapshot, restoredSession: Bool = false) {
        guard LifecycleObservationPolicy.accepts(snapshot) else { return }
        let mode = snapshot.requestedMode
        let needsLifecycle = mode.isAwayMode || mode.turnsDisplaysOffWhileLocked
        let ownershipID = needsLifecycle ? snapshot.ownershipMarker?.id : nil
        let identityChanged = observedOwnershipID != ownershipID
        if identityChanged {
            cancelTimers()
            enforcer = makeEnforcer()
            unlockEventIsPending = false
        }
        observedMode = mode
        observedOwnershipID = ownershipID
        activity.modeDidChange(
            awayModeIsActive: ownershipID != nil,
            identityChanged: identityChanged
        )
        if snapshot.requiresPostUnlockChoice {
            activity.verifiedUnlockObserved()
            unlockEventIsPending = false
        }
        if restoredSession, mode.isAwayMode {
            checkForUnlock()
        }
        // A status refresh can catch a lit display even when macOS misses the wake notification.
        evaluateDisplays()
    }

    @objc private func displayMayHaveChanged(_ notification: Notification) {
        if observedMode.isAwayMode {
            activity.beginDisplayVisibilityEvent()
            checkForUnlock()
        }
        evaluateDisplays()
    }

    @objc private func screenDidLock(_ notification: Notification) {
        evaluateDisplays()
    }

    @objc private func screenDidUnlock(_ notification: Notification) {
        unlockEventIsPending = true
        onUnlockEvent?()
        activity.beginUnlockEvent()
        checkForUnlock()
        evaluateDisplays()
    }

    // MARK: - Displays

    private func evaluateDisplays() {
        if case .resleep = activeOperation { return }
        guard observedMode.turnsDisplaysOffWhileLocked, let ownershipID = observedOwnershipID else {
            enforcementTimer?.invalidate()
            enforcementTimer = nil
            return
        }
        guard !observationInFlight else {
            observationPending = true
            return
        }
        observationInFlight = true
        runner.observeLockedDisplays { [weak self] observation in
            guard let self else { return }
            self.observationInFlight = false
            let pending = self.observationPending
            self.observationPending = false
            if self.observedOwnershipID == ownershipID { self.act(on: observation) }
            if pending { self.evaluateDisplays() }
        }
    }

    private func displayAction(_ observation: LockedDisplayObservation, now: TimeInterval) -> DisplayOffEnforcer.Action {
        enforcer.observe(.init(
            now: now,
            locked: observation.locked,
            anyDisplayLit: observation.anyDisplayLit,
            secondsSinceRealInput: observation.secondsSinceRealInput
        ))
    }

    private func act(on observation: LockedDisplayObservation) {
        if case .resleep = activeOperation { return }
        guard observedMode.turnsDisplaysOffWhileLocked, lifecycleIsActive else {
            enforcementTimer?.invalidate()
            enforcementTimer = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        enforcementTimer?.invalidate()
        enforcementTimer = nil
        switch displayAction(observation, now: now) {
        case .none:
            break
        case let .wait(until):
            enforcementTimer = LifecycleTimerScheduler.schedule(after: max(0.05, until - now)) { [weak self] in
                self?.enforcementTimer = nil
                self?.evaluateDisplays()
            }
        case .sleepDisplaysNow:
            requestDisplaySleep(deferred: false)
        }
    }

    private func requestDisplaySleep(deferred: Bool) {
        guard observedMode.turnsDisplaysOffWhileLocked, let ownershipID = observedOwnershipID else { return }
        if case .resleep = activeOperation { return }
        guard activity.requestResleep() else { return }
        activeOperation = .resleep(ownershipID)
        guard deferred else {
            sleepDisplays(for: ownershipID)
            return
        }
        // Reserve the operation while checking for input that arrived during the unlock check.
        runner.observeLockedDisplays { [weak self] observation in
            guard let self else { return }
            if self.observedOwnershipID == ownershipID,
               self.displayAction(observation, now: ProcessInfo.processInfo.systemUptime) == .sleepDisplaysNow {
                self.sleepDisplays(for: ownershipID)
            } else {
                self.activeOperation = nil
                self.perform(self.activity.finishResleep(succeeded: true, awayModeIsActive: self.lifecycleIsActive))
                self.evaluateDisplays()
            }
        }
    }

    private func sleepDisplays(for ownershipID: UUID) {
        runner.sleepDisplaysIfLocked(expectedOwnershipID: ownershipID) { [weak self] result, observation in
            guard let self else { return }
            if self.observedOwnershipID == ownershipID {
                self.enforcer.sleepAttemptFinished(
                    displaysNowOff: !(observation.locked && observation.anyDisplayLit),
                    now: ProcessInfo.processInfo.systemUptime
                )
            }
            self.finish(result)
            self.evaluateDisplays()
        }
    }

    // MARK: - Unlock

    private func checkForUnlock() {
        guard observedMode.isAwayMode, let ownershipID = observedOwnershipID else { return }
        unlockRetryTimer?.invalidate()
        unlockRetryTimer = nil
        guard activity.requestUnlockCheck() else { return }
        activeOperation = .unlockCheck(ownershipID)
        runner.handleScreenUnlocked(expectedOwnershipID: ownershipID) { [weak self] result in
            self?.finish(result)
        }
    }

    // MARK: - Completion

    private func finish(_ result: Result<ModeSnapshot, Error>) {
        guard let completedOperation = activeOperation else { return }
        activeOperation = nil
        let operationIsCurrent = lifecycleIsActive
            && observedOwnershipID == completedOperation.ownershipID
        var succeeded = true
        if operationIsCurrent {
            switch result {
            case let .success(snapshot) where LifecycleObservationPolicy.accepts(snapshot):
                switch completedOperation {
                case .unlockCheck:
                    // macOS can send the unlock notification before the session state updates.
                    if snapshot.requiresPostUnlockChoice {
                        unlockEventIsPending = false
                    } else if unlockEventIsPending {
                        succeeded = false
                    }
                case .resleep:
                    break
                }
                modeDidChange(snapshot: snapshot)
                didFinish(snapshot, nil, completedOperation.kind)
            case let .success(snapshot):
                succeeded = false
                let error = ModeControlError.backend(
                    snapshot.detail ?? "Caffeine Modes could not verify the active Amphetamine session."
                )
                didFinish(snapshot, error, completedOperation.kind)
            case let .failure(error):
                succeeded = false
                didFinish(nil, error, completedOperation.kind)
            }
        }
        let followUp: ScreenLifecycleFollowUp
        switch completedOperation {
        case .unlockCheck:
            followUp = activity.finishUnlockCheck(
                succeeded: succeeded,
                awayModeIsActive: lifecycleIsActive
            )
            if followUp == .none { unlockEventIsPending = false }
        case .resleep:
            // The enforcer owns retries and backoff for display sleep.
            followUp = activity.finishResleep(
                succeeded: true,
                awayModeIsActive: lifecycleIsActive
            )
        }
        perform(followUp)
    }

    private func perform(_ followUp: ScreenLifecycleFollowUp) {
        switch followUp {
        case .none:
            break
        case .checkUnlockNow:
            checkForUnlock()
        case .retryUnlockAfterDelay:
            unlockRetryTimer?.invalidate()
            unlockRetryTimer = LifecycleTimerScheduler.schedule(after: 1) { [weak self] in
                self?.checkForUnlock()
            }
        case .resleepNow:
            requestDisplaySleep(deferred: true)
        case .retryResleepAfterDelay:
            evaluateDisplays()
        }
    }

    private func cancelTimers() {
        enforcementTimer?.invalidate()
        enforcementTimer = nil
        unlockRetryTimer?.invalidate()
        unlockRetryTimer = nil
    }
}

@MainActor
enum LifecycleTimerScheduler {
    static func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { _ in
            MainActor.assumeIsolated {
                action()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        return timer
    }
}

private final class ScreenLifecycleRunner: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.andreaslar.caffeinemodes.screen-lifecycle",
        qos: .userInitiated
    )
    private let controller: ModeControlling
    private let observer: LockedDisplayObserving

    init(controller: ModeControlling, observer: LockedDisplayObserving) {
        self.controller = controller
        self.observer = observer
    }

    func observeLockedDisplays(
        _ completion: @escaping @MainActor (LockedDisplayObservation) -> Void
    ) {
        queue.async {
            let observation = self.observer.observe()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(observation) }
            }
        }
    }

    func handleScreenUnlocked(
        expectedOwnershipID: UUID,
        _ completion: @escaping @MainActor (Result<ModeSnapshot, Error>) -> Void
    ) {
        queue.async {
            let result = Result { try self.controller.handleScreenUnlocked(expectedOwnershipID: expectedOwnershipID) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func sleepDisplaysIfLocked(
        expectedOwnershipID: UUID,
        _ completion: @escaping @MainActor (Result<ModeSnapshot, Error>, LockedDisplayObservation) -> Void
    ) {
        queue.async {
            let result = Result { try self.controller.sleepDisplaysIfLocked(expectedOwnershipID: expectedOwnershipID) }
            let observation = self.observer.observe()
            DispatchQueue.main.async { completion(result, observation) }
        }
    }
}
