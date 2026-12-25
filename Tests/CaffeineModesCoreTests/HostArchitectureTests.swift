import CaffeineModesAppSupport
import XCTest
@testable import CaffeineModesApp

final class HostArchitectureTests: XCTestCase {
    func testPowerProtectVersionsDoNotShareInstallationEvidence() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let legacy = AmphetaminePowerProtectInspector.requiredPaths(for: .five, home: home)
        let modern = AmphetaminePowerProtectInspector.requiredPaths(for: .six, home: home)
        XCTAssertTrue(Set(legacy).isDisjoint(with: modern))
        XCTAssertTrue(legacy.contains("/Users/fixture/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt"))
        XCTAssertTrue(modern.contains("/Library/LaunchDaemons/com.if.Amphetamine.PowerProtect.plist"))
        XCTAssertTrue(modern.contains("/Library/Application Support/Amphetamine/PowerProtect.noindex/Amphetamine PowerProtect.app"))
    }

    func testAppleSiliconHostRequiresPowerProtect() {
        XCTAssertTrue(HostArchitecture.requiresPowerProtect(arm64Capability: 1))
    }

    func testIntelHostDoesNotRequirePowerProtect() {
        XCTAssertFalse(HostArchitecture.requiresPowerProtect(arm64Capability: 0))
    }

    func testUnknownHostArchitectureRequiresPowerProtect() {
        XCTAssertTrue(HostArchitecture.requiresPowerProtect(arm64Capability: nil))
    }

    func testPowerProtectConfigurationUsesInstalledFilenameCase() {
        XCTAssertEqual(
            AmphetaminePowerProtectInspector.configurationPath,
            "/private/etc/sudoers.d/amphetamine_PowerProtect"
        )
    }
}
