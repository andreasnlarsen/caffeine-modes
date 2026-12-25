import Foundation

/// Opening a modal alert inside a main-queue job blocks Amphetamine calls until the alert closes.
@MainActor
public enum RunLoopModal {
    public static func run<T: Sendable>(_ body: @escaping @MainActor () -> T) async -> T {
        await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            // Exclude event tracking so alerts wait until the menu closes.
            let modalPanel = RunLoop.Mode("NSModalPanelRunLoopMode")
            RunLoop.main.perform(inModes: [.default, modalPanel]) {
                let value = MainActor.assumeIsolated(body)
                continuation.resume(returning: value)
            }
        }
    }
}
