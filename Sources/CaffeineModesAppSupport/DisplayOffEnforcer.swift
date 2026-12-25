import Foundation

public struct DisplayOffEnforcer: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case wait(until: TimeInterval)
        case sleepDisplaysNow
    }

    public struct Observation: Sendable {
        public var now: TimeInterval
        public var locked: Bool
        public var anyDisplayLit: Bool
        public var secondsSinceRealInput: TimeInterval
        public init(now: TimeInterval, locked: Bool, anyDisplayLit: Bool, secondsSinceRealInput: TimeInterval) {
            self.now = now; self.locked = locked; self.anyDisplayLit = anyDisplayLit
            self.secondsSinceRealInput = secondsSinceRealInput
        }
    }

    private let humanGrace: TimeInterval
    private let settleDelay: TimeInterval
    private let backoff: [TimeInterval]
    private var litSince: TimeInterval?
    private var notBefore: TimeInterval?
    private var failures = 0

    public init(humanGrace: TimeInterval = 30, settleDelay: TimeInterval = 1, backoff: [TimeInterval] = [2, 5, 15, 30]) {
        self.humanGrace = humanGrace; self.settleDelay = settleDelay; self.backoff = backoff
    }

    public mutating func observe(_ o: Observation) -> Action {
        guard o.locked, o.anyDisplayLit else {
            litSince = nil; notBefore = nil; failures = 0
            return .none
        }
        if litSince == nil { litSince = o.now }
        let lastRealInput = o.now - o.secondsSinceRealInput
        var target = max(litSince! + settleDelay, lastRealInput + humanGrace)
        if let notBefore { target = max(target, notBefore) }
        return o.now >= target ? .sleepDisplaysNow : .wait(until: target)
    }

    public mutating func sleepAttemptFinished(displaysNowOff: Bool, now: TimeInterval) {
        if displaysNowOff {
            litSince = nil; notBefore = nil; failures = 0
        } else {
            notBefore = now + backoff[min(failures, backoff.count - 1)]
            failures += 1
        }
    }
}

public struct LockedDisplayObservation: Equatable, Sendable {
    public var locked: Bool
    public var anyDisplayLit: Bool
    public var secondsSinceRealInput: TimeInterval

    public init(locked: Bool, anyDisplayLit: Bool, secondsSinceRealInput: TimeInterval) {
        self.locked = locked
        self.anyDisplayLit = anyDisplayLit
        self.secondsSinceRealInput = secondsSinceRealInput
    }
}

public protocol LockedDisplayObserving: AnyObject {
    func observe() -> LockedDisplayObservation
}
