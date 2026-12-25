import Foundation

public enum WorkPowerSource: Equatable, Sendable {
    public static let minimumBatteryPercent = 15

    case external
    case battery(percent: Int)
    case unavailable
}

public protocol NativeWorkControlling: AnyObject {
    func powerSource() -> WorkPowerSource
    func maintain(keepDisplayAwake: Bool) throws
    func stop()
}

public protocol AmphetamineControlling: AnyObject {
    var isInstalled: Bool { get }
    /// Passive checks must test this first because readState can launch Amphetamine.
    var isRunning: Bool { get }
    var installedVersion: String? { get }

    func readState(timeout: TimeInterval) throws -> AmphetamineState
    func startInfiniteSession(displaySleepAllowed: Bool, timeout: TimeInterval) throws
    func startTimedSession(minutes: Int, displaySleepAllowed: Bool, timeout: TimeInterval) throws
    func endSession(timeout: TimeInterval) throws
    func setClosedDisplayMode(enabled: Bool, timeout: TimeInterval) throws
    func setTriggers(enabled: Bool, timeout: TimeInterval) throws
}

public protocol PowerAssertionInspecting: AnyObject {
    func inspect(timeout: TimeInterval) throws -> PowerAssertionReport
}

public protocol ScreenLockPolicyChecking: AnyObject {
    func hasImmediateScreenLock(timeout: TimeInterval) throws -> Bool
}

public protocol ScreenLockStateInspecting: AnyObject {
    func screenIsLocked() throws -> Bool
}

public protocol PowerProtectInspecting: AnyObject {
    func inspect(for generation: AmphetamineGeneration?) -> PowerProtectStatus
}

public protocol ClamshellContextInspecting: AnyObject {
    func currentContext() -> ClamshellContext
}

public protocol AmphetamineBatteryProtectionInspecting: AnyObject {
    func inspect(timeout: TimeInterval) throws -> AmphetamineBatteryProtectionConfiguration?
}

public protocol BatteryLevelInspecting: AnyObject {
    func currentChargePercent() -> Int?
}

public final class UnknownBatteryLevel: BatteryLevelInspecting {
    public init() {}
    public func currentChargePercent() -> Int? { nil }
}

public protocol DisplaySleeping: AnyObject {
    func sleepDisplay(timeout: TimeInterval) throws
}

public protocol DisplayStateInspecting: AnyObject {
    func currentState() -> DisplayStateObservation
}

public protocol ModeStateStoring: AnyObject {
    var lastRequestedMode: OperatingMode { get set }
    var ownedSessionSignature: OwnedSessionSignature? { get set }
    var closedDisplayReadinessPassed: Bool { get set }
    var launchAtLoginPromptWasShown: Bool { get set }
    var postUnlockMode: PostUnlockMode { get set }
}

public protocol BatteryProtectionRequirementStoring: AnyObject {
    var batteryProtectionRequirement: BatteryProtectionRequirement { get set }
}

public protocol TimeProviding: AnyObject {
    var now: Date { get }
}

public protocol MonotonicTimeProviding: AnyObject {
    var now: TimeInterval { get }
}

public protocol SafetyPollWaiting: AnyObject {
    func wait(for interval: TimeInterval)
}

public final class SystemMonotonicTimeProvider: MonotonicTimeProviding {
    public init() {}
    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

public final class SystemSafetyPollWaiter: SafetyPollWaiting {
    public init() {}

    public func wait(for interval: TimeInterval) {
        Thread.sleep(forTimeInterval: interval)
    }
}

public final class SystemTimeProvider: TimeProviding {
    public init() {}
    public var now: Date { Date() }
}

public protocol ModeControlling: AnyObject {
    func reconcile() -> ModeSnapshot
    func transition(to mode: OperatingMode, replacingActiveSession: Bool) throws -> ModeSnapshot
    func setupReport() -> SetupReport
    func disableTriggers() throws
    func runClosedDisplayReadinessTest(authorizingSessionReplacement: Bool) throws
    func handleScreenUnlocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot
    func sleepDisplaysIfLocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot
    func retryNightDisplaySleep(expectedOwnershipID: UUID?) throws -> ModeSnapshot
    func retryTravelLock(expectedOwnershipID: UUID?) throws -> ModeSnapshot
    func hasActiveSessionForQuit() throws -> Bool
    func endActiveSessionForQuit() throws
}
