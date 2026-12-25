import Foundation

public enum OperatingMode: Equatable, Codable, Sendable {
    case off
    case work
    case night
    case travel(durationMinutes: Int, expiresAt: Date)
    case custom

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .work: "Work"
        case .night: "Night"
        case .travel: "Travel"
        case .custom: "Custom"
        }
    }

    fileprivate var closedDisplaySessionHolderName: String {
        switch self {
        case .night: "Night"
        case .travel: "Travel"
        case .off, .work, .custom: "Amphetamine"
        }
    }

    public var travelDurationMinutes: Int? {
        guard case let .travel(durationMinutes, _) = self else { return nil }
        return durationMinutes
    }

    public static let allowedTravelDurations = [30, 60, 90, 120]

    public var isAwayMode: Bool { policy.observesUnlock }
}

public enum ModeDisplayBehavior: Equatable, Sendable {
    case followMacOS
    case keepAwake
    case forceSleepAndMaintain
    case allowSleep
}

public struct OperatingModePolicy: Equatable, Sendable {
    public var displayBehavior: ModeDisplayBehavior
    public var usesClosedDisplayMode: Bool
    public var requiresImmediateLockPolicy: Bool
    public var requiresLockVerification: Bool
    public var requiresBatteryProtection: Bool
    public var observesUnlock: Bool
    public var resleepsAfterDisplayWake: Bool

    public init(
        displayBehavior: ModeDisplayBehavior,
        usesClosedDisplayMode: Bool,
        requiresImmediateLockPolicy: Bool,
        requiresLockVerification: Bool,
        requiresBatteryProtection: Bool,
        observesUnlock: Bool,
        resleepsAfterDisplayWake: Bool
    ) {
        self.displayBehavior = displayBehavior
        self.usesClosedDisplayMode = usesClosedDisplayMode
        self.requiresImmediateLockPolicy = requiresImmediateLockPolicy
        self.requiresLockVerification = requiresLockVerification
        self.requiresBatteryProtection = requiresBatteryProtection
        self.observesUnlock = observesUnlock
        self.resleepsAfterDisplayWake = resleepsAfterDisplayWake
    }
}

public extension OperatingMode {
    var policy: OperatingModePolicy {
        switch self {
        case .off, .custom:
            OperatingModePolicy(
                displayBehavior: .followMacOS,
                usesClosedDisplayMode: false,
                requiresImmediateLockPolicy: false,
                requiresLockVerification: false,
                requiresBatteryProtection: false,
                observesUnlock: false,
                resleepsAfterDisplayWake: false
            )
        case .work:
            OperatingModePolicy(
                displayBehavior: .keepAwake,
                usesClosedDisplayMode: false,
                requiresImmediateLockPolicy: false,
                requiresLockVerification: false,
                requiresBatteryProtection: false,
                observesUnlock: false,
                resleepsAfterDisplayWake: false
            )
        case .night:
            OperatingModePolicy(
                displayBehavior: .forceSleepAndMaintain,
                usesClosedDisplayMode: true,
                requiresImmediateLockPolicy: true,
                requiresLockVerification: true,
                requiresBatteryProtection: true,
                observesUnlock: true,
                resleepsAfterDisplayWake: true
            )
        case .travel:
            OperatingModePolicy(
                displayBehavior: .allowSleep,
                usesClosedDisplayMode: true,
                requiresImmediateLockPolicy: true,
                requiresLockVerification: true,
                requiresBatteryProtection: true,
                observesUnlock: true,
                resleepsAfterDisplayWake: false
            )
        }
    }
}

public extension OperatingMode {
    var turnsDisplaysOffWhileLocked: Bool {
        switch self {
        case .work, .night: true
        case .off, .travel, .custom: false
        }
    }
}

public enum PostUnlockMode: String, Equatable, Codable, Sendable {
    case off
    case work
}

public struct BatteryProtectionRequirement: Equatable, Codable, Sendable {
    public static let allowedPercentages = [5, 10, 15, 20, 25, 30]
    public static let defaultThresholdPercent = 15
    public static let defaultValue = BatteryProtectionRequirement(
        isRequired: true,
        thresholdPercent: defaultThresholdPercent
    )

    public var isRequired: Bool
    public var thresholdPercent: Int

    public init(isRequired: Bool, thresholdPercent: Int) {
        self.isRequired = isRequired
        self.thresholdPercent = Self.allowedPercentages.contains(thresholdPercent)
            ? thresholdPercent
            : Self.defaultThresholdPercent
    }

    private enum CodingKeys: String, CodingKey {
        case isRequired
        case thresholdPercent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isRequired: try container.decode(Bool.self, forKey: .isRequired),
            thresholdPercent: try container.decode(Int.self, forKey: .thresholdPercent)
        )
    }
}

public struct AmphetamineBatteryProtectionConfiguration: Equatable, Sendable {
    public var endsSessionOnLowBattery: Bool
    public var thresholdPercent: Int
    public var promptsBeforeEnding: Bool
    public var ignoresLimitOnExternalPower: Bool

    public init(
        endsSessionOnLowBattery: Bool,
        thresholdPercent: Int,
        promptsBeforeEnding: Bool,
        ignoresLimitOnExternalPower: Bool
    ) {
        self.endsSessionOnLowBattery = endsSessionOnLowBattery
        self.thresholdPercent = thresholdPercent
        self.promptsBeforeEnding = promptsBeforeEnding
        self.ignoresLimitOnExternalPower = ignoresLimitOnExternalPower
    }
}

public enum AmphetaminePreferencesError: Error {
    case accessDenied
}

public enum BatteryProtectionObservation: Equatable, Sendable {
    case matches
    case mismatch
    case accessDenied
    case unavailable
    case unsupportedSettings
    case notRequired
}

public struct BatteryProtectionStatus: Equatable, Sendable {
    public static let readyDefault = BatteryProtectionStatus(
        requirement: .defaultValue,
        configuration: AmphetamineBatteryProtectionConfiguration(
            endsSessionOnLowBattery: true,
            thresholdPercent: BatteryProtectionRequirement.defaultThresholdPercent,
            promptsBeforeEnding: false,
            ignoresLimitOnExternalPower: false
        )
    )

    public var requirement: BatteryProtectionRequirement
    public var observation: BatteryProtectionObservation
    public private(set) var corrections: [String] = []

    public init(
        requirement: BatteryProtectionRequirement,
        configuration: AmphetamineBatteryProtectionConfiguration?
    ) {
        self.requirement = requirement
        guard requirement.isRequired else {
            self.observation = .notRequired
            return
        }
        guard let configuration else {
            self.observation = .unavailable
            return
        }
        if !configuration.endsSessionOnLowBattery {
            corrections.append("Turn on ‘End session if charge (%) is below’.")
        }
        if configuration.thresholdPercent != requirement.thresholdPercent {
            corrections.append("Change the limit from \(configuration.thresholdPercent)% to \(requirement.thresholdPercent)%.")
        }
        if configuration.promptsBeforeEnding {
            corrections.append("Turn off ‘Prompt before ending a session’.")
        }
        if configuration.ignoresLimitOnExternalPower {
            corrections.append("Turn off ‘Ignore charge (%) if power adapter is connected’.")
        }
        self.observation = corrections.isEmpty ? .matches : .mismatch
    }

    public var failureDetail: String? {
        switch observation {
        case .mismatch:
            "Open Amphetamine’s Session Defaults. " + corrections.joined(separator: " ")
        case .accessDenied:
            "macOS blocked access to Amphetamine’s battery settings. Open Setup to check access."
        case .unavailable:
            "Caffeine Modes couldn’t read Amphetamine’s battery settings. Open Setup and click Check Again."
        case .unsupportedSettings:
            "Caffeine Modes can’t verify Amphetamine 6’s battery limit. Keep using Amphetamine 5.3.2 for protected sessions."
        case .matches, .notRequired:
            nil
        }
    }

    public var isReady: Bool {
        observation == .matches || observation == .notRequired
    }
}

public enum LidState: Equatable, Sendable {
    case open
    case closed
    case unavailable
}

public struct ClamshellContext: Equatable, Sendable {
    public var lidState: LidState
    public var externalPowerConnected: Bool?
    public var activeExternalDisplayPresent: Bool?

    public init(
        lidState: LidState,
        externalPowerConnected: Bool?,
        activeExternalDisplayPresent: Bool?
    ) {
        self.lidState = lidState
        self.externalPowerConnected = externalPowerConnected
        self.activeExternalDisplayPresent = activeExternalDisplayPresent
    }

    public var permitsActiveClosedDisplaySessionReplacement: Bool {
        switch lidState {
        case .open:
            true
        case .closed:
            externalPowerConnected == true && activeExternalDisplayPresent == true
        case .unavailable:
            false
        }
    }
}

public enum ControlHealth: String, Equatable, Codable, Sendable {
    case ready
    case amphetamineMissing
    case unsupportedVersion
    case automationDenied
    case setupIncomplete
    case conflicted
    case backendMismatch
}

public enum DisplayStateObservation: Equatable, Sendable {
    case allAsleep
    case visible
    case unavailable
}

public enum ModeSafety: Equatable, Sendable {
    case ready
    case nightDisplaysVisible
    case nightDisplayStateUnavailable
    case nightUnlocked
    case nightLockStateUnavailable
    case travelUnlocked
    case travelLockStateUnavailable
}

public struct AmphetamineState: Equatable, Codable, Sendable {
    public var sessionIsActive: Bool
    public var displaySleepAllowed: Bool
    public var closedDisplayModeEnabled: Bool
    public var triggersEnabled: Bool
    public var sessionTimeRemainingSeconds: Int

    public init(
        sessionIsActive: Bool,
        displaySleepAllowed: Bool,
        closedDisplayModeEnabled: Bool,
        triggersEnabled: Bool,
        sessionTimeRemainingSeconds: Int = 0
    ) {
        self.sessionIsActive = sessionIsActive
        self.displaySleepAllowed = displaySleepAllowed
        self.closedDisplayModeEnabled = closedDisplayModeEnabled
        self.triggersEnabled = triggersEnabled
        self.sessionTimeRemainingSeconds = sessionTimeRemainingSeconds
    }

    public static let inactive = AmphetamineState(
        sessionIsActive: false,
        displaySleepAllowed: true,
        closedDisplayModeEnabled: false,
        triggersEnabled: false,
        sessionTimeRemainingSeconds: -3
    )

    public var closedDisplayPolicy: ClosedDisplayPolicyState {
        if sessionIsActive {
            return .activeSession(enabled: closedDisplayModeEnabled)
        }
        return .inactiveDefault(enabled: closedDisplayModeEnabled)
    }
}

public enum ClosedDisplayPolicyState: Equatable, Sendable {
    case inactiveDefault(enabled: Bool)
    case activeSession(enabled: Bool)
}

public enum OwnedSessionPurpose: String, Equatable, Codable, Sendable {
    case activeMode
    case pendingCleanup
    case readinessTest
}

public struct OwnedSessionSignature: Equatable, Codable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id
        case mode
        case startedAt
        case purpose
        case expectedState
        case schemaVersion
    }

    private static let currentSchemaVersion = 2

    public var id: UUID
    public var mode: OperatingMode
    public var startedAt: Date
    public var purpose: OwnedSessionPurpose
    public var expectedState: AmphetamineState?
    public private(set) var schemaVersion: Int

    public var usesLegacyProjectionFormat: Bool {
        schemaVersion < Self.currentSchemaVersion
    }

    public init(
        id: UUID = UUID(),
        mode: OperatingMode,
        startedAt: Date,
        purpose: OwnedSessionPurpose = .activeMode,
        expectedState: AmphetamineState? = nil
    ) {
        self.id = id
        self.mode = mode
        self.startedAt = startedAt
        self.purpose = purpose
        self.expectedState = expectedState
        schemaVersion = Self.currentSchemaVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        mode = try container.decode(OperatingMode.self, forKey: .mode)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        purpose = try container.decodeIfPresent(OwnedSessionPurpose.self, forKey: .purpose)
            ?? .activeMode
        expectedState = try container.decodeIfPresent(AmphetamineState.self, forKey: .expectedState)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    }
}

public struct ModeSnapshot: Equatable, Sendable {
    public var requestedMode: OperatingMode
    public var observedState: AmphetamineState?
    public var ownershipMarker: OwnedSessionSignature?
    public var health: ControlHealth
    public var safety: ModeSafety
    public var blockingProcesses: [String]
    public var detail: String?
    public var requiresPostUnlockChoice: Bool

    public init(
        requestedMode: OperatingMode,
        observedState: AmphetamineState?,
        ownershipMarker: OwnedSessionSignature?,
        health: ControlHealth,
        safety: ModeSafety = .ready,
        blockingProcesses: [String] = [],
        detail: String? = nil,
        requiresPostUnlockChoice: Bool = false
    ) {
        self.requestedMode = requestedMode
        self.observedState = observedState
        self.ownershipMarker = ownershipMarker
        self.health = health
        self.safety = safety
        self.blockingProcesses = blockingProcesses
        self.detail = detail
        self.requiresPostUnlockChoice = requiresPostUnlockChoice
    }
}

public struct PowerAssertionReport: Equatable, Sendable {
    public var displaySleepBlockingProcesses: [String]
    public var systemSleepBlockingProcesses: [String]
    public var diskIdleBlockingProcesses: [String]
    public var displayWakingProcesses: [String]
    public var lastHardwareInputAt: Date?

    public init(
        displaySleepBlockingProcesses: [String] = [],
        systemSleepBlockingProcesses: [String] = [],
        diskIdleBlockingProcesses: [String] = [],
        displayWakingProcesses: [String] = [],
        lastHardwareInputAt: Date? = nil
    ) {
        self.displaySleepBlockingProcesses = displaySleepBlockingProcesses
        self.systemSleepBlockingProcesses = systemSleepBlockingProcesses
        self.diskIdleBlockingProcesses = diskIdleBlockingProcesses
        self.displayWakingProcesses = displayWakingProcesses
        self.lastHardwareInputAt = lastHardwareInputAt
    }

    public static let empty = PowerAssertionReport()
}

public enum UserActivitySource: Equatable, Sendable {
    case hardware(device: String?)
    case application(name: String)

    public static func parse(processName: String, assertionName: String) -> UserActivitySource {
        let hidPrefix = "com.apple.iohideventsystem.queue.tickle"
        guard assertionName.hasPrefix(hidPrefix) else {
            if processName == "powerd", assertionName.contains("lidopen") {
                return .hardware(device: "lid")
            }
            if processName == "bluetoothd", assertionName.contains("HID Activity") {
                return .hardware(device: "Bluetooth device")
            }
            return .application(name: processName)
        }
        if assertionName.hasPrefix(hidPrefix + ".nxevent") {
            // WindowServer reports synthetic input on behalf of the originating process.
            if let range = assertionName.range(of: " process:") {
                let name = assertionName[range.upperBound...]
                    .split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
                if !name.isEmpty { return .application(name: name) }
            }
            return .application(name: processName)
        }
        var device: String?
        if let start = assertionName.range(of: " product:") {
            var rest = assertionName[start.upperBound...]
            if let end = rest.range(of: " eventType:") { rest = rest[..<end.lowerBound] }
            let name = rest.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, name != "(null)" { device = name }
        }
        return .hardware(device: device)
    }
}

public enum PowerAssertionCategory: Equatable, Sendable {
    case displaySleep
    case systemSleep
    case diskIdle
}

public enum PowerAssertionClassifier {
    public static func category(forType type: String) -> PowerAssertionCategory? {
        switch type {
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
            .displaySleep
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep",
             "NetworkClientActive":
            .systemSleep
        case "PreventDiskIdle":
            .diskIdle
        default:
            nil
        }
    }
}

public enum SetupCheckState: Equatable, Sendable {
    case passed
    case needsAction
    case unchecked(reason: String?)
}

public struct PowerProtectStatus: Equatable, Sendable {
    public var isRequired: Bool
    public var isInstalled: Bool

    public init(isRequired: Bool, isInstalled: Bool) {
        self.isRequired = isRequired
        self.isInstalled = isInstalled
    }

    public var isReady: Bool {
        !isRequired || isInstalled
    }
}

public struct SetupReport: Equatable, Sendable {
    public var amphetamineInstalled: Bool
    public var supportedVersion: Bool
    public var detectedVersion: String?
    public var automation: SetupCheckState
    public var triggers: SetupCheckState
    public var screenLock: SetupCheckState
    public var powerProtect: PowerProtectStatus
    public var batteryProtection: BatteryProtectionStatus
    public var developerDiagnosticPassed: Bool
    public var developerDiagnosticIsActive: Bool
    public var amphetamineSessionIsActive: Bool?
    public var nativeWorkIsActive: Bool

    public init(
        amphetamineInstalled: Bool,
        supportedVersion: Bool,
        detectedVersion: String? = nil,
        automation: SetupCheckState,
        triggers: SetupCheckState,
        screenLock: SetupCheckState,
        powerProtect: PowerProtectStatus,
        batteryProtection: BatteryProtectionStatus = .readyDefault,
        developerDiagnosticPassed: Bool,
        developerDiagnosticIsActive: Bool = false,
        amphetamineSessionIsActive: Bool? = nil,
        nativeWorkIsActive: Bool = false
    ) {
        self.amphetamineInstalled = amphetamineInstalled
        self.supportedVersion = supportedVersion
        self.detectedVersion = detectedVersion
        self.automation = automation
        self.triggers = triggers
        self.screenLock = screenLock
        self.powerProtect = powerProtect
        self.batteryProtection = batteryProtection
        self.developerDiagnosticPassed = developerDiagnosticPassed
        self.developerDiagnosticIsActive = developerDiagnosticIsActive
        self.amphetamineSessionIsActive = amphetamineSessionIsActive
        self.nativeWorkIsActive = nativeWorkIsActive
    }

    public var isReady: Bool {
        amphetamineInstalled
            && supportedVersion
            && automation == .passed
            && triggers == .passed
            && screenLock == .passed
            && powerProtect.isReady
            && batteryProtection.isReady
    }
}

public enum ModeControlError: Error, Equatable, LocalizedError, Sendable {
    case amphetamineMissing
    case unsupportedVersion(found: String?)
    case automationDenied
    case triggersEnabled
    case screenLockNotImmediate
    case powerProtectMissing
    case batteryProtectionNotConfigured(OperatingMode, BatteryProtectionStatus)
    case batteryBelowProtectionLimit(mode: OperatingMode, chargePercent: Int, limitPercent: Int)
    case openLidBeforeReplacingClosedDisplaySession(
        from: OperatingMode,
        to: OperatingMode
    )
    case screenLockStateUnavailable(String)
    case activeSessionRequiresConfirmation
    case sessionStartRequiresConfirmation
    case invalidTravelDuration(Int)
    case operationTimedOut
    case verificationFailed(String)
    case backend(String)

    public var errorDescription: String? {
        switch self {
        case .amphetamineMissing:
            "Amphetamine 5.3.2 or later is required."
        case let .unsupportedVersion(found):
            "Amphetamine 5.3.2 or later is required. Found \(found ?? "an unknown version")."
        case .automationDenied:
            "Automation access to Amphetamine is not available."
        case .triggersEnabled:
            "Disable Amphetamine Triggers before Caffeine Modes takes control."
        case .screenLockNotImmediate:
            "Set Require password after screen saver begins or display is turned off to Immediately."
        case .powerProtectMissing:
            "Install Amphetamine Power Protect before you use Night or Travel."
        case let .batteryProtectionNotConfigured(mode, status):
            "\(mode.displayName) needs battery protection at \(status.requirement.thresholdPercent)%. \(status.failureDetail ?? "")"
        case let .batteryBelowProtectionLimit(.work, chargePercent, limitPercent):
            "Battery at \(chargePercent)%. Plug in your Mac to use Work below \(limitPercent)%."
        case let .batteryBelowProtectionLimit(mode, chargePercent, limitPercent):
            "Your battery is at \(chargePercent)%. Amphetamine stops \(mode.displayName) below \(limitPercent)%, even when plugged in. Charge to \(limitPercent)% or more and try again."
        case let .openLidBeforeReplacingClosedDisplaySession(sourceMode, targetMode):
            "\(sourceMode.closedDisplaySessionHolderName) is keeping this closed Mac awake. Open the lid before you start \(targetMode.displayName)."
        case let .screenLockStateUnavailable(message):
            message
        case .activeSessionRequiresConfirmation:
            "Amphetamine has an active session. Confirm before Caffeine Modes ends or replaces it."
        case .sessionStartRequiresConfirmation:
            "Confirm before Caffeine Modes starts a new mode."
        case let .invalidTravelDuration(minutes):
            "Travel supports only 30, 60, 90, or 120 minutes. Received \(minutes)."
        case .operationTimedOut:
            "The operation did not finish before its safety deadline."
        case let .verificationFailed(message), let .backend(message):
            message
        }
    }
}
