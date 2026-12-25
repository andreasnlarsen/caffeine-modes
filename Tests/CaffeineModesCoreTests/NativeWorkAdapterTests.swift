import AppKit
import CaffeineModesCore
import IOKit.ps
import IOKit.pwr_mgt
import XCTest
@testable import CaffeineModesApp

final class NativeWorkAdapterTests: XCTestCase {
    @MainActor
    func testEventMonitorChecksAtActivationAndStopsObservingOnTeardown() {
        var changes = 0
        var monitor: WorkEventMonitor? = WorkEventMonitor { changes += 1 }
        monitor?.setActive(true)
        monitor?.setActive(true)
        XCTAssertEqual(changes, 1)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(changes, 2)
        monitor?.setActive(false)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(changes, 2)
        monitor?.setActive(true)
        XCTAssertEqual(changes, 3)
        monitor = nil
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(changes, 3)
    }

    func testOnlyACCanBypassTheBatteryReading() {
        XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMACPowerKey, descriptions: []), .external)
        let battery: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSCurrentCapacityKey: 7,
            kIOPSMaxCapacityKey: 50,
            kIOPSIsChargingKey: false
        ]
        XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMACPowerKey, descriptions: [battery]), .external)
        XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMBatteryPowerKey, descriptions: [battery]), .battery(percent: 14))
        XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMUPSPowerKey, descriptions: [battery]), .unavailable)
        XCTAssertEqual(SystemNativeWork.powerSource(providing: "Unknown", descriptions: [battery]), .unavailable)
        let ups: [String: Any] = [kIOPSTypeKey: kIOPSUPSType, kIOPSCurrentCapacityKey: 15, kIOPSMaxCapacityKey: 100]
        XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMUPSPowerKey, descriptions: [battery, ups]), .battery(percent: 15))
        for (value, maximum) in [(-1, 100), (12, 0), (24, 23)] {
            var invalid = battery
            invalid[kIOPSCurrentCapacityKey] = value
            invalid[kIOPSMaxCapacityKey] = maximum
            XCTAssertEqual(SystemNativeWork.powerSource(providing: kIOPMBatteryPowerKey, descriptions: [invalid]), .unavailable)
        }
    }

    func testWorkOwnsBoundedSleepRequestsAndReleasesOnlyDisplayWhileLocked() throws {
        let work = SystemNativeWork()
        defer { work.stop() }
        XCTAssertTrue(try workRequests().isEmpty)
        try work.maintain(keepDisplayAwake: true)
        try work.maintain(keepDisplayAwake: true)
        let requests = try workRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(Set(requests.compactMap { $0[kIOPMAssertionTypeKey] as? String }),
                       [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep])
        for request in requests {
            XCTAssertEqual(request[kIOPMAssertionTimeoutKey] as? Int, 45)
        }
        try work.maintain(keepDisplayAwake: false)
        XCTAssertEqual(try workRequests().compactMap { $0[kIOPMAssertionTypeKey] as? String },
                       [kIOPMAssertionTypePreventUserIdleSystemSleep])
        try work.maintain(keepDisplayAwake: true)
        XCTAssertEqual(try workRequests().count, 2)
        work.stop()
        work.stop()
        XCTAssertTrue(try workRequests().isEmpty)
    }

    func testDeinitializationReleasesTheNativeRequests() throws {
        var work: SystemNativeWork? = SystemNativeWork()
        try work?.maintain(keepDisplayAwake: true)
        XCTAssertEqual(try workRequests().count, 2)
        work = nil
        XCTAssertTrue(try workRequests().isEmpty)
    }

    private func workRequests() throws -> [[String: Any]] {
        var result: Unmanaged<CFDictionary>?
        XCTAssertEqual(IOPMCopyAssertionsByProcess(&result), kIOReturnSuccess)
        let requests = try XCTUnwrap(result?.takeRetainedValue() as? [NSNumber: [[String: Any]]])
        let pid = NSNumber(value: ProcessInfo.processInfo.processIdentifier)
        return (requests[pid] ?? []).filter { $0[kIOPMAssertionNameKey] as? String == "Caffeine Modes Work" }
    }
}
