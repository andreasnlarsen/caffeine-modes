import AppKit
import CaffeineModesAppSupport
import CaffeineModesCore
import XCTest
@testable import CaffeineModesApp

private final class FakeLockedDisplays: LockedDisplayObserving, @unchecked Sendable {
    private let lock = NSLock()
    private let delay: TimeInterval

    init(delay: TimeInterval = 0) { self.delay = delay }
    private var stored = LockedDisplayObservation(locked: true, anyDisplayLit: false, secondsSinceRealInput: .infinity)
    var value: LockedDisplayObservation {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
    func observe() -> LockedDisplayObservation {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return value
    }
    func light() { var v = value; v.anyDisplayLit = true; value = v }
}

private final class FakeModeControl: ModeControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [TimeInterval] = []
    private var works = true
    let displays: FakeLockedDisplays
    let mode: OperatingMode
    let marker: OwnedSessionSignature
    var inputDuringUnlockCheck = false

    init(mode: OperatingMode, displays: FakeLockedDisplays) {
        self.mode = mode
        self.displays = displays
        self.marker = OwnedSessionSignature(mode: mode, startedAt: Date())
    }

    var sleepTimes: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return attempts }
    var sleepCount: Int { sleepTimes.count }
    var sleepWorks: Bool {
        get { lock.lock(); defer { lock.unlock() }; return works }
        set { lock.lock(); works = newValue; lock.unlock() }
    }

    func snapshot(requiresPostUnlockChoice: Bool = false) -> ModeSnapshot {
        let lit = displays.value.anyDisplayLit
        return ModeSnapshot(
            requestedMode: mode,
            observedState: AmphetamineState(
                sessionIsActive: true,
                displaySleepAllowed: mode != .work,
                closedDisplayModeEnabled: mode != .work,
                triggersEnabled: false
            ),
            ownershipMarker: marker,
            health: .ready,
            safety: mode == .night && lit ? .nightDisplaysVisible : .ready,
            requiresPostUnlockChoice: requiresPostUnlockChoice
        )
    }

    func sleepDisplaysIfLocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        lock.lock()
        attempts.append(ProcessInfo.processInfo.systemUptime)
        let ok = works
        lock.unlock()
        if ok { var v = displays.value; v.anyDisplayLit = false; displays.value = v }
        return snapshot()
    }

    func handleScreenUnlocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        if inputDuringUnlockCheck { displays.value.secondsSinceRealInput = 0 }
        return snapshot(requiresPostUnlockChoice: !displays.value.locked)
    }

    func reconcile() -> ModeSnapshot { snapshot() }
    func transition(to mode: OperatingMode, replacingActiveSession: Bool) throws -> ModeSnapshot { snapshot() }
    func setupReport() -> SetupReport {
        SetupReport(amphetamineInstalled: true, supportedVersion: true, automation: .passed, triggers: .passed,
                    screenLock: .passed, powerProtect: PowerProtectStatus(isRequired: false, isInstalled: false),
                    developerDiagnosticPassed: false)
    }
    func disableTriggers() throws {}
    func runClosedDisplayReadinessTest(authorizingSessionReplacement: Bool) throws {}
    func retryNightDisplaySleep(expectedOwnershipID: UUID?) throws -> ModeSnapshot { snapshot() }
    func retryTravelLock(expectedOwnershipID: UUID?) throws -> ModeSnapshot { snapshot() }
    func hasActiveSessionForQuit() throws -> Bool { true }
    func endActiveSessionForQuit() throws {}
}

@MainActor
final class ScreenLifecycleControllerTests: XCTestCase {
    private var finished: [(ModeSnapshot?, ScreenLifecycleController.Operation.Kind)] = []

    private func make(_ mode: OperatingMode, delay: TimeInterval = 0, settle: TimeInterval = 0.2) -> (ScreenLifecycleController, FakeModeControl, FakeLockedDisplays) {
        let displays = FakeLockedDisplays(delay: delay)
        let control = FakeModeControl(mode: mode, displays: displays)
        let lifecycle = ScreenLifecycleController(
            controller: control,
            observer: displays,
            makeEnforcer: { DisplayOffEnforcer(humanGrace: 1.0, settleDelay: settle, backoff: [0.3, 0.6]) },
            didFinish: { [weak self] snapshot, _, kind in self?.finished.append((snapshot, kind)) }
        )
        return (lifecycle, control, displays)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func postWake() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    func testLitDisplayIsTurnedOffEvenWithNoWakeNotification() async {
        let (lifecycle, control, displays) = make(.night)
        displays.light()
        lifecycle.modeDidChange(snapshot: control.snapshot())
        await pause(0.9)
        XCTAssertEqual(control.sleepCount, 1)
        XCTAssertFalse(displays.value.anyDisplayLit)
        await pause(0.6)
        XCTAssertEqual(control.sleepCount, 1)
    }

    func testWakesEveryTenthOfASecondCannotPostponeDisplayOff() async {
        let (lifecycle, control, displays) = make(.night)
        lifecycle.modeDidChange(snapshot: control.snapshot())
        for _ in 0..<20 {
            displays.light()
            postWake()
            await pause(0.1)
        }
        await pause(0.6)
        XCTAssertGreaterThanOrEqual(control.sleepCount, 3)
        XCTAssertFalse(displays.value.anyDisplayLit)
    }

    func testWakeStreamCannotStarveSlowDisplayReads() async {
        for mode in [OperatingMode.night, .work] {
            let (lifecycle, control, displays) = make(mode, delay: 0.15)
            displays.light()
            lifecycle.modeDidChange(snapshot: control.snapshot())
            for _ in 0..<14 {
                postWake()
                await pause(0.1)
            }
            XCTAssertEqual(control.sleepCount, 1, mode.displayName)
            XCTAssertFalse(displays.value.anyDisplayLit, mode.displayName)
            withExtendedLifetime(lifecycle) {}
        }
    }

    func testPersonUsingTheKeyboardIsNotCutOff() async {
        let (lifecycle, control, displays) = make(.night)
        displays.value = LockedDisplayObservation(locked: true, anyDisplayLit: true, secondsSinceRealInput: 0)
        lifecycle.modeDidChange(snapshot: control.snapshot())
        postWake()
        await pause(0.8)
        XCTAssertEqual(control.sleepCount, 0)
        displays.value = LockedDisplayObservation(locked: true, anyDisplayLit: true, secondsSinceRealInput: .infinity)
        await pause(1.6)
        XCTAssertEqual(control.sleepCount, 1)
    }

    func testLockedWorkGoesDarkAndTravelNeverDoes() async {
        let (work, workControl, workDisplays) = make(.work)
        workDisplays.light()
        work.modeDidChange(snapshot: workControl.snapshot())
        let travelMode = OperatingMode.travel(durationMinutes: 30, expiresAt: Date().addingTimeInterval(1800))
        let (travel, travelControl, travelDisplays) = make(travelMode)
        travelDisplays.light()
        travel.modeDidChange(snapshot: travelControl.snapshot())
        postWake()
        await pause(0.9)
        XCTAssertEqual(workControl.sleepCount, 1)
        XCTAssertEqual(travelControl.sleepCount, 0)
    }

    func testUnlockedMacIsLeftAlone() async {
        let (lifecycle, control, displays) = make(.work)
        displays.value = LockedDisplayObservation(locked: false, anyDisplayLit: true, secondsSinceRealInput: .infinity)
        lifecycle.modeDidChange(snapshot: control.snapshot())
        postWake()
        await pause(0.9)
        XCTAssertEqual(control.sleepCount, 0)
    }

    func testFailingDisplaySleepKeepsBeingRetried() async {
        let (lifecycle, control, displays) = make(.night)
        control.sleepWorks = false
        displays.light()
        lifecycle.modeDidChange(snapshot: control.snapshot())
        await pause(2.2)
        let attemptsWhileFailing = control.sleepCount
        XCTAssertGreaterThanOrEqual(attemptsWhileFailing, 3)
        XCTAssertLessThanOrEqual(attemptsWhileFailing, 8)
        control.sleepWorks = true
        await pause(1.2)
        XCTAssertFalse(displays.value.anyDisplayLit)
    }

    func testDeferredSleepRespectsInputDuringUnlockCheck() async {
        let (lifecycle, control, displays) = make(.night, settle: 0)
        control.inputDuringUnlockCheck = true
        displays.light()
        lifecycle.modeDidChange(snapshot: control.snapshot())
        postWake()
        await pause(0.4)
        XCTAssertEqual(control.sleepCount, 0)
        XCTAssertFalse(lifecycle.isBusy)
    }

    func testRepeatedWakesRespectBackoffAfterFailedSleep() async {
        for mode in [OperatingMode.work, .night] {
            let (lifecycle, control, displays) = make(mode)
            control.sleepWorks = false
            displays.light()
            lifecycle.modeDidChange(snapshot: control.snapshot())
            for _ in 0..<12 {
                postWake()
                await pause(0.08)
            }
            let attempts = control.sleepTimes
            XCTAssertGreaterThanOrEqual(attempts.count, 2, mode.displayName)
            for (start, next) in zip(attempts, attempts.dropFirst()) {
                XCTAssertGreaterThanOrEqual(next - start, 0.3, mode.displayName)
            }
            withExtendedLifetime(lifecycle) {}
        }
    }

    func testUnlockDuringNightIsReportedForThePrompt() async {
        let (lifecycle, control, displays) = make(.night)
        lifecycle.modeDidChange(snapshot: control.snapshot())
        displays.value = LockedDisplayObservation(locked: false, anyDisplayLit: true, secondsSinceRealInput: 0)
        postWake()
        await pause(0.5)
        XCTAssertTrue(finished.contains { $0.1 == .unlockCheck && $0.0?.requiresPostUnlockChoice == true })
        XCTAssertEqual(control.sleepCount, 0)
    }
}
