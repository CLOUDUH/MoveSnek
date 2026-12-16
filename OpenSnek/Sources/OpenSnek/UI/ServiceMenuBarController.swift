// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import Observation
import SwiftUI

/// Only the service owns a status item. Removing it also frees its space on the menu bar.
/// The service, its HID subscriptions and the editor all have independent lifetimes.
@MainActor final class ServiceMenuBarController: NSObject, NSPopoverDelegate {
    private let deviceStore: DeviceStore
    private let editorStore: EditorStore
    private let runtimeStore: RuntimeStore
    private(set) var item: NSStatusItem?
    private(set) var popover: NSPopover?
    private var lastLabel: StatusLabel?
    private var fallbackAnchor: NSPanel?

    /// Avoid repainting the status item for unrelated telemetry updates.
    private struct StatusLabel: Equatable {
        let connected: Bool
        let transientDPI: Int?
        let lowBatterySymbol: String?
        let help: String
        let battery: String
    }

    init(deviceStore: DeviceStore, editorStore: EditorStore, runtimeStore: RuntimeStore) {
        self.deviceStore = deviceStore
        self.editorStore = editorStore
        self.runtimeStore = runtimeStore
    }

    func start() {
        guard runtimeStore.isServiceProcess else { return }
        observeLabel()
    }

    private func observeLabel() {
        // When hidden, only observe the visibility preference. No polling or extra HID reads.
        let label = withObservationTracking {
            runtimeStore.menuBarIconVisible ? makeLabel() : nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLabel() }
        }
        guard let label else {
            closeMenu()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            lastLabel = nil
            return
        }
        guard lastLabel != label else { return }
        if item == nil {
            let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            created.button?.target = self
            created.button?.action = #selector(toggleMenu)
            created.isVisible = true
            item = created
        }
        guard let button = item?.button else { return }
        lastLabel = label
        button.appearsDisabled = !label.connected
        button.toolTip = label.help
        button.setAccessibilityLabel(label.help)
        button.setAccessibilityValue(label.battery)
        if let dpi = label.transientDPI {
            button.image = OpenSnekBranding.menuBarDpiBadge(dpi: dpi)
        } else if let symbol = label.lowBatterySymbol {
            button.image = OpenSnekBranding.menuBarSymbolIcon(symbolName: symbol, color: BatteryPresentation.lowBatteryNSColor)
        } else {
            button.image = OpenSnekBranding.menuIcon ?? NSImage(systemSymbolName: "computermouse", accessibilityDescription: "OpenSnek")
        }
    }

    private func makeLabel() -> StatusLabel {
        let device = deviceStore.selectedDevice
        let state = deviceStore.state
        let dpi = state?.dpi.flatMap { $0.x > 0 ? $0.x : nil } ?? editorStore.menuDPIStages?.activePair?.x
        var help = device?.product_name ?? "OpenSnek"
        if let dpi { help += ", \(dpi) DPI" }
        if let percent = state?.battery_percent, let batteryHelp = deviceStore.batteryHelp(for: device, percent: percent, charging: state?.charging) { help += "\n\(percent)% · \(batteryHelp)" }
        return StatusLabel(connected: device != nil, transientDPI: runtimeStore.statusItemTransientDpi, lowBatterySymbol: ServiceMenuBarPresentation.statusGlyphBatteryIcon(state: state)?.symbolName, help: help, battery: state?.battery_percent.map { "Battery \($0)%" } ?? "")
    }

    @objc private func toggleMenu() {
        guard let button = item?.button, runtimeStore.menuBarIconVisible else { return }
        if popover != nil {
            closeMenu()
            return
        }
        let view = ServiceMenuBarView(deviceStore: deviceStore, editorStore: editorStore, runtimeStore: runtimeStore, dismissMenu: { [weak self] in self?.closeMenu() })
        let host = NSHostingController(rootView: view.openSnekFixedAppearance().fixedSize(horizontal: false, vertical: true))
        host.sizingOptions = [.preferredContentSize]
        let panel = NSPopover()
        panel.delegate = self
        panel.animates = false
        panel.behavior = .transient
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentViewController = host
        panel.contentSize = host.view.fittingSize
        popover = panel
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if !panel.isShown { showAtMenuBar(panel) }
        if !panel.isShown { releasePopover() }
    }

    // A system-hosted status button can have a zero-height window, particularly
    // when opened via accessibility. Give AppKit a valid anchor on that display.
    private func showAtMenuBar(_ panel: NSPopover) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let y = screen.frame.maxY - NSStatusBar.system.thickness
        let x = min(max(pointer.x, screen.frame.minX + 2), screen.frame.maxX - 2)
        let anchor = NSPanel(contentRect: NSRect(x: x - 1, y: y, width: 2, height: 2), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.isOpaque = false
        anchor.backgroundColor = .clear
        anchor.hasShadow = false
        anchor.ignoresMouseEvents = true
        anchor.level = .statusBar
        anchor.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        guard let view = anchor.contentView else { return }
        fallbackAnchor = anchor
        anchor.orderFrontRegardless()
        panel.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    private func closeMenu() { popover?.close() }

    func popoverDidClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === popover else { return }
        releasePopover()
    }

    private func releasePopover() {
        popover = nil
        fallbackAnchor?.orderOut(nil)
        fallbackAnchor = nil
        runtimeStore.setCompactMenuPresented(false)
    }
}
