import CaffeineModesCore
import XCTest

final class WorkPowerTests: XCTestCase {
    func testWorkFloorIsIndependentOfTheProtectedModesLimit() throws {
        for mode in [OperatingMode.night, .travel(durationMinutes: 30, expiresAt: .distantFuture)] {
            let f = Fixture()
            let c = f.controller
            f.batteryProtectionRequirement.batteryProtectionRequirement.thresholdPercent = 25
            f.batteryProtection.configuration?.thresholdPercent = 25
            f.batteryLevel.chargePercent = 15
            f.nativeWork.source = .battery(percent: 15)
            _ = try c.transition(to: .work, replacingActiveSession: true)
            f.nativeWork.source = .external
            XCTAssertThrowsError(try c.transition(to: mode, replacingActiveSession: true)) { error in
                XCTAssertEqual(error as? ModeControlError, .batteryBelowProtectionLimit(
                    mode: mode, chargePercent: 15, limitPercent: 25
                ))
            }
            XCTAssertTrue(f.nativeWork.active)
            XCTAssertEqual(f.batteryProtection.configuration?.thresholdPercent, 25)
            XCTAssertTrue(f.amphetamine.commands.allSatisfy { $0 == "read" })
        }
    }

    func testNativeWorkNeverStartsAmphetamine() throws {
        let f = Fixture()
        f.amphetamine.isRunning = false
        f.batteryLevel.chargePercent = 5
        f.screenLockState.isLocked = false
        let c = f.controller
        let snapshot = try c.transition(to: .work, replacingActiveSession: true)
        XCTAssertEqual(snapshot.requestedMode, .work)
        XCTAssertTrue(f.nativeWork.active && f.nativeWork.keepingDisplayAwake)
        XCTAssertFalse(try c.hasActiveSessionForQuit())
        XCTAssertEqual(c.reconcile().ownershipMarker, snapshot.ownershipMarker)
        XCTAssertNil(f.store.ownedSessionSignature)
        XCTAssertEqual(try c.transition(to: .off).requestedMode, .off)
        XCTAssertFalse(f.nativeWork.active)
        XCTAssertTrue(f.amphetamine.commands.isEmpty)
    }

    func testLosingPowerStopsWorkBelowLimitAndDoesNotRestart() throws {
        let f = Fixture()
        let c = f.controller
        _ = try c.transition(to: .work, replacingActiveSession: true)
        f.amphetamine.commands = []
        f.nativeWork.source = .battery(percent: 15)
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertTrue(f.nativeWork.active)
        f.nativeWork.source = .battery(percent: 14)
        XCTAssertTrue(c.updateWorkForSystemEvent())
        XCTAssertFalse(f.nativeWork.active)
        f.nativeWork.source = .external
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertTrue(f.amphetamine.commands.isEmpty)
        XCTAssertEqual(c.reconcile().requestedMode, .off)
        XCTAssertTrue(c.reconcile().detail?.contains("14%") == true)
        XCTAssertFalse(f.nativeWork.active)
    }

    func testUnplugBelowLimitOrUnknownPowerCannotLeaveAssertions() throws {
        for source in [WorkPowerSource.battery(percent: 5), .unavailable] {
            let f = Fixture()
            let c = f.controller
            _ = try c.transition(to: .work, replacingActiveSession: true)
            f.nativeWork.source = source
            XCTAssertTrue(c.updateWorkForSystemEvent())
            XCTAssertFalse(f.nativeWork.active)
            XCTAssertThrowsError(try c.transition(to: .work, replacingActiveSession: true))
            XCTAssertFalse(f.nativeWork.active)
        }
    }

    func testLossOfPowerDuringAcquisitionRollsBackWithoutTakingOwnership() {
        let f = Fixture()
        let work = f.nativeWork
        work.onMaintain = { [weak work] in work?.source = .battery(percent: 5) }
        let c = f.controller
        XCTAssertThrowsError(try c.transition(to: .work, replacingActiveSession: true))
        XCTAssertFalse(work.active)
        XCTAssertEqual(c.reconcile().requestedMode, .off)
    }

    func testLockAndWakeAffectDisplayOnlyAndLateEventsCannotResurrectWork() throws {
        let f = Fixture()
        f.screenLockState.isLocked = false
        let c = f.controller
        let id = try c.transition(to: .work, replacingActiveSession: true).ownershipMarker?.id
        f.screenLockState.isLocked = true
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertTrue(f.nativeWork.active)
        XCTAssertFalse(f.nativeWork.keepingDisplayAwake)
        f.screenLockState.isLocked = false
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertTrue(f.nativeWork.keepingDisplayAwake)
        XCTAssertEqual(c.reconcile().ownershipMarker?.id, id)
        f.screenLockState.error = ModeControlError.screenLockStateUnavailable("unavailable")
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertFalse(f.nativeWork.keepingDisplayAwake)
        _ = try c.transition(to: .off)
        XCTAssertFalse(c.updateWorkForSystemEvent())
        XCTAssertFalse(f.nativeWork.active)
    }

    func testNativeWorkCannotBeReconstructedFromLegacySessions() {
        for purpose in [OwnedSessionPurpose.activeMode, .pendingCleanup] {
            let f = Fixture()
            f.amphetamine.state = .init(sessionIsActive: true, displaySleepAllowed: false,
                                         closedDisplayModeEnabled: false, triggersEnabled: false)
            f.store.ownedSessionSignature = .init(mode: .work, startedAt: f.clock.now, purpose: purpose,
                                                  expectedState: f.amphetamine.state)
            XCTAssertEqual(f.controller.reconcile().requestedMode, .custom)
            XCTAssertNil(f.store.ownedSessionSignature)
            XCTAssertFalse(f.nativeWork.active)
            XCTAssertTrue(f.amphetamine.commands.allSatisfy { $0 == "read" })
        }
    }

    func testExternalSessionWinsAndNativeOffCannotEndIt() throws {
        for explicitOff in [true, false] {
            let f = Fixture()
            let c = f.controller
            _ = try c.transition(to: .work, replacingActiveSession: true)
            f.amphetamine.state = .init(sessionIsActive: true, displaySleepAllowed: false,
                                         closedDisplayModeEnabled: false, triggersEnabled: false)
            let snapshot = explicitOff ? try c.transition(to: .off) : c.reconcile()
            XCTAssertEqual(snapshot.requestedMode, .custom)
            XCTAssertTrue(f.amphetamine.state.sessionIsActive)
            XCTAssertFalse(f.amphetamine.commands.contains("end"))
            XCTAssertFalse(f.nativeWork.active)
        }
    }

    func testProtectedModesAndDiagnosticRespectNativeWork() throws {
        for mode in [OperatingMode.night, .travel(durationMinutes: 30, expiresAt: .distantFuture)] {
            let f = Fixture()
            let c = f.controller
            f.batteryLevel.chargePercent = 5
            _ = try c.transition(to: .work, replacingActiveSession: true)
            XCTAssertTrue(c.setupReport().nativeWorkIsActive)
            XCTAssertThrowsError(try c.runClosedDisplayReadinessTest(authorizingSessionReplacement: true))
            XCTAssertThrowsError(try c.transition(to: mode, replacingActiveSession: true))
            XCTAssertTrue(f.nativeWork.active)
            XCTAssertFalse(f.amphetamine.state.sessionIsActive)
            f.batteryLevel.chargePercent = 15
            _ = try c.transition(to: mode, replacingActiveSession: true)
            XCTAssertFalse(f.nativeWork.active)
            XCTAssertTrue(f.amphetamine.state.sessionIsActive)
            XCTAssertFalse(c.updateWorkForSystemEvent())
        }
    }
}
