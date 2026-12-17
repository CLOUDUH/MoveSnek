// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import OpenSnekCore
import QuartzCore
import SwiftUI

/// Renders the real UI at 2× with fixed fixtures, following qeq's offscreen capture workflow.
@MainActor enum ScreenshotRenderer {
    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "io.opensnek.screenshots." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw captureError("Could not isolate screenshot preferences") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = ScreenshotFixtures.makeState(defaults: defaults)
        try capture(DesktopScreenshot(app: app), size: DesktopScreenshot.size, name: "desktop", directory: directory)
    }

    static func renderHostActions(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var configuration = HostConfiguration.initial
        let fullScreen = HostAction.fullScreen
        let gestures: [HostGesture: HostAction] = [.click: .missionControl, .up: fullScreen, .down: .showDesktop, .left: .previousDesktop, .right: .nextDesktop]
        for family in HostDeviceFamily.allCases {
            var rules = HostDeviceRules(enabled: true, global: [.middle: .gesture(gestures), .frontSide: .action(fullScreen), .thumbPaddle: .action(.showDesktop)])
            if let next = HostShortcut("Ctrl+Tab"), let previous = HostShortcut("Ctrl+Shift+Tab") {
                rules.applications["com.google.Chrome"] = HostApplicationProfile(name: "Google Chrome", buttons: [.back: .action(.shortcut(next)), .forward: .action(.shortcut(previous)), .middle: .gesture([.click: .mouseButton(.middle)])])
            }
            configuration[family] = rules
        }
        var v3 = configuration[.basiliskV3Pro]
        v3.global = [
            .tiltLeft: .action(.mouseButton(.tiltLeft, speed: 0.5)), .tiltRight: .action(.mouseButton(.tiltRight, speed: 0.2, trigger: .single)), .dpiButton: .action(.missionControl), .back: .gesture(gestures), .thumbPaddle: .action(.mouseButton(.forward)), .frontSide: .action(.mouseButton(.back))
        ]
        if let next = HostShortcut("Ctrl+Tab"), let previous = HostShortcut("Ctrl+Shift+Tab") { v3.applications["com.google.Chrome"] = HostApplicationProfile(name: "Google Chrome", buttons: [.frontSide: .action(.shortcut(next)), .thumbPaddle: .action(.shortcut(previous))]) }
        if let arrow = HostShortcut("Right") { v3.applications["com.microsoft.Excel"] = HostApplicationProfile(name: "Excel", buttons: [.tiltRight: .action(HostAction.shortcut(arrow).withTrigger(.single))]) }
        configuration[.basiliskV3Pro] = v3
        let suite = "io.opensnek.screenshots." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw captureError("Could not isolate screenshot preferences") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try renderHostDevice(defaults: defaults, productID: 0x00EA, configuration: configuration, preview: .init(tab: .performance, name: "device-performance"), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00EA, configuration: configuration, preview: .init(tab: .buttons, name: "device-button-gesture"), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00EA, configuration: configuration, preview: .init(tab: .buttons, name: "device-tilt-app-rule", application: "com.google.Chrome", control: .tiltLeft), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .performance, name: "v3-pro-performance"), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-buttons", control: .back), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-pan", control: .tiltLeft), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-dpi-button", selectsDPIButton: true), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-inherited", application: "com.google.Chrome", control: .back), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-pan-right", control: .tiltRight), directory: directory)
        try renderHostDevice(defaults: defaults, productID: 0x00AB, configuration: configuration, preview: .init(tab: .buttons, name: "v3-pro-tilt-shortcut", application: "com.microsoft.Excel", control: .tiltRight), directory: directory)
        let chooser = HostActionChooser(selection: .action(.passthrough), global: nil, nativeTitle: "Pan Left", supportsGesture: false, choose: { _ in }, record: {})
        try capture(chooser, size: CGSize(width: 484, height: 508), name: "button-action-chooser", directory: directory)
        var overflowing = configuration
        var rules = overflowing[.basiliskV4Hyperspeed]
        for index in 1...27 { rules.applications["example.preview.app\(index)"] = HostApplicationProfile(name: "Preview App \(index)") }
        overflowing[.basiliskV4Hyperspeed] = rules
        try renderHostDevice(defaults: defaults, productID: 0x00EA, configuration: overflowing, preview: .init(tab: .buttons, name: "device-app-icon-overflow"), directory: directory)
        defaults.set(true, forKey: LogitechFunctionKeyRestorer.preferenceKey)
        try capture(LogitechKeyboardDetailView().defaultAppStorage(defaults), size: CGSize(width: 980, height: 660), name: "k780-device", directory: directory)
        try renderMenuDPI(defaults: defaults, directory: directory)
        let settings = Form { BatteryAlertSettings() }.formStyle(.grouped).scrollContentBackground(.hidden).defaultAppStorage(defaults)
        try capture(settings, size: CGSize(width: 480, height: 255), name: "battery-settings", directory: directory)
        let sample = BatteryAlertEntry(id: "mouse", name: "Razer Basilisk V3 Pro", percent: 9, threshold: 10, preview: false)
        try capture(BatteryAlertBanner(entries: [sample], close: {}).padding(12), size: CGSize(width: 374, height: 130), name: "battery-popup", directory: directory)
    }

    private static func renderMenuDPI(defaults: UserDefaults, directory: URL) throws {
        let app = ScreenshotFixtures.makeState(defaults: defaults)
        guard let device = app.deviceStore.selectedDevice, let state = app.deviceStore.state else { throw captureError("Missing menu device") }
        // Simulate an editor with three old defaults and a receiver reporting four stages.
        let pairs = [1600, 2000, 2400, 2800].map { DpiPair(x: $0, y: $0) }
        let live = MouseState(
            device: state.device, connection: state.connection, battery_percent: state.battery_percent, charging: false, dpi: pairs[1], dpi_stages: DpiStages(active_stage: 1, values: nil, pairs: pairs), poll_rate: state.poll_rate, device_mode: state.device_mode, active_onboard_profile: 1,
            onboard_profile_count: 5, led_value: state.led_value, capabilities: state.capabilities)
        app.deviceStore.devices = [device]
        app.deviceStore.state = live
        app.deviceStore.stateByDeviceID = [device.id: live]
        let menu = ServiceMenuBarView(deviceStore: app.deviceStore, editorStore: app.editorStore, runtimeStore: app.runtimeStore).fixedSize(horizontal: false, vertical: true)
        try capture(menu, size: CGSize(width: 320, height: 469), name: "menu-dpi", directory: directory)
    }

    /// Selects the tab and button to show in a device preview.
    private struct DevicePreview {
        let tab: DeviceDetailTab
        let name: String
        var application: String?
        var control: HostControl = .middle
        var selectsDPIButton = false
    }

    private static func renderHostDevice(defaults: UserDefaults, productID: Int, configuration: HostConfiguration, preview: DevicePreview, directory: URL) throws {
        let app = ScreenshotFixtures.makeState(defaults: defaults, productID: productID)
        guard let selected = app.deviceStore.selectedDevice, let state = app.deviceStore.state else { throw captureError("Missing device fixture for \(preview.name)") }
        let view = DeviceDetailView(
            deviceStore: app.deviceStore, editorStore: app.editorStore, selected: selected, state: state, initialTab: preview.tab, previewRules: configuration, previewApplication: preview.application, previewControl: preview.control, previewDPIButton: preview.selectsDPIButton
        ).background(LinearGradient(colors: [Color(hex: 0x0E1218), Color(hex: 0x121D15)], startPoint: .topLeading, endPoint: .bottomTrailing))
        try capture(view, size: CGSize(width: 1040, height: preview.tab == .performance ? 1120 : 800), name: preview.name, directory: directory)
    }

    private static func capture(_ view: some View, size: CGSize, name: String, directory: URL) throws {
        let root = view.frame(width: size.width, height: size.height, alignment: .topLeading).background(Color(hex: 0x10161D)).openSnekFixedAppearance().environment(\.isDocumentationPreview, true).environment(\.controlActiveState, .active)
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -10000, y: 0), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        OpenSnekAppearance.apply(to: window)
        window.contentViewController = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.035))
            host.view.layoutSubtreeIfNeeded()
            host.view.displayIfNeeded()
            CATransaction.flush()
        }
        let size = host.view.bounds.size
        guard size.width > 0, size.height > 100, size.height <= 1400 else { throw captureError("Unexpected \(name) size: \(size)") }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw captureError("Could not allocate \(name) bitmap")
        }
        bitmap.size = size
        ScreenshotControls.prepare(in: host.view)
        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw captureError("Could not encode \(name)") }
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        print("\(name): \(Int(size.width * 2)) × \(Int(size.height * 2)) pixels")
    }

    private static func captureError(_ message: String) -> NSError { NSError(domain: "OpenSnek screenshots", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
