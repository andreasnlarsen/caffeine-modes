import AppKit
import CaffeineModesCore
import IOKit.ps
import IOKit.pwr_mgt

final class SystemNativeWork: NativeWorkControlling {
    private var system: IOPMAssertionID?
    private var display: IOPMAssertionID?

    func powerSource() -> WorkPowerSource {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let supply = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue()
        else { return .unavailable }
        return Self.powerSource(providing: supply as String, descriptions: Self.descriptions(in: snapshot))
    }

    static func powerSource(providing supply: String, descriptions: [[String: Any]]) -> WorkPowerSource {
        let type: String
        switch supply {
        case kIOPMACPowerKey: return .external
        case kIOPMBatteryPowerKey: type = kIOPSInternalBatteryType
        case kIOPMUPSPowerKey: type = kIOPSUPSType
        default: return .unavailable
        }
        guard let percent = batteryPercent(in: descriptions, type: type) else { return .unavailable }
        return .battery(percent: percent)
    }

    static func batteryPercent(in snapshot: CFTypeRef, type: String = kIOPSInternalBatteryType) -> Int? {
        batteryPercent(in: descriptions(in: snapshot), type: type)
    }

    private static func descriptions(in snapshot: CFTypeRef) -> [[String: Any]] {
        guard let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }
        return sources.compactMap {
            IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any]
        }
    }

    private static func batteryPercent(in descriptions: [[String: Any]], type: String) -> Int? {
        for source in descriptions where source[kIOPSTypeKey] as? String == type {
            guard source[kIOPSIsPresentKey] as? Bool != false,
                  let current = source[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = source[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0, (0...maximum).contains(current)
            else { continue }
            return Int((Double(current) / Double(maximum) * 100).rounded())
        }
        return nil
    }

    func maintain(keepDisplayAwake: Bool) throws {
        do {
            try Self.renew(&system, type: kIOPMAssertionTypePreventUserIdleSystemSleep)
            if keepDisplayAwake {
                try Self.renew(&display, type: kIOPMAssertionTypePreventUserIdleDisplaySleep)
            } else {
                Self.release(&display)
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        Self.release(&display)
        Self.release(&system)
    }

    deinit { stop() }

    private static func renew(_ handle: inout IOPMAssertionID?, type: String) throws {
        let timeout: TimeInterval = 45
        if let id = handle,
           IOPMAssertionSetProperty(id, kIOPMAssertionTimeoutKey as CFString, timeout as NSNumber) == kIOReturnSuccess,
           isActive(id) {
            return
        }
        release(&handle)
        var id = IOPMAssertionID()
        guard IOPMAssertionCreateWithDescription(
            type as CFString, "Caffeine Modes Work" as CFString, nil, nil, nil,
            timeout, kIOPMAssertionTimeoutActionTurnOff as CFString, &id
        ) == kIOReturnSuccess else {
            throw ModeControlError.backend("macOS could not keep your Mac or displays awake for Work.")
        }
        handle = id
        guard isActive(id) else {
            throw ModeControlError.backend("macOS could not verify that Work is active.")
        }
    }

    private static func isActive(_ id: IOPMAssertionID) -> Bool {
        let properties = IOPMAssertionCopyProperties(id)?.takeRetainedValue() as? [String: Any]
        return properties?[kIOPMAssertionLevelKey] as? Int == kIOPMAssertionLevelOn
    }

    private static func release(_ handle: inout IOPMAssertionID?) {
        guard let id = handle else { return }
        IOPMAssertionRelease(id)
        handle = nil
    }
}

@MainActor
final class WorkEventMonitor: NSObject {
    private let onChange: @MainActor () -> Void
    private var powerSource: CFRunLoopSource?
    private var timer: Timer?

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func setActive(_ active: Bool) {
        guard active != (timer != nil) else { return }
        guard active else {
            timer?.invalidate()
            timer = nil
            if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
            powerSource = nil
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            DistributedNotificationCenter.default().removeObserver(self)
            return
        }

        let renewal = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        timer = renewal
        RunLoop.main.add(renewal, forMode: .common)
        RunLoop.main.add(renewal, forMode: .modalPanel)

        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<WorkEventMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.changed() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
            let modal = CFRunLoopMode(rawValue: RunLoop.Mode.modalPanel.rawValue as CFString)
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, modal)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(notificationReceived), name: NSWorkspace.didWakeNotification, object: nil
        )
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(notificationReceived), name: Notification.Name(name), object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
        onChange()
    }

    @objc private func notificationReceived(_ notification: Notification) {
        changed()
    }

    private func changed() {
        if timer != nil { onChange() }
    }

    isolated deinit { setActive(false) }
}
