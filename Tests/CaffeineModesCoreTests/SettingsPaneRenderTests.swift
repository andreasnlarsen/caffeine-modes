import AppKit
import CaffeineModesAppSupport
import CaffeineModesCore
import XCTest
@testable import CaffeineModesApp

final class SettingsPaneRenderTests: XCTestCase {
    private let readyReport = SetupReport(
        amphetamineInstalled: true,
        supportedVersion: true,
        detectedVersion: "5.3.2",
        automation: .passed,
        triggers: .passed,
        screenLock: .passed,
        powerProtect: PowerProtectStatus(isRequired: true, isInstalled: true),
        developerDiagnosticPassed: false,
        amphetamineSessionIsActive: false
    )

    private let needsActionReport = SetupReport(
        amphetamineInstalled: true,
        supportedVersion: false,
        detectedVersion: "5.2.1",
        automation: .needsAction,
        triggers: .needsAction,
        screenLock: .needsAction,
        powerProtect: PowerProtectStatus(isRequired: true, isInstalled: false),
        batteryProtection: BatteryProtectionStatus(
            requirement: .defaultValue,
            configuration: nil
        ),
        developerDiagnosticPassed: false
    )

    @MainActor
    func testStartupCompletionWaitsForCoalescedBatteryReport() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        var mismatchReport = readyReport
        mismatchReport.batteryProtection = BatteryProtectionStatus(
            requirement: .init(isRequired: true, thresholdPercent: 30),
            configuration: AmphetamineBatteryProtectionConfiguration(
                endsSessionOnLowBattery: true,
                thresholdPercent: 15,
                promptsBeforeEnding: false,
                ignoresLimitOnExternalPower: true
            )
        )
        let controller = SequencedReportModeController(
            reports: [readyReport, mismatchReport]
        )
        addTeardownBlock {
            controller.releaseFirstReport()
        }
        let requirementStore = MemoryBatteryProtectionRequirementStore()
        let windowController = SettingsWindowController(
            controller: controller,
            store: MemoryStore(),
            batteryProtectionRequirement: requirementStore,
            launchManager: RenderStubLaunchManager()
        )
        let completion = expectation(description: "startup uses the final setup report")
        var completionResults: [Bool] = []

        windowController.checkAndShowIfNeeded { isReady in
            completionResults.append(isReady)
            completion.fulfill()
        }
        wait(for: [controller.firstReportStarted], timeout: 1)

        let popUp = try XCTUnwrap(findPopUp(in: windowController))
        popUp.selectItem(withTag: 30)
        _ = popUp.sendAction(popUp.action, to: popUp.target)
        controller.releaseFirstReport()

        wait(for: [completion], timeout: 2)
        XCTAssertEqual(completionResults, [false])
        XCTAssertEqual(controller.reportCallCount, 2)
        XCTAssertEqual(
            requirementStore.batteryProtectionRequirement.thresholdPercent,
            30
        )
    }

    @MainActor
    func testStartupNeedsAttentionReportDoesNotRevertToChecking() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let windowController = SettingsWindowController(
            controller: RenderStubModeController(report: needsActionReport, reportDelay: 0),
            store: MemoryStore(),
            batteryProtectionRequirement: MemoryBatteryProtectionRequirementStore(),
            launchManager: RenderStubLaunchManager()
        )
        addTeardownBlock { @MainActor in
            windowController.window?.orderOut(nil)
        }
        let completion = expectation(description: "startup report is accepted")
        var isReady: Bool?

        windowController.checkAndShowIfNeeded { ready in
            isReady = ready
            completion.fulfill()
        }

        wait(for: [completion], timeout: 2)
        XCTAssertEqual(isReady, false)
        XCTAssertEqual(
            staticTextCount(in: windowController, containing: "Setup needs attention"),
            1
        )
        XCTAssertEqual(staticTextCount(in: windowController, containing: "Checking…"), 0)
    }

    @MainActor
    func testGeneralSetupAndModesPanesFitTheirContent() throws {
        let windowController = try makeWindowController(report: readyReport)
        let generalSize = try contentSize(of: windowController)
        let topEdge = try windowTopEdge(of: windowController)
        try snapshot(windowController, name: "general")
        XCTAssertEqual(windowController.window?.title, "General")
        for text in [
            "Work stops when you quit Caffeine Modes",
            "Below 15% charge, Work runs only on external power",
            "Work leaves Amphetamine’s settings unchanged"
        ] {
            XCTAssertEqual(staticTextCount(in: windowController, containing: text), 1)
        }
        XCTAssertEqual(
            staticTextCount(in: windowController, containing: "will not start until Amphetamine matches"),
            1,
            "General must state the battery-protection requirement exactly once"
        )
        XCTAssertEqual(
            staticTextCount(in: windowController, containing: "After you unlock"),
            1,
            "General must scope the confirmation text to unlock handling"
        )

        try selectPane(windowController, .setup)
        waitUntilIdle(windowController)
        let setupSize = try contentSize(of: windowController)
        try snapshot(windowController, name: "setup-ready")
        XCTAssertEqual(windowController.window?.title, "Setup")

        try selectPane(windowController, .modes)
        let modesSize = try contentSize(of: windowController)
        try snapshot(windowController, name: "modes")
        XCTAssertEqual(windowController.window?.title, "Modes")

        for size in [generalSize, setupSize, modesSize] {
            XCTAssertEqual(size.width, 720, accuracy: 0.5)
            XCTAssertLessThan(size.height, 620, "Panes must stay compact")
        }
        XCTAssertLessThan(
            generalSize.height,
            380,
            "General must stay below the 380-point product ceiling"
        )
        XCTAssertGreaterThan(setupSize.height, generalSize.height + 40, "Heights must follow content")
        try XCTAssertEqual(windowTopEdge(of: windowController), topEdge, accuracy: 0.5)
    }

    @MainActor
    func testSetupPaneWithAllActionsPendingStaysCompact() throws {
        let windowController = try makeWindowController(report: needsActionReport)
        let topEdge = try windowTopEdge(of: windowController)
        try selectPane(windowController, .setup)
        waitUntilIdle(windowController)
        let setupSize = try contentSize(of: windowController)
        try snapshot(windowController, name: "setup-needs-action")
        XCTAssertLessThan(setupSize.height, 620, "Setup with six checks must stay compact")
        try XCTAssertEqual(windowTopEdge(of: windowController), topEdge, accuracy: 0.5)
    }

    @MainActor
    func testSetupPaneWithAmphetamineDataAccessDenied() throws {
        var report = readyReport
        report.batteryProtection.observation = .accessDenied
        let windowController = try makeWindowController(report: report)
        try selectPane(windowController, .setup)
        waitUntilIdle(windowController)
        try snapshot(windowController, name: "setup-amphetamine-access-denied")
        XCTAssertEqual(staticTextCount(in: windowController, containing: "Files & Folders"), 1)
        XCTAssertLessThan(try contentSize(of: windowController).height, 620)
    }

    @MainActor
    func testSetupShowsVersionSpecificPowerProtectAndBatteryFailures() throws {
        var report = readyReport
        report.detectedVersion = "6.0"
        report.powerProtect.isInstalled = false
        report.batteryProtection.observation = .unsupportedSettings
        let presentation = SetupStatusPresentation.make(report: report)
        XCTAssertEqual(presentation.powerProtect.action, .getPowerProtectForSix)
        XCTAssertNil(presentation.batteryProtection.action)
        XCTAssertFalse(presentation.isComplete)
        let controller = try makeWindowController(report: report)
        try selectPane(controller, .setup)
        waitUntilIdle(controller)
        try snapshot(controller, name: "setup-amphetamine-6")
        XCTAssertLessThan(try contentSize(of: controller).height, 620)
    }

    @MainActor
    func testSetupShowsAllIncorrectBatterySettings() throws {
        var report = readyReport
        report.batteryProtection = BatteryProtectionStatus(
            requirement: .defaultValue,
            configuration: .init(endsSessionOnLowBattery: false, thresholdPercent: 5,
                                 promptsBeforeEnding: true, ignoresLimitOnExternalPower: true)
        )
        let controller = try makeWindowController(report: report)
        try selectPane(controller, .setup)
        waitUntilIdle(controller)
        try snapshot(controller, name: "setup-battery-settings")
        XCTAssertEqual(staticTextCount(in: controller, containing: "from 5% to 15%"), 1)
        XCTAssertLessThan(try contentSize(of: controller).height, 620)
    }

    @MainActor
    func testSetupPaneCheckingState() throws {
        let windowController = try makeWindowController(report: readyReport, reportDelay: 1.2)
        try selectPane(windowController, .setup)
        pumpRunLoop(seconds: 0.3)
        XCTAssertTrue(windowController.isBusy, "Expected to capture the in-flight checking state")
        try snapshot(windowController, name: "setup-checking")
        waitUntilIdle(windowController)
    }

    @MainActor
    func testDeveloperPaneStaysCompact() throws {
        let windowController = try makeWindowController(report: readyReport)
        windowController.show(pane: .developer, includeDeveloper: true)
        waitUntilIdle(windowController)
        let developerSize = try contentSize(of: windowController)
        try snapshot(windowController, name: "developer")
        XCTAssertEqual(windowController.window?.title, "Developer")
        XCTAssertLessThan(developerSize.height, 300, "Developer must stay compact")
    }

    @MainActor
    func testOpenDeveloperPaneTracksWorkWithoutStartingAnAmphetamineSession() throws {
        let windowController = try makeWindowController(report: readyReport)
        windowController.show(pane: .developer, includeDeveloper: true)
        waitUntilIdle(windowController)
        let run = try XCTUnwrap(findButton(titled: "Run Diagnostic", in: windowController))
        XCTAssertTrue(run.isEnabled)
        windowController.updateDiagnosticAvailability(for: ModeSnapshot(
            requestedMode: .work, observedState: nil, ownershipMarker: nil, health: .ready
        ))
        XCTAssertFalse(run.isEnabled)
        XCTAssertEqual(staticTextCount(in: windowController, containing: "Turn Off Work first"), 1)
        windowController.updateDiagnosticAvailability(for: ModeSnapshot(
            requestedMode: .off, observedState: .inactive, ownershipMarker: nil, health: .ready
        ))
        XCTAssertTrue(run.isEnabled)
    }

    @MainActor
    func testSelectedToolbarItemSurvivesAppearanceSwitch() throws {
        let windowController = try makeWindowController(report: readyReport)
        let lightToolbar = try XCTUnwrap(windowController.window?.toolbar)

        applyAppAppearance(named: .darkAqua)
        pumpRunLoop(seconds: 0.1)
        let darkToolbar = try XCTUnwrap(windowController.window?.toolbar)
        XCTAssertTrue(
            darkToolbar !== lightToolbar,
            "Toolbar must rebuild on appearance change so the selection capsule re-resolves"
        )
        XCTAssertEqual(darkToolbar.selectedItemIdentifier?.rawValue, "general")
        try applyWindowAppearance(named: .darkAqua, to: windowController)
        let darkCapture = try snapshot(windowController, name: "general-dark-after-switch")
        try XCTAssertLessThan(
            backgroundBrightness(ofPNG: darkCapture), 0.4,
            "Dark capture must contain real dark pixels"
        )
        try XCTAssertLessThan(
            selectedCapsuleBrightness(in: windowController, capture: darkCapture), 0.6,
            "Selected capsule must stay legible after a light-to-dark switch"
        )
        windowController.window?.appearance = nil

        applyAppAppearance(named: .aqua)
        try applyWindowAppearance(named: .aqua, to: windowController)
        pumpRunLoop(seconds: 0.1)
        let restoredToolbar = try XCTUnwrap(windowController.window?.toolbar)
        XCTAssertTrue(restoredToolbar !== darkToolbar, "Dark-to-light must rebuild as well")
        XCTAssertEqual(restoredToolbar.selectedItemIdentifier?.rawValue, "general")
        let lightCapture = try snapshot(windowController, name: "general-light-after-switch")
        try XCTAssertGreaterThan(
            backgroundBrightness(ofPNG: lightCapture), 0.6,
            "Light capture must contain real light pixels"
        )
        XCTAssertNotEqual(darkCapture, lightCapture, "Dark and light captures must differ")
    }

    @MainActor
    func testGeneralRefreshesLaunchAtLoginWhenWindowBecomesKey() throws {
        let launchManager = RenderStubLaunchManager()
        let windowController = try makeWindowController(
            report: readyReport,
            launchManager: launchManager
        )
        let checkbox = try XCTUnwrap(
            findLaunchAtLoginCheckbox(in: windowController),
            "General must contain the Launch at Login checkbox"
        )
        XCTAssertEqual(checkbox.state, .off)

        launchManager.isEnabled = true
        windowController.windowDidBecomeKey(
            Notification(name: NSWindow.didBecomeKeyNotification)
        )
        XCTAssertEqual(
            checkbox.state, .on,
            "General must reread Launch at Login when the window becomes key"
        )
    }

    @MainActor
    func testGeneralBatteryProtectionRequirementDefaultsAndToggle() throws {
        let requirementStore = MemoryBatteryProtectionRequirementStore()
        let windowController = try makeWindowController(
            report: readyReport,
            batteryProtectionRequirement: requirementStore
        )
        let checkbox = try XCTUnwrap(
            findButton(
                titled: "Require battery protection for Night and Travel at:",
                in: windowController
            )
        )
        let popUp = try XCTUnwrap(findPopUp(in: windowController))

        XCTAssertEqual(checkbox.state, .on)
        XCTAssertTrue(popUp.isEnabled)
        XCTAssertEqual(popUp.titleOfSelectedItem, "15%")
        XCTAssertEqual(
            popUp.itemArray.map(\.tag),
            BatteryProtectionRequirement.allowedPercentages
        )
        XCTAssertEqual(popUp.accessibilityLabel(), "Battery level")

        var changeCount = 0
        windowController.onBatteryProtectionRequirementChanged = { changeCount += 1 }
        windowController.confirmBatteryProtectionOptOut = { true }
        let heightBeforeToggle = try contentSize(of: windowController).height
        checkbox.performClick(nil)
        pumpRunLoop(seconds: 0.05)

        XCTAssertFalse(requirementStore.batteryProtectionRequirement.isRequired)
        XCTAssertFalse(popUp.isEnabled)
        XCTAssertEqual(changeCount, 1)
        try XCTAssertEqual(
            contentSize(of: windowController).height,
            heightBeforeToggle,
            accuracy: 0.5
        )
        try snapshot(windowController, name: "general-battery-off")

        checkbox.performClick(nil)
        popUp.selectItem(withTag: 30)
        _ = popUp.sendAction(popUp.action, to: popUp.target)
        XCTAssertTrue(requirementStore.batteryProtectionRequirement.isRequired)
        XCTAssertEqual(requirementStore.batteryProtectionRequirement.thresholdPercent, 30)
        XCTAssertEqual(changeCount, 3)
    }

    @MainActor
    func testDarkAppearanceUsesSemanticColors() throws {
        let windowController = try makeWindowController(report: needsActionReport)
        try applyWindowAppearance(named: .aqua, to: windowController)
        try selectPane(windowController, .setup)
        waitUntilIdle(windowController)
        let lightSetup = try captureWindowImage(windowController)
        try selectPane(windowController, .modes)
        let lightModes = try captureWindowImage(windowController)
        try XCTAssertGreaterThan(backgroundBrightness(ofPNG: lightSetup), 0.6)
        try XCTAssertGreaterThan(backgroundBrightness(ofPNG: lightModes), 0.6)

        try applyWindowAppearance(named: .darkAqua, to: windowController)
        try selectPane(windowController, .setup)
        waitUntilIdle(windowController)
        let darkSetup = try snapshot(windowController, name: "setup-needs-action-dark")
        try selectPane(windowController, .modes)
        let darkModes = try snapshot(windowController, name: "modes-dark")

        try XCTAssertLessThan(
            backgroundBrightness(ofPNG: darkSetup), 0.4,
            "Setup dark capture must contain real dark pixels"
        )
        try XCTAssertLessThan(
            backgroundBrightness(ofPNG: darkModes), 0.4,
            "Modes dark capture must contain real dark pixels"
        )
        XCTAssertNotEqual(darkSetup, lightSetup, "Setup dark PNG must differ from light")
        XCTAssertNotEqual(darkModes, lightModes, "Modes dark PNG must differ from light")
    }

    @MainActor
    func testToolbarBuiltUnderDarkAppearance() throws {
        applyAppAppearance(named: .darkAqua)
        let windowController = try makeWindowController(report: readyReport)
        pumpRunLoop(seconds: 0.1)
        try applyWindowAppearance(named: .darkAqua, to: windowController)
        let capture = try snapshot(windowController, name: "general-built-dark")
        try XCTAssertLessThan(
            backgroundBrightness(ofPNG: capture), 0.4,
            "Built-under-dark capture must contain real dark pixels"
        )
        try XCTAssertLessThan(
            selectedCapsuleBrightness(in: windowController, capture: capture), 0.6,
            "Selected capsule must render as dark glass, not a white fallback"
        )
    }

    @MainActor
    private func applyAppAppearance(named name: NSAppearance.Name) {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: name)
        addTeardownBlock { @MainActor in
            NSApp.appearance = nil
        }
    }

    // MARK: - Harness

    @MainActor
    private func makeWindowController(
        report: SetupReport,
        reportDelay: TimeInterval = 0,
        launchManager: RenderStubLaunchManager = RenderStubLaunchManager(),
        batteryProtectionRequirement: MemoryBatteryProtectionRequirementStore = .init()
    ) throws -> SettingsWindowController {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RENDER_SETTINGS_PANES"] == "1",
            "Set RENDER_SETTINGS_PANES=1 to render settings pane evidence"
        )
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let windowController = SettingsWindowController(
            controller: RenderStubModeController(report: report, reportDelay: reportDelay),
            store: MemoryStore(),
            batteryProtectionRequirement: batteryProtectionRequirement,
            launchManager: launchManager
        )
        let window = try XCTUnwrap(windowController.window)
        // WindowServer may move offscreen windows onscreen. Keep this one behind the desktop.
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
        }
        pumpRunLoop(seconds: 0.1)
        return windowController
    }

    @MainActor
    private func staticTextCount(
        in windowController: SettingsWindowController,
        containing fragment: String
    ) -> Int {
        guard let contentView = windowController.window?.contentView else { return 0 }
        var queue: [NSView] = [contentView]
        var count = 0
        while let view = queue.popLast() {
            if let label = view as? NSTextField, label.stringValue.contains(fragment) {
                count += 1
            }
            queue.append(contentsOf: view.subviews)
        }
        return count
    }

    @MainActor
    private func findButton(
        titled title: String,
        in windowController: SettingsWindowController
    ) -> NSButton? {
        guard let contentView = windowController.window?.contentView else { return nil }
        var queue: [NSView] = [contentView]
        while let view = queue.popLast() {
            if let button = view as? NSButton, button.title == title {
                return button
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    @MainActor
    private func findLaunchAtLoginCheckbox(
        in windowController: SettingsWindowController
    ) -> NSButton? {
        findButton(titled: "Launch at Login", in: windowController)
    }

    @MainActor
    private func findPopUp(in windowController: SettingsWindowController) -> NSPopUpButton? {
        guard let contentView = windowController.window?.contentView else { return nil }
        var queue: [NSView] = [contentView]
        while let view = queue.popLast() {
            if let popUp = view as? NSPopUpButton {
                return popUp
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    @MainActor
    private func selectPane(
        _ windowController: SettingsWindowController,
        _ pane: SettingsWindowController.Pane
    ) throws {
        let toolbar = try XCTUnwrap(windowController.window?.toolbar)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == pane.identifier })
        let action = try XCTUnwrap(item.action)
        NSApp.sendAction(action, to: item.target, from: item)
    }

    @MainActor
    private func waitUntilIdle(_ windowController: SettingsWindowController, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while windowController.isBusy, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(windowController.isBusy, "Setup refresh did not finish in time")
        pumpRunLoop(seconds: 0.1)
    }

    @MainActor
    private func pumpRunLoop(seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    @MainActor
    private func contentSize(of windowController: SettingsWindowController) throws -> NSSize {
        let window = try XCTUnwrap(windowController.window)
        return window.contentRect(forFrameRect: window.frame).size
    }

    @MainActor
    private func windowTopEdge(of windowController: SettingsWindowController) throws -> CGFloat {
        try XCTUnwrap(windowController.window).frame.maxY
    }

    @MainActor
    @discardableResult
    private func snapshot(_ windowController: SettingsWindowController, name: String) throws -> Data {
        let png = try captureWindowImage(windowController)
        let directory = outputDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("\(name).png"))
        return png
    }

    // Offscreen cacheDisplay renders the glass selection capsule as an opaque white block.
    @MainActor
    private func captureWindowImage(_ windowController: SettingsWindowController) throws -> Data {
        let window = try XCTUnwrap(windowController.window)
        XCTAssertTrue(window.isVisible, "The window must stay ordered in for capture")
        window.layoutIfNeeded()
        pumpRunLoop(seconds: 0.1)
        let image = try XCTUnwrap(
            CGWindowListCreateImage(
                .null,
                .optionIncludingWindow,
                CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution]
            ),
            "WindowServer refused the window capture; is a window server session available?"
        )
        let representation = NSBitmapImageRep(cgImage: image)
        return try XCTUnwrap(representation.representation(using: .png, properties: [:]))
    }

    // A window can adopt the app's appearance after the capture.
    @MainActor
    private func applyWindowAppearance(
        named name: NSAppearance.Name,
        to windowController: SettingsWindowController
    ) throws {
        let window = try XCTUnwrap(windowController.window)
        window.appearance = NSAppearance(named: name)
        addTeardownBlock { @MainActor in
            window.appearance = nil
        }
        pumpRunLoop(seconds: 0.05)
        XCTAssertEqual(
            window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]),
            name,
            "Window must resolve the applied appearance before capture"
        )
    }

    /// Sample inside the selected button, clear of the symbol and label.
    @MainActor
    private func selectedCapsuleBrightness(
        in windowController: SettingsWindowController,
        capture: Data
    ) throws -> CGFloat {
        let window = try XCTUnwrap(windowController.window)
        let frameView = try XCTUnwrap(window.contentView?.superview)
        let toolbar = try XCTUnwrap(window.toolbar)
        let selectedID = try XCTUnwrap(toolbar.selectedItemIdentifier)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == selectedID })
        var queue: [NSView] = [frameView]
        var selectedViewer: NSView?
        while let view = queue.popLast() {
            guard !view.isHidden else { continue }
            if view.accessibilityRole() == .button,
               view.accessibilityLabel() == item.label || view.accessibilityTitle() == item.label {
                selectedViewer = view
                break
            }
            queue.append(contentsOf: view.subviews)
        }
        let viewer = try XCTUnwrap(selectedViewer, "No selected toolbar capsule found")
        let probe = viewer.convert(
            NSPoint(x: 8, y: viewer.bounds.height - 20),
            to: frameView
        )
        let representation = try XCTUnwrap(NSBitmapImageRep(data: capture))
        let scale = CGFloat(representation.pixelsWide) / frameView.bounds.width
        let color = try XCTUnwrap(
            representation.colorAt(
                x: Int(probe.x * scale),
                y: Int((frameView.bounds.height - probe.y) * scale)
            )
        )
        let rgb = try XCTUnwrap(color.usingColorSpace(.deviceRGB))
        return rgb.brightnessComponent
    }

    // Sample the bottom inset away from the rounded corners.
    private func backgroundBrightness(ofPNG data: Data) throws -> CGFloat {
        let representation = try XCTUnwrap(NSBitmapImageRep(data: data))
        let color = try XCTUnwrap(
            representation.colorAt(
                x: representation.pixelsWide / 2,
                y: representation.pixelsHigh - 10
            )
        )
        let rgb = try XCTUnwrap(color.usingColorSpace(.deviceRGB))
        return rgb.brightnessComponent
    }

    private func outputDirectory() -> URL {
        if let path = ProcessInfo.processInfo.environment["RENDER_SETTINGS_DIR"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("caffeine-modes-settings-panes", isDirectory: true)
    }
}

private final class RenderStubModeController: ModeControlling {
    private let report: SetupReport
    private let reportDelay: TimeInterval

    init(report: SetupReport, reportDelay: TimeInterval) {
        self.report = report
        self.reportDelay = reportDelay
    }

    func setupReport() -> SetupReport {
        if reportDelay > 0 {
            Thread.sleep(forTimeInterval: reportDelay)
        }
        return report
    }

    func disableTriggers() throws {}
    func runClosedDisplayReadinessTest(authorizingSessionReplacement: Bool) throws {}

    func reconcile() -> ModeSnapshot { fatalError("not used while rendering") }
    func transition(to mode: OperatingMode, replacingActiveSession: Bool) throws -> ModeSnapshot {
        fatalError("not used while rendering")
    }
    func handleScreenUnlocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used while rendering")
    }
    func sleepDisplaysIfLocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used while rendering")
    }
    func retryNightDisplaySleep(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used while rendering")
    }
    func retryTravelLock(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used while rendering")
    }
    func hasActiveSessionForQuit() throws -> Bool { fatalError("not used while rendering") }
    func endActiveSessionForQuit() throws { fatalError("not used while rendering") }
}

private final class SequencedReportModeController: ModeControlling {
    let firstReportStarted = XCTestExpectation(description: "first setup report started")

    private let reports: [SetupReport]
    private let firstReportRelease = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var nextReportIndex = 0
    private var firstReportWasReleased = false

    init(reports: [SetupReport]) {
        precondition(!reports.isEmpty)
        self.reports = reports
    }

    var reportCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return nextReportIndex
    }

    func releaseFirstReport() {
        lock.lock()
        guard !firstReportWasReleased else {
            lock.unlock()
            return
        }
        firstReportWasReleased = true
        lock.unlock()
        firstReportRelease.signal()
    }

    func setupReport() -> SetupReport {
        lock.lock()
        let index = nextReportIndex
        nextReportIndex += 1
        lock.unlock()

        if index == 0 {
            firstReportStarted.fulfill()
            firstReportRelease.wait()
        }
        return reports[min(index, reports.count - 1)]
    }

    func disableTriggers() throws {}
    func runClosedDisplayReadinessTest(authorizingSessionReplacement: Bool) throws {}
    func reconcile() -> ModeSnapshot { fatalError("not used") }
    func transition(to mode: OperatingMode, replacingActiveSession: Bool) throws -> ModeSnapshot {
        fatalError("not used")
    }
    func handleScreenUnlocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used")
    }
    func sleepDisplaysIfLocked(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used")
    }
    func retryNightDisplaySleep(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used")
    }
    func retryTravelLock(expectedOwnershipID: UUID?) throws -> ModeSnapshot {
        fatalError("not used")
    }
    func hasActiveSessionForQuit() throws -> Bool { fatalError("not used") }
    func endActiveSessionForQuit() throws { fatalError("not used") }
}

private final class RenderStubLaunchManager: LaunchAtLoginManaging {
    var isEnabled = false
    func setEnabled(_ enabled: Bool) throws { isEnabled = enabled }
}
