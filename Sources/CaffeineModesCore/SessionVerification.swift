import Foundation

extension AmphetamineState {
    enum Check {
        case start
        case diagnostic
        case ongoing(Date)
    }

    func mismatch(for mode: OperatingMode, check: Check) -> String? {
        if mode == .off { return sessionIsActive ? "Amphetamine still reports an active session." : nil }
        guard mode.isAwayMode else { return "This Amphetamine session is separate from Caffeine Modes." }
        let name: String
        if case .diagnostic = check {
            name = "Closed-lid diagnostic"
        } else {
            name = mode.displayName
        }
        guard sessionIsActive else { return "\(name) is off. Amphetamine reports no active session." }

        var issues: [String] = []
        if !displaySleepAllowed { issues.append("Display sleep is blocked. It must be allowed.") }
        if !closedDisplayModeEnabled { issues.append("Closed-Display Mode is off. It must be on.") }
        switch check {
        case .ongoing: break
        case .start, .diagnostic:
            if triggersEnabled { issues.append("Triggers are on. They must be off.") }
        }
        let seconds = sessionTimeRemainingSeconds
        if case let .travel(minutes, expiresAt) = mode {
            let expected: ClosedRange<Int>
            switch check {
            case .start:
                expected = (minutes * 60 - 30)...(minutes * 60)
            case .diagnostic:
                expected = 1...60
            case let .ongoing(now):
                let remaining = Int(expiresAt.timeIntervalSince(now).rounded(.up))
                guard remaining + 5 > 0 else { return "The Travel session is still active after its timer ended." }
                expected = max(1, remaining - 5)...(remaining + 5)
            }
            if !expected.contains(seconds) {
                issues.append("Expected \(expected.lowerBound)–\(expected.upperBound) seconds remaining. \(timerDescription)")
            }
        } else if seconds != 0 {
            issues.append("Night requires an unlimited session. \(timerDescription)")
        }
        guard !issues.isEmpty else { return nil }
        return "Amphetamine’s settings don’t match \(name). " + issues.joined(separator: " ")
    }

    private var timerDescription: String {
        switch sessionTimeRemainingSeconds {
        case 0: "Amphetamine reports an unlimited session."
        case -1: "Amphetamine reports a Trigger session."
        case -2: "Amphetamine reports an app or date-based session."
        case -3: "Amphetamine’s timer reports no active session."
        case 1: "Amphetamine reports 1 second remaining."
        case let seconds where seconds > 0: "Amphetamine reports \(seconds) seconds remaining."
        default: "Amphetamine returned an unknown timer value (\(sessionTimeRemainingSeconds))."
        }
    }
}
