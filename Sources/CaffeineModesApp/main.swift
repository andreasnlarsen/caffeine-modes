import AppKit
import CaffeineModesAppSupport
import CaffeineModesCore
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var screenLifecycleController: ScreenLifecycleController?
    private var workMonitor: WorkEventMonitor?
    private var terminationRouter: ApplicationTerminationRouter?
    private var systemPowerOffAnnouncedAt: TimeInterval?
    private var quitDecisionIsInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let store = UserDefaultsModeStore()
        let assertions = IOKitPowerAssertionInspector()
        let controller = ModeController(
            nativeWork: SystemNativeWork(),
            amphetamine: AmphetamineClient(),
            screenLock: SystemScreenLockPolicyChecker(),
            screenLockState: CGSessionScreenLockStateInspector(),
            powerProtect: AmphetaminePowerProtectInspector(),
            clamshellContext: SystemClamshellContextInspector(),
            display: PMSetDisplaySleeper(),
            displayState: SystemDisplayStateInspector(),
            store: store,
            batteryProtection: AmphetamineBatteryProtectionInspector(),
            batteryProtectionRequirement: store,
            batteryLevel: SystemBatteryLevelInspector()
        )
        // Quit must leave the main thread free for Amphetamine calls by workers holding the controller lock.
        let eventRunner = SystemEventRunner(controller: controller)
        let terminationRouter = ApplicationTerminationRouter(
            coordinator: ApplicationTerminationCoordinator(
                hasActiveSession: { try await eventRunner.hasActiveSession() },
                endActiveSession: { try await eventRunner.endActiveSession() },
                choose: { [weak self] in
                    await RunLoopModal.run {
                        self?.menuBarController?.confirmQuitWithActiveSession() ?? .cancel
                    }
                },
                chooseWhenInspectionFails: { [weak self] in
                    await RunLoopModal.run {
                        self?.menuBarController?.confirmQuitWithoutInspection() ?? .cancel
                    }
                }
            )
        )
        let menuBarController = MenuBarController(
            controller: controller,
            assertions: assertions,
            store: store,
            batteryProtectionRequirement: store,
            launchManager: LaunchAtLoginManager(),
            requestQuit: { NSApplication.shared.terminate(nil) }
        )
        let screenLifecycleController = ScreenLifecycleController(
            controller: controller,
            observer: SystemLockedDisplayObserver(
                lockState: CGSessionScreenLockStateInspector(),
                displayState: SystemDisplayStateInspector(),
                assertions: assertions
            ),
            didFinish: { [weak menuBarController] snapshot, error, operation in
                menuBarController?.lifecycleDidFinish(
                    snapshot: snapshot,
                    error: error,
                    operation: operation
                )
            }
        )
        screenLifecycleController.onUnlockEvent = { [weak menuBarController] in
            menuBarController?.noteUnlockEvent()
        }
        let monitor = WorkEventMonitor { [weak menuBarController] in
            eventRunner.updateWork { [weak menuBarController] in
                menuBarController?.workStateDidChange()
            }
        }
        self.workMonitor = monitor
        menuBarController.onModeObserved = { [weak screenLifecycleController] snapshot, restoredSession in
            monitor.setActive(snapshot.requestedMode == .work)
            screenLifecycleController?.modeDidChange(
                snapshot: snapshot,
                restoredSession: restoredSession
            )
        }
        self.terminationRouter = terminationRouter
        self.menuBarController = menuBarController
        self.screenLifecycleController = screenLifecycleController
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )
        menuBarController.showSetupIfNeeded()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let terminationRouter else { return .terminateNow }

        let request = currentTerminationRequest()
        guard request == .user else { return .terminateNow }
        guard !quitDecisionIsInProgress else { return .terminateCancel }
        let userTaskIsRunning = menuBarController?.hasControllerWorkInProgress == true
            || screenLifecycleController?.isBusy == true
        if userTaskIsRunning {
            menuBarController?.presentBusyQuitMessage()
            return .terminateCancel
        }

        quitDecisionIsInProgress = true
        Task { @MainActor [weak self] in
            var shouldTerminate = false
            do {
                shouldTerminate = try await terminationRouter.decision(for: .user) == .terminateNow
            } catch {
                await RunLoopModal.run { [weak self] in
                    self?.menuBarController?.presentTerminationError(error)
                }
            }
            self?.quitDecisionIsInProgress = false
            NSApplication.shared.reply(toApplicationShouldTerminate: shouldTerminate)
        }
        return .terminateLater
    }

    @objc private func handleSystemWillPowerOff(_ notification: Notification) {
        systemPowerOffAnnouncedAt = ProcessInfo.processInfo.systemUptime
    }

    private func currentTerminationRequest() -> ApplicationTerminationRequest {
        let quitReason = NSAppleEventManager.shared()
            .currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?
            .typeCodeValue
        let secondsSinceAnnouncement = systemPowerOffAnnouncedAt.map {
            ProcessInfo.processInfo.systemUptime - $0
        }
        return ApplicationTerminationClassifier.request(
            systemWillPowerOff: ApplicationTerminationClassifier.powerOffAnnouncementIsCurrent(
                secondsSinceAnnouncement: secondsSinceAnnouncement
            ),
            appleEventQuitReason: quitReason
        )
    }
}

private final class SystemEventRunner: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.andreaslar.caffeinemodes.system",
        qos: .userInitiated
    )
    private let controller: ModeController

    init(controller: ModeController) {
        self.controller = controller
    }

    func updateWork(onStop: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            if self.controller.updateWorkForSystemEvent() {
                DispatchQueue.main.async { onStop() }
            }
        }
    }

    func hasActiveSession() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.controller.hasActiveSessionForQuit() })
            }
        }
    }

    func endActiveSession() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { try self.controller.endActiveSessionForQuit() })
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
