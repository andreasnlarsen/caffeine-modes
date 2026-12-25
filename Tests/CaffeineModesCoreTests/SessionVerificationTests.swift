import XCTest
import CaffeineModesCore
@testable import CaffeineModesApp

final class SessionVerificationTests: XCTestCase {
    func testChargeDropsDuringStartAndAmphetamineReportsNoSession() {
        for mode in [OperatingMode.night, .travel(durationMinutes: 30, expiresAt: .distantFuture)] {
            let f = Fixture()
            f.batteryLevel.chargePercent = 15
            f.amphetamine.onRead = { [weak amp = f.amphetamine, level = f.batteryLevel] _ in
                guard amp?.state.sessionIsActive == true else { return }
                level.chargePercent = 14
                amp?.state = .inactive
            }
            XCTAssertThrowsError(try f.controller.transition(to: mode, replacingActiveSession: true)) { error in
                for fact in ["no active session", "14%", "15%", "plugged in"] {
                    XCTAssertTrue(error.localizedDescription.contains(fact), error.localizedDescription)
                }
            }
            XCTAssertEqual(f.display.sleepCount, 0)
            XCTAssertNil(f.store.ownedSessionSignature)
        }
    }

    func testTimerDiagnostic() {
        let f = Fixture()
        f.amphetamine.forcedTimedSessionRemainingSeconds = 10
        XCTAssertThrowsError(try f.controller.transition(
            to: .travel(durationMinutes: 30, expiresAt: f.clock.now), replacingActiveSession: true
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("10 seconds"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("1770–1800"))
            XCTAssertFalse(error.localizedDescription.contains("Closed-Display"))
        }
        XCTAssertEqual(f.display.sleepCount, 0)
    }

    func testEveryIncorrectSettingIsNamedBeforeAnyLock() {
        let f = Fixture()
        f.amphetamine.onRead = { [weak amp = f.amphetamine] _ in
            guard amp?.state.sessionIsActive == true else { return }
            amp?.state.displaySleepAllowed = false
            amp?.state.closedDisplayModeEnabled = false
            amp?.state.triggersEnabled = true
            amp?.state.sessionTimeRemainingSeconds = -1
        }
        XCTAssertThrowsError(try f.controller.transition(to: .night, replacingActiveSession: true)) { error in
            for text in ["Night", "Display sleep is blocked", "Closed-Display Mode is off", "Triggers are on", "Trigger session"] {
                XCTAssertTrue(error.localizedDescription.contains(text), error.localizedDescription)
            }
        }
        XCTAssertEqual(f.display.sleepCount, 0)
        XCTAssertFalse(f.amphetamine.commands.contains("end"))
    }

    func testAnInactiveReplyDoesNotMisreportSessionDefaultsAsErrors() {
        let f = Fixture()
        f.amphetamine.onRead = { [weak amp = f.amphetamine] _ in
            if amp?.state.sessionIsActive == true { amp?.state = .inactive }
        }
        XCTAssertThrowsError(try f.controller.transition(to: .night, replacingActiveSession: true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("no active session"))
            XCTAssertFalse(error.localizedDescription.contains("Closed-Display"))
        }
        XCTAssertEqual(f.display.sleepCount, 0)
        XCTAssertNil(f.store.ownedSessionSignature)
    }

    @MainActor
    func testActualAppleScriptResultTypesAndMissingTimer() throws {
        let script = try XCTUnwrap(NSAppleScript(source: "return {true, true, false, false, -1}"))
        var error: NSDictionary?
        let reply = script.executeAndReturnError(&error)
        XCTAssertNil(error)
        let state = try AmphetamineClient.decodeState(reply)
        XCTAssertTrue(state.sessionIsActive)
        XCTAssertTrue(state.displaySleepAllowed)
        XCTAssertFalse(state.closedDisplayModeEnabled)
        XCTAssertFalse(state.triggersEnabled)
        XCTAssertEqual(state.sessionTimeRemainingSeconds, -1)
        reply.remove(at: 5)
        XCTAssertThrowsError(try AmphetamineClient.decodeState(reply)) { error in
            XCTAssertTrue(error.localizedDescription.contains("timer"))
        }
    }
}
