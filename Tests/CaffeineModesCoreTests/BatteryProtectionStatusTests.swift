import CaffeineModesCore
import XCTest

final class BatteryProtectionStatusTests: XCTestCase {
    func testExplainCharger() {
        for mode in [OperatingMode.night, .travel(durationMinutes: 60, expiresAt: .distantFuture)] {
            let f = Fixture()
            f.batteryLevel.chargePercent = 12
            f.nativeWork.source = .external
            XCTAssertThrowsError(try f.controller.transition(to: mode, replacingActiveSession: true)) { error in
                for word in ["12%", "15%", "plugged in", mode.displayName, "Charge to 15%"] {
                    XCTAssertTrue(error.localizedDescription.contains(word), error.localizedDescription)
                }
            }
        }
        let f = Fixture()
        f.nativeWork.source = .battery(percent: 8)
        XCTAssertThrowsError(try f.controller.transition(to: .work, replacingActiveSession: true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("8%"))
            XCTAssertTrue(error.localizedDescription.contains("Plug in"))
            XCTAssertFalse(error.localizedDescription.contains("Amphetamine"))
        }
    }

    func testOnlyFailedSettingsAreNamed() {
        var config = matchingConfiguration
        config.promptsBeforeEnding = true
        let f = Fixture()
        f.batteryProtection.configuration = config
        XCTAssertThrowsError(try f.controller.transition(to: .night, replacingActiveSession: true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Prompt before ending"))
            XCTAssertFalse(error.localizedDescription.contains("Ignore charge"))
        }
        f.batteryProtection.error = AmphetaminePreferencesError.accessDenied
        XCTAssertThrowsError(try f.controller.transition(to: .night, replacingActiveSession: true)) { error in
            XCTAssertTrue(error.localizedDescription.contains("blocked access"))
            XCTAssertFalse(error.localizedDescription.contains("Prompt before ending"))
        }
    }

    private let matchingConfiguration = AmphetamineBatteryProtectionConfiguration(
        endsSessionOnLowBattery: true,
        thresholdPercent: 15,
        promptsBeforeEnding: false,
        ignoresLimitOnExternalPower: false
    )

    func testRequiredProtectionMatchesOnlyTheCompleteSafeConfiguration() {
        let requirement = BatteryProtectionRequirement(isRequired: true, thresholdPercent: 15)

        XCTAssertEqual(
            BatteryProtectionStatus(
                requirement: requirement,
                configuration: matchingConfiguration
            ).observation,
            .matches
        )

        let mismatches = [
            AmphetamineBatteryProtectionConfiguration(
                endsSessionOnLowBattery: false,
                thresholdPercent: 15,
                promptsBeforeEnding: false,
                ignoresLimitOnExternalPower: false
            ),
            AmphetamineBatteryProtectionConfiguration(
                endsSessionOnLowBattery: true,
                thresholdPercent: 10,
                promptsBeforeEnding: false,
                ignoresLimitOnExternalPower: false
            ),
            AmphetamineBatteryProtectionConfiguration(
                endsSessionOnLowBattery: true,
                thresholdPercent: 15,
                promptsBeforeEnding: true,
                ignoresLimitOnExternalPower: false
            )
        ]
        for configuration in mismatches {
            let status = BatteryProtectionStatus(
                requirement: requirement,
                configuration: configuration
            )
            XCTAssertEqual(status.observation, .mismatch)
            XCTAssertFalse(status.isReady)
        }
    }

    func testExternalPowerBypassIsRejectedWhenOtherSettingsMatch() {
        let configuration = AmphetamineBatteryProtectionConfiguration(
            endsSessionOnLowBattery: true,
            thresholdPercent: 15,
            promptsBeforeEnding: false,
            ignoresLimitOnExternalPower: true
        )

        let status = BatteryProtectionStatus(
            requirement: .defaultValue,
            configuration: configuration
        )

        XCTAssertEqual(status.observation, .mismatch)
        XCTAssertFalse(status.isReady)
    }

    func testRequiredProtectionFailsClosedWhenConfigurationIsUnavailable() {
        let status = BatteryProtectionStatus(
            requirement: .defaultValue,
            configuration: nil
        )

        XCTAssertEqual(status.observation, .unavailable)
        XCTAssertFalse(status.isReady)
    }

    func testDisabledRequirementIsReadyWithoutInspectingAConfiguration() {
        let status = BatteryProtectionStatus(
            requirement: .init(isRequired: false, thresholdPercent: 25),
            configuration: nil
        )

        XCTAssertEqual(status.observation, .notRequired)
        XCTAssertTrue(status.isReady)
    }

    func testInvalidRequirementThresholdFallsBackToFifteenPercent() {
        XCTAssertEqual(
            BatteryProtectionRequirement(isRequired: true, thresholdPercent: 99)
                .thresholdPercent,
            15
        )
    }
}
