import AppKit
import Carbon
import CaffeineModesAppSupport
import CaffeineModesCore
import Foundation

final class AmphetamineClient: AmphetamineControlling {
    private static let bundleIdentifier = "com.if.Amphetamine"

    var isInstalled: Bool {
        MainThreadExecutor.run { Self.applicationURL != nil }
    }

    var isRunning: Bool {
        MainThreadExecutor.run {
            !NSRunningApplication.runningApplications(
                withBundleIdentifier: Self.bundleIdentifier
            ).isEmpty
        }
    }

    var installedVersion: String? {
        MainThreadExecutor.run {
            guard let url = Self.applicationURL,
                  let bundle = Bundle(url: url)
            else { return nil }
            return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }
    }

    func readState(timeout: TimeInterval) throws -> AmphetamineState {
        try execute("""
        tell application id "com.if.Amphetamine"
            return {session is active, display sleep allowed, closed display mode enabled, Triggers are enabled, session time remaining}
        end tell
        """, timeout: timeout, transform: Self.decodeState)
    }

    @MainActor
    static func decodeState(_ descriptor: NSAppleEventDescriptor) throws -> AmphetamineState {
        func field(_ index: Int, _ name: String) throws -> NSAppleEventDescriptor {
            guard descriptor.numberOfItems >= index, let item = descriptor.atIndex(index),
                  item.descriptorType != typeNull
            else { throw ModeControlError.backend("Amphetamine didn’t return \(name).") }
            return item
        }
        func flag(_ index: Int, _ name: String) throws -> Bool {
            let item = try field(index, name)
            switch item.descriptorType {
            case typeBoolean, typeTrue, typeFalse: return item.booleanValue
            case typeSInt16, typeSInt32, typeSInt64:
                guard [0, 1].contains(item.int32Value) else {
                    throw ModeControlError.backend("Amphetamine returned an invalid value for \(name).")
                }
                return item.int32Value == 1
            default: throw ModeControlError.backend("Amphetamine returned an invalid value for \(name).")
            }
        }
        let active = try flag(1, "the session status")
        let display = try flag(2, "the display sleep setting")
        let lid = try flag(3, "the Closed-Display Mode setting")
        let triggers = try flag(4, "the Triggers setting")
        let timer = try field(5, "the session timer")
        guard [typeSInt16, typeSInt32, typeSInt64].contains(timer.descriptorType) else {
            throw ModeControlError.backend("Amphetamine returned an invalid session timer.")
        }
        return AmphetamineState(
            sessionIsActive: active, displaySleepAllowed: display, closedDisplayModeEnabled: lid,
            triggersEnabled: triggers, sessionTimeRemainingSeconds: Int(timer.int32Value)
        )
    }

    func startInfiniteSession(displaySleepAllowed: Bool, timeout: TimeInterval) throws {
        let allowed = displaySleepAllowed ? "true" : "false"
        try execute("""
        tell application id "com.if.Amphetamine"
            start new session with options {duration:0, interval:0, displaySleepAllowed:\(allowed)}
        end tell
        """, timeout: timeout) { _ in () }
    }

    func startTimedSession(minutes: Int, displaySleepAllowed: Bool, timeout: TimeInterval) throws {
        guard OperatingMode.allowedTravelDurations.contains(minutes) || minutes == 1 else {
            throw ModeControlError.invalidTravelDuration(minutes)
        }
        let allowed = displaySleepAllowed ? "true" : "false"
        try execute("""
        tell application id "com.if.Amphetamine"
            start new session with options {duration:\(minutes), interval:minutes, displaySleepAllowed:\(allowed)}
        end tell
        """, timeout: timeout) { _ in () }
    }

    func endSession(timeout: TimeInterval) throws {
        try execute(
            "tell application id \"com.if.Amphetamine\" to end session",
            timeout: timeout
        ) { _ in () }
    }

    func setClosedDisplayMode(enabled: Bool, timeout: TimeInterval) throws {
        let command = enabled ? "enable closed display mode" : "disable closed display mode"
        try execute(
            "tell application id \"com.if.Amphetamine\" to \(command)",
            timeout: timeout
        ) { _ in () }
    }

    func setTriggers(enabled: Bool, timeout: TimeInterval) throws {
        let command = enabled ? "enable Triggers" : "disable Triggers"
        try execute(
            "tell application id \"com.if.Amphetamine\" to \(command)",
            timeout: timeout
        ) { _ in () }
    }

    @MainActor
    private static var applicationURL: URL? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    private func execute<T: Sendable>(
        _ source: String,
        timeout: TimeInterval,
        transform: @escaping @MainActor (NSAppleEventDescriptor) throws -> T
    ) throws -> T {
        try MainThreadExecutor.run {
            try Self.executeOnMainThread(
                source,
                timeout: timeout,
                transform: transform
            )
        }
    }

    @MainActor
    private static func executeOnMainThread<T: Sendable>(
        _ source: String,
        timeout: TimeInterval,
        transform: (NSAppleEventDescriptor) throws -> T
    ) throws -> T {
        precondition(Thread.isMainThread)
        guard applicationURL != nil else { throw ModeControlError.amphetamineMissing }
        let timeoutLiteral = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            max(0.001, timeout)
        )
        let timedSource = """
        with timeout of \(timeoutLiteral) seconds
            \(source)
        end timeout
        """
        guard let script = NSAppleScript(source: timedSource) else {
            throw ModeControlError.backend("Caffeine Modes could not create its fixed Amphetamine command.")
        }

        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let code = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            if code == -1743 || code == -1744 {
                throw ModeControlError.automationDenied
            }
            if code == -1712 {
                throw ModeControlError.operationTimedOut
            }
            let message = errorInfo[NSAppleScript.errorMessage] as? String
                ?? "Amphetamine rejected an Automation command."
            throw ModeControlError.backend(message)
        }
        return try transform(result)
    }
}
