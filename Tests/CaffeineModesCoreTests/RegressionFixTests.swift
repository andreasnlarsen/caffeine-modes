import CaffeineModesAppSupport
import CaffeineModesCore
import XCTest

final class RegressionFixTests: XCTestCase {
    func testFailedManualRelockRestoresWarningWithoutRepeatingThePrompt() throws {
        for mode in [OperatingMode.night, .travel(durationMinutes: 30, expiresAt: .distantFuture)] {
            let f = Fixture()
            let controller = f.controller
            let session = try controller.transition(to: mode, replacingActiveSession: true)
            let id = try XCTUnwrap(session.ownershipMarker?.id)
            f.screenLockState.isLocked = false
            var choice = PostUnlockChoiceState()
            choice.request(for: id)
            XCTAssertEqual(choice.presentationIfReady(isBusy: false), id)
            choice.cancelPresentation(for: id)
            XCTAssertTrue(choice.userKeptModeRunning(for: id))
            choice.relockRequested(for: id)
            f.display.error = ModeControlError.backend("Failed to lock")
            let retried = try mode == .night
                ? controller.retryNightDisplaySleep(expectedOwnershipID: id)
                : controller.retryTravelLock(expectedOwnershipID: id)
            for snapshot in [retried, controller.reconcile()] {
                XCTAssertEqual(snapshot.ownershipMarker?.id, id)
                choice.modeDidChange(awayOwnershipID: id)
                choice.request(for: id)
                XCTAssertNil(choice.presentationIfReady(isBusy: false))
                let status = PowerStatusPresentation.make(
                    mode: mode, safety: snapshot.safety, report: .empty,
                    userKeptModeAfterUnlock: choice.userKeptModeRunning(for: id)
                )
                XCTAssertTrue(status.hasModeSafetyWarning, status.statusLine)
                XCTAssertTrue(status.statusLine.contains("Mac did not lock"), status.statusLine)
            }
            choice.unlockEventObserved()
            choice.request(for: id)
            XCTAssertEqual(choice.presentationIfReady(isBusy: false), id)
        }
    }

    func testCancelledUnlockPromptIsNotShownAgainOnDisplayChanges() {
        let id = UUID()
        var state = PostUnlockChoiceState()
        state.modeDidChange(awayOwnershipID: id)
        state.request(for: id)
        XCTAssertEqual(state.presentationIfReady(isBusy: false), id)
        state.cancelPresentation(for: id)
        var prompts = 1
        for _ in 0..<5 {
            state.modeDidChange(awayOwnershipID: id)
            state.request(for: id)
            if let presented = state.presentationIfReady(isBusy: false) {
                XCTAssertEqual(presented, id)
                prompts += 1
                state.cancelPresentation(for: id)
            }
        }
        XCTAssertEqual(prompts, 1)
    }

    func testNoSleepCommandWhenEveryDisplayIsAlreadyOff() throws {
        let f = Fixture()
        let c = f.controller
        let night = try c.transition(to: .night, replacingActiveSession: true)
        let before = f.display.sleepCount
        f.displayState.observation = .allAsleep
        f.screenLockState.isLocked = true
        _ = try c.sleepDisplaysIfLocked(expectedOwnershipID: night.ownershipMarker?.id)
        XCTAssertEqual(f.display.sleepCount - before, 0)
    }

    func testRejectedSwitchDoesNotLeaveAnIntactNightShownAsCustom() throws {
        let f = Fixture()
        let c = f.controller
        let night = try c.transition(to: .night, replacingActiveSession: true)
        XCTAssertEqual(night.requestedMode, .night)

        f.amphetamine.failureCommand = "end"
        let travel = OperatingMode.travel(durationMinutes: 60, expiresAt: f.clock.now)
        XCTAssertThrowsError(try c.transition(to: travel, replacingActiveSession: true))
        f.amphetamine.failureCommand = nil

        XCTAssertTrue(f.amphetamine.state.sessionIsActive)
        XCTAssertEqual(f.store.ownedSessionSignature?.mode, .night)
        var customCount = 0
        var last = c.reconcile()
        for _ in 0..<120 {
            last = c.reconcile()
            if last.requestedMode == .custom { customCount += 1 }
        }
        XCTAssertEqual(customCount, 0)
        XCTAssertTrue(last.requestedMode.isAwayMode)

        let relaunched = f.controller.reconcile()
        XCTAssertEqual(relaunched.requestedMode, .night)
    }

    func testCancelledPromptStaysAwayUntilNextRealUnlock() {
        let id = UUID()
        var state = PostUnlockChoiceState()
        state.modeDidChange(awayOwnershipID: id)
        state.request(for: id)
        XCTAssertEqual(state.presentationIfReady(isBusy: false), id)
        state.cancelPresentation(for: id)
        var prompts = 1
        for _ in 0..<5 {
            state.modeDidChange(awayOwnershipID: id)
            state.request(for: id)
            if state.presentationIfReady(isBusy: false) != nil { prompts += 1 }
        }
        XCTAssertEqual(prompts, 1)
        state.unlockEventObserved()
        state.modeDidChange(awayOwnershipID: id)
        state.request(for: id)
        XCTAssertEqual(state.presentationIfReady(isBusy: false), id)
    }

    func testCancelledRestartDoesNotSilenceQuitPromptForever() {
        XCTAssertTrue(ApplicationTerminationClassifier.powerOffAnnouncementIsCurrent(secondsSinceAnnouncement: 5))
        XCTAssertTrue(ApplicationTerminationClassifier.powerOffAnnouncementIsCurrent(secondsSinceAnnouncement: 300))
        XCTAssertFalse(ApplicationTerminationClassifier.powerOffAnnouncementIsCurrent(secondsSinceAnnouncement: 3 * 24 * 3600))
        XCTAssertFalse(ApplicationTerminationClassifier.powerOffAnnouncementIsCurrent(secondsSinceAnnouncement: nil))
    }

    func testStatusChecksDoNotReopenAmphetamine() throws {
        let f = Fixture()
        let c = f.controller
        _ = try c.transition(to: .night, replacingActiveSession: true)
        f.amphetamine.isRunning = false
        f.amphetamine.commands = []
        for _ in 0..<120 { _ = c.reconcile() }
        XCTAssertEqual(f.amphetamine.commands, [])
        XCTAssertEqual(c.reconcile().requestedMode, .off)
        XCTAssertEqual(try c.hasActiveSessionForQuit(), false)
        XCTAssertEqual(f.amphetamine.commands, [])
    }

    func testNightRefusesToStartBelowTheBatteryLimit() throws {
        let f = Fixture()
        let c = f.controller
        f.batteryLevel.chargePercent = 12
        XCTAssertThrowsError(try c.transition(to: .night, replacingActiveSession: true)) { error in
            XCTAssertEqual(error as? ModeControlError, .batteryBelowProtectionLimit(mode: .night, chargePercent: 12, limitPercent: 15))
        }
        XCTAssertFalse(f.amphetamine.commands.contains { $0.hasPrefix("start") })
        XCTAssertFalse(f.amphetamine.state.sessionIsActive)
        f.nativeWork.source = .external
        XCTAssertEqual(try c.transition(to: .work, replacingActiveSession: true).requestedMode, .work)
        XCTAssertTrue(f.nativeWork.active)
        XCTAssertFalse(f.amphetamine.state.sessionIsActive)
        f.batteryLevel.chargePercent = 15
        XCTAssertEqual(try c.transition(to: .night, replacingActiveSession: true).requestedMode, .night)
        XCTAssertFalse(f.nativeWork.active)
    }

    func testWakeSourceIsNamedFromRealLogStrings() {
        XCTAssertEqual(
            UserActivitySource.parse(processName: "WindowServer", assertionName: "com.apple.iohideventsystem.queue.tickle serviceID:10007e037 service:AppleUserHIDEventService product:MX Anywhere 3S eventType:17"),
            .hardware(device: "MX Anywhere 3S"))
        XCTAssertEqual(
            UserActivitySource.parse(processName: "WindowServer", assertionName: "com.apple.iohideventsystem.queue.tickle serviceID:1000 service:AppleM68Buttons product:(null) eventType:3"),
            .hardware(device: nil))
        XCTAssertEqual(
            UserActivitySource.parse(processName: "WindowServer", assertionName: "com.apple.iohideventsystem.queue.tickle.nxevent service:IOHIDSystem pid:75511 process:SkyComputerUseService"),
            .application(name: "SkyComputerUseService"))
        XCTAssertEqual(
            UserActivitySource.parse(processName: "SkyComputerUseService", assertionName: "Codex Computer Use interaction"),
            .application(name: "SkyComputerUseService"))
        XCTAssertEqual(
            UserActivitySource.parse(processName: "bluetoothd", assertionName: "Bluetooth Incoming Connection Request"),
            .application(name: "bluetoothd"))
        XCTAssertEqual(
            UserActivitySource.parse(processName: "com.teamviewer.Desktop", assertionName: "TeamViewer user activity"),
            .application(name: "com.teamviewer.Desktop"))
    }

    func testLockedWorkTurnsDisplaysOffButUnlockedWorkNeverDoes() throws {
        let f = Fixture()
        let c = f.controller
        let work = try c.transition(to: .work, replacingActiveSession: true)
        XCTAssertEqual(f.display.sleepCount, 0)
        f.displayState.observation = .visible
        f.display.onSleep = { f.displayState.observation = .allAsleep }

        f.screenLockState.isLocked = false
        _ = try c.sleepDisplaysIfLocked(expectedOwnershipID: work.ownershipMarker?.id)
        XCTAssertEqual(f.display.sleepCount, 0)
        XCTAssertTrue(f.nativeWork.keepingDisplayAwake)

        f.screenLockState.isLocked = true
        let after = try c.sleepDisplaysIfLocked(expectedOwnershipID: work.ownershipMarker?.id)
        XCTAssertEqual(f.display.sleepCount, 1)
        XCTAssertTrue(f.nativeWork.active)
        XCTAssertFalse(f.nativeWork.keepingDisplayAwake)
        XCTAssertEqual(after.requestedMode, .work)
        XCTAssertFalse(after.requiresPostUnlockChoice)
        XCTAssertFalse(f.amphetamine.commands.contains("end"))

        f.displayState.observation = .visible
        let travel = try c.transition(to: .travel(durationMinutes: 30, expiresAt: f.clock.now), replacingActiveSession: true)
        let countAfterTravelStart = f.display.sleepCount
        f.displayState.observation = .visible
        _ = try c.sleepDisplaysIfLocked(expectedOwnershipID: travel.ownershipMarker?.id)
        XCTAssertEqual(f.display.sleepCount, countAfterTravelStart)
    }

    func testStatusIsTruthfulAfterYouUnlockAndKeepTheMode() {
        let truthful = PowerStatusPresentation.make(mode: .night, safety: .nightUnlocked, report: .empty, userKeptModeAfterUnlock: true)
        XCTAssertEqual(truthful.statusLine, "Night · Still on · Mac unlocked")
        XCTAssertFalse(truthful.hasModeSafetyWarning)
        let recovery = ModeSafetyRecoveryPresentation.make(mode: .night, safety: .nightUnlocked, report: .empty, userKeptModeAfterUnlock: true)
        XCTAssertEqual(recovery?.detail, "You unlocked your Mac and kept Night on.")
        let failed = PowerStatusPresentation.make(mode: .night, safety: .nightUnlocked, report: .empty)
        XCTAssertEqual(failed.statusLine, "Night · Mac did not lock")
        XCTAssertTrue(failed.hasModeSafetyWarning)

        var state = PostUnlockChoiceState()
        let id = UUID()
        state.request(for: id)
        _ = state.presentationIfReady(isBusy: false)
        XCTAssertFalse(state.userKeptModeRunning(for: id))
        state.cancelPresentation(for: id)
        XCTAssertTrue(state.userKeptModeRunning(for: id))
    }
}
