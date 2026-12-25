import CaffeineModesAppSupport
import XCTest

final class DisplayOffEnforcerTests: XCTestCase {
    private func simulate(
        seconds: Double,
        wakeTimes: [Double] = [],
        realInputTimes: [Double] = [],
        litAtStart: Bool = false,
        sleepWorks: (Double) -> Bool = { _ in true },
        observeEvery: Double = 0.1
    ) -> (litSeconds: Double, sleepAttempts: Int, longestLit: Double) {
        var enforcer = DisplayOffEnforcer()
        var lit = litAtStart
        var litSeconds = 0.0, run = 0.0, longest = 0.0
        var attempts = 0
        var lastInput = -1_000_000.0
        var wakes = wakeTimes[...], inputs = realInputTimes[...]
        var t = 0.0
        var nextObserve = 0.0
        while t < seconds {
            while let w = wakes.first, w <= t { lit = true; wakes = wakes.dropFirst() }
            while let i = inputs.first, i <= t { lit = true; lastInput = i; inputs = inputs.dropFirst() }
            if t >= nextObserve {
                nextObserve = t + observeEvery
                let action = enforcer.observe(.init(now: t, locked: true, anyDisplayLit: lit, secondsSinceRealInput: t - lastInput))
                if action == .sleepDisplaysNow {
                    attempts += 1
                    let worked = sleepWorks(t)
                    if worked { lit = false }
                    enforcer.sleepAttemptFinished(displaysNowOff: worked, now: t)
                }
            }
            if lit { litSeconds += 0.1; run += 0.1; longest = max(longest, run) } else { run = 0 }
            t += 0.1
        }
        return (litSeconds, attempts, longest)
    }

    func testAppWakesEvery20SecondsForAnHour() {
        let wakes = stride(from: 5.0, to: 3600, by: 20).map { $0 }
        let r = simulate(seconds: 3600, wakeTimes: wakes)
        XCTAssertLessThan(r.longestLit, 1.5)
        XCTAssertLessThan(r.litSeconds, 3600 * 0.07)
    }

    func testAppWakesEvery3SecondsCannotPostponeSleep() {
        let wakes = stride(from: 5.0, to: 600, by: 3).map { $0 }
        let r = simulate(seconds: 600, wakeTimes: wakes)
        XCTAssertLessThan(r.longestLit, 1.5)
    }

    func testDisplayAlreadyLitWithNoWakeEventIsStillTurnedOff() {
        let r = simulate(seconds: 120, litAtStart: true, observeEvery: 30)
        XCTAssertLessThanOrEqual(r.litSeconds, 31)
        XCTAssertEqual(r.sleepAttempts, 1)
    }

    func testPersonTypingPasswordIsNotInterrupted() {
        let typing = stride(from: 10.0, to: 70, by: 4).map { $0 }
        let r = simulate(seconds: 200, realInputTimes: typing)
        XCTAssertEqual(r.sleepAttempts, 1)
        XCTAssertGreaterThanOrEqual(r.litSeconds, 85)
        XCTAssertLessThanOrEqual(r.litSeconds, 91)
    }

    func testSleepCommandFailingNeverMakesItGiveUp() {
        let r = simulate(seconds: 1200, wakeTimes: [5], sleepWorks: { $0 > 600 })
        XCTAssertGreaterThan(r.sleepAttempts, 15)
        XCTAssertLessThan(r.sleepAttempts, 40)
        XCTAssertLessThan(r.litSeconds, 640)
    }

    func testNothingHappensWhenDisplaysAreAlreadyOffOrMacIsUnlocked() {
        var enforcer = DisplayOffEnforcer()
        XCTAssertEqual(enforcer.observe(.init(now: 1, locked: true, anyDisplayLit: false, secondsSinceRealInput: 999)), .none)
        XCTAssertEqual(enforcer.observe(.init(now: 2, locked: false, anyDisplayLit: true, secondsSinceRealInput: 999)), .none)
    }
}
