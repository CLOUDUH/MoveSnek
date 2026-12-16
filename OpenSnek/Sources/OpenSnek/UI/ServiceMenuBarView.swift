// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import OpenSnekCore
import SwiftUI

/// Stores battery icon presentation data.
struct BatteryIconPresentation: Equatable {
    /// Defines accent values.
    enum Accent: Equatable {
        case normal
        case low
    }

    let percent: Int
    let isCharging: Bool
    let accent: Accent

    var tier: Int { ((percent + 12) / 25) * 25 }
    var animatesCharging: Bool { isCharging && percent < 100 }
    var symbolName: String { isCharging && percent == 100 ? "battery.100percent.bolt" : "battery.\(tier)percent" }
}

/// Renders only the charging symbol on a periodic timeline. The percentage label always shows telemetry.
struct BatteryIconView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: BatteryIconPresentation

    var body: some View { if icon.animatesCharging && !reduceMotion { ChargingBatteryIcon().accessibilityLabel("Charging") } else { Image(systemName: icon.symbolName).accessibilityLabel(icon.isCharging ? "Charging" : "Battery") } }
}

/// Starts a new empty-to-full cycle each time charging becomes visible.
private struct ChargingBatteryIcon: View {
    @State private var start = Date()

    var body: some View { TimelineView(.periodic(from: start, by: BatteryPresentation.frameInterval)) { context in Image(systemName: BatteryPresentation.chargingSymbol(elapsed: context.date.timeIntervalSince(start))) } }
}

/// Defines battery presentation values.
enum BatteryPresentation {
    static let lowBatteryNSColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.39, alpha: 1.0)
    static let lowBatteryColor = Color(nsColor: lowBatteryNSColor)
    static let frameInterval: TimeInterval = 0.5

    static func chargingSymbol(elapsed: TimeInterval) -> String {
        let frame = Int(max(0, elapsed) / frameInterval) % 5
        return "battery.\(frame * 25)percent"
    }

    static func icon(percent: Int, charging: Bool?, thresholdRaw: Int? = nil) -> BatteryIconPresentation {
        let clamped = max(0, min(100, percent))
        let isLow = isLowBattery(percent: clamped, charging: charging, thresholdRaw: thresholdRaw)
        return BatteryIconPresentation(percent: clamped, isCharging: charging == true, accent: isLow ? .low : .normal)
    }

    static func isLowBattery(percent: Int, charging: Bool?, thresholdRaw: Int?) -> Bool {
        guard charging != true, let thresholdPercent = approximateThresholdPercent(raw: thresholdRaw) else { return false }
        return max(0, min(100, percent)) <= thresholdPercent
    }

    static func approximateThresholdPercent(raw: Int?) -> Int? {
        guard let raw else { return nil }
        let clamped = max(0x0C, min(0x3F, raw))
        let ratio = Double(clamped - 0x0C) / Double(0x3F - 0x0C)
        return Int(round(5.0 + (ratio * 20.0)))
    }
}

/// Defines service menu bar presentation values.
enum ServiceMenuBarPresentation {
    /// Defines compact DPI control mode values.
    enum CompactDpiControlMode: Equatable {
        case scalar(Int)
        case split(DpiPair)
    }

    static func batteryIcon(percent: Int, charging: Bool?, thresholdRaw: Int? = nil) -> BatteryIconPresentation { BatteryPresentation.icon(percent: percent, charging: charging, thresholdRaw: thresholdRaw) }

    static func statusGlyphBatteryIcon(state: MouseState?) -> BatteryIconPresentation? {
        guard let state, let percent = state.battery_percent else { return nil }
        let icon = batteryIcon(percent: percent, charging: state.charging, thresholdRaw: state.low_battery_threshold_raw)
        return icon.accent == .low ? icon : nil
    }

    static func compactDpiText(for dpi: Int?) -> String? {
        guard let dpi, dpi > 0 else { return nil }
        guard dpi >= 1000, dpi.isMultiple(of: 100) else { return String(dpi) }
        if dpi.isMultiple(of: 1000) { return "\(dpi / 1000)k" }
        return "\(dpi / 1000).\(dpi % 1000 / 100)k"
    }

    static func compactDpiControlMode(for pair: DpiPair, supportsIndependentXYDPI: Bool) -> CompactDpiControlMode {
        guard supportsIndependentXYDPI, pair.x != pair.y else { return .scalar(pair.x) }
        return .split(pair)
    }
}

/// Renders the service menu bar view UI.
struct ServiceMenuBarView: View {
    @Environment(\.isDocumentationPreview) private var isDocumentationPreview
    @State private var sliderDraft: DpiPair?
    @State private var editingStages: MenuDPIStages?
    @State private var savingAdjustment = false
    private static let detailColor = Color(hex: 0xD5DCE4)
    private static let menuActionRowHeight: CGFloat = 34

    let deviceStore: DeviceStore
    let editorStore: EditorStore
    let runtimeStore: RuntimeStore
    var dismissMenu: () -> Void = {}

    private var showsDeviceControls: Bool { deviceStore.selectedDevice != nil && deviceStore.state != nil && deviceStore.selectedDeviceSupportsDPIControls }

    private var controlsEnabled: Bool { deviceStore.selectedDeviceControlsEnabled }

    private var showsDevicePicker: Bool { deviceStore.devices.count > 1 }

    /// Renders menu message text that wraps to multiple lines instead of truncating inside the panel.
    private func menuMessage(_ message: String, weight: Font.Weight = .medium) -> some View { Text(message).font(.system(size: 11, weight: weight, design: .rounded)).foregroundStyle(Self.detailColor).fixedSize(horizontal: false, vertical: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            statusRow.zIndex(1)
            if showsDeviceControls {
                VStack(alignment: .leading, spacing: 10) {
                    if !controlsEnabled, let message = deviceStore.selectedDeviceInteractionMessage { menuMessage(message, weight: .bold) }

                    VStack(alignment: .leading, spacing: 14) {
                        if let stages = editorStore.menuDPIStages {
                            stagePicker(stages)
                            if let pair = stages.activePair, let index = stages.active { dpiSlider(stages, index: index, pair: pair).disabled(deviceStore.isApplying || savingAdjustment) } else { currentDPI }
                        } else {
                            currentDPI
                            menuMessage("DPI presets unavailable. Open OpenSnek to check this device.")
                        }
                    }.disabled(!controlsEnabled).opacity(controlsEnabled ? 1.0 : 0.45)

                    if let message = runtimeStore.compactStatusMessage { menuMessage(message, weight: .bold) }
                }
            } else if let message = deviceStore.selectedDeviceInteractionMessage {
                menuMessage(message)
            } else if deviceStore.selectedDeviceIsLightingOnly {
                VStack(alignment: .leading, spacing: 10) {
                    menuMessage("This device has lighting controls only. Open OpenSnek to edit its lighting.")
                    if let message = runtimeStore.compactStatusMessage { menuMessage(message, weight: .bold) }
                }
            } else {
                menuMessage("Connect a device with adjustable DPI to use these controls.")
            }
            Divider()
            actionRow("Show OpenSnek", systemImage: "rectangle.on.rectangle") {
                dismissMenu()
                runtimeStore.openFullAppFromService()
            }
            actionRow("Settings…", systemImage: "gearshape") {
                dismissMenu()
                runtimeStore.openSettingsFromService()
            }
            toggleRow("Start at login", systemImage: "checkmark.circle", isOn: Binding(get: { runtimeStore.launchAtStartupEnabled }, set: { runtimeStore.setLaunchAtStartupEnabled($0) }))
            actionRow("Hide Menu Bar Icon", systemImage: "eye.slash") { runtimeStore.setMenuBarIconVisible(false) }.help("Show it again in OpenSnek → Settings → General.")
            actionRow("Quit", systemImage: "power") { runtimeStore.terminateServiceProcess() }
        }.padding(16).frame(width: 320).background(Color(hex: 0x202830)).task(id: deviceStore.selectedDeviceID) {
            guard !isDocumentationPreview else { return }
            await refreshCompactMenuDiagnostics()
        }.onAppear {
            guard !isDocumentationPreview else { return }
            runtimeStore.setCompactMenuPresented(true)
        }.onChange(of: editorStore.menuDPIStages) { _, _ in cancelSliderEdit() }.onDisappear {
            cancelSliderEdit()
            if !isDocumentationPreview { runtimeStore.setCompactMenuPresented(false) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: showsDevicePicker ? 8 : 3) {
            if showsDevicePicker {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Device").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(Self.detailColor)
                    Menu {
                        ForEach(deviceStore.devices) { device in
                            Button {
                                deviceStore.selectDevice(device.id)
                            } label: {
                                if device.id == deviceStore.selectedDeviceID { Label(devicePickerTitle(for: device), systemImage: "checkmark") } else { Text(devicePickerTitle(for: device)) }
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(selectedDevicePickerTitle).lineLimit(1).minimumScaleFactor(0.8)

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .black)).foregroundStyle(Self.detailColor)
                        }.font(.system(size: 15, weight: .black, design: .rounded)).padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).background(
                            RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        ).contentShape(RoundedRectangle(cornerRadius: 10))
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(deviceStore.selectedDevice?.product_name ?? "No device connected").font(.system(size: 15, weight: .black, design: .rounded))
            }
            Text(deviceStore.selectedDevice?.connectionLabel ?? "Waiting for a supported device").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(Self.detailColor)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            Label(deviceStore.currentDeviceStatusIndicator.label, systemImage: "circle.fill").foregroundStyle(deviceStore.currentDeviceStatusIndicator.color).font(.system(size: 11, weight: .bold, design: .rounded)).help(deviceStore.currentDeviceStatusTooltip ?? "")

            Spacer()

            if let battery = deviceStore.state?.battery_percent {
                let batteryIcon = ServiceMenuBarPresentation.batteryIcon(percent: battery, charging: controlsEnabled ? deviceStore.state?.charging : nil, thresholdRaw: deviceStore.state?.low_battery_threshold_raw)
                HStack(spacing: 4) {
                    BatteryIconView(icon: batteryIcon)
                    Text("\(battery)%")
                }.font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(batteryIcon.accent == .low ? BatteryPresentation.lowBatteryColor : Self.detailColor).batteryHoverTooltip(
                    deviceStore.batteryHelp(for: deviceStore.selectedDevice, percent: battery, charging: deviceStore.state?.charging), yOffset: 20)
            }
        }
    }

    @ViewBuilder private var currentDPI: some View { if let pair = deviceStore.state?.dpi, pair.x > 0 { menuMessage("Current DPI  \(stageDisplayText(pair))", weight: .bold) } }

    private func stagePicker(_ stages: MenuDPIStages) -> some View {
        HStack(spacing: 8) {
            ForEach(stages.pairs.indices, id: \.self) { index in
                CompactStagePickerButton(title: stageDisplayText(stages.pairs[index]), isSelected: stages.active == index) {
                    guard stages.active != index || deviceStore.isApplying else { return }
                    editorStore.selectMenuDPIStage(index, from: stages)
                }
            }
        }.disabled(editingStages != nil || savingAdjustment)
    }

    private var selectedDevicePickerTitle: String {
        guard let selected = deviceStore.selectedDevice else { return "No device connected" }
        return devicePickerTitle(for: selected)
    }

    private func devicePickerTitle(for device: MouseDevice) -> String { "\(device.product_name) (\(device.transport.shortLabel))" }

    private func dpiSlider(_ stages: MenuDPIStages, index: Int, pair: DpiPair) -> some View {
        let value = editingStages == stages ? (sliderDraft ?? pair) : pair
        let mode = ServiceMenuBarPresentation.compactDpiControlMode(for: pair, supportsIndependentXYDPI: editorStore.selectedDeviceSupportsIndependentXYDPI)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Stage \(index + 1) DPI").font(.system(size: 12, weight: .bold, design: .rounded))
                Spacer()
                Text(stageDisplayText(value)).font(.system(size: 12, weight: .black, design: .monospaced)).foregroundStyle(Self.detailColor)
            }
            switch mode {
            case .scalar: compactDpiSlider(stages, pair: value)
            case .split:
                compactDpiSlider(stages, pair: value, axis: "X")
                compactDpiSlider(stages, pair: value, axis: "Y")
            }
        }
    }

    private func compactDpiSlider(_ stages: MenuDPIStages, pair: DpiPair, axis: String? = nil) -> some View {
        let profileID = editorStore.selectedDeviceProfileID
        let value = axis == "Y" ? pair.y : pair.x
        return VStack(alignment: .leading, spacing: 3) {
            if let axis { menuMessage("\(axis)  \(value)", weight: .bold) }
            Slider(
                value: Binding(
                    get: { DeviceProfiles.dpiSliderPosition(for: value, profileID: profileID) },
                    set: { position in
                        guard stages == editorStore.menuDPIStages, !savingAdjustment else { return }
                        let dpi = DeviceProfiles.dpi(forSliderPosition: position, profileID: profileID)
                        let updated = DpiPair(x: axis == "Y" ? pair.x : dpi, y: axis == "X" ? pair.y : dpi)
                        if editingStages == stages { sliderDraft = updated } else { commitSliderEdit(updated, from: stages) }
                    }), in: 0...1,
                onEditingChanged: { editing in
                    if editing {
                        editingStages = stages
                    } else {
                        if let sliderDraft, editingStages == stages { commitSliderEdit(sliderDraft, from: stages) }
                        cancelSliderEdit()
                    }
                })
            DpiSliderScaleMarkers(profileID: profileID, markerColor: Self.detailColor, compact: true)
        }
    }

    private func cancelSliderEdit() {
        sliderDraft = nil
        editingStages = nil
    }

    private func commitSliderEdit(_ value: DpiPair, from stages: MenuDPIStages) {
        guard !savingAdjustment else { return }
        savingAdjustment = true
        Task {
            defer { savingAdjustment = false }
            await editorStore.adjustMenuDPI(value, from: stages)
        }
    }

    private func stageDisplayText(_ pair: DpiPair) -> String {
        if editorStore.selectedDeviceSupportsIndependentXYDPI, pair.x != pair.y { return "\(pair.x)/\(pair.y)" }
        return "\(pair.x)"
    }

    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.detailColor)
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded))
                Spacer()
            }.padding(.horizontal, 10).frame(height: Self.menuActionRowHeight).frame(maxWidth: .infinity, alignment: .leading).background(
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
            ).contentShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }

    private func toggleRow(_ title: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.detailColor)
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded))
                Spacer()
            }
        }.toggleStyle(.switch).padding(.horizontal, 10).frame(height: Self.menuActionRowHeight).frame(maxWidth: .infinity, alignment: .leading).background(
            RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1)))
    }

    private func refreshCompactMenuDiagnostics() async {
        guard !isDocumentationPreview, !Task.isCancelled else { return }
        // Reopening the compact menu should not tear down the shared HID discovery
        // manager; that can interrupt a passive stream when polling is disabled.
        await runtimeStore.refreshHIDAccessStatus(forceRefresh: false)
        guard !Task.isCancelled, let device = deviceStore.selectedDevice else { return }
        await deviceStore.refreshConnectionDiagnostics(for: device)
    }
}

/// Renders the compact stage picker button UI.
private struct CompactStagePickerButton: View {
    @Environment(\.isDocumentationPreview) private var isDocumentationPreview
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // cacheDisplay leaves vertical fragments beside the capsule's curved
            // border. Flatten this SwiftUI-only label before offscreen capture.
            if isDocumentationPreview { stageLabel.drawingGroup() } else { stageLabel }
        }.buttonStyle(.plain).accessibilityLabel("\(title) DPI").accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var stageLabel: some View {
        Text(title).font(.system(size: 11, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(isSelected ? Color.accentColor : .primary).frame(maxWidth: .infinity, minHeight: 34).background(stageBackground).overlay(stageBorder).contentShape(Capsule())
    }

    private var stageBackground: some View { Capsule().fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)) }

    private var stageBorder: some View { Capsule().stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: 1) }
}
