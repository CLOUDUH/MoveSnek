// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import OpenSnekAppSupport
import SwiftUI
import OpenSnekCore

/// Selects one workspace within the current device.
enum DeviceDetailTab: String, CaseIterable {
    case performance = "Performance"
    case buttons = "Buttons"

    var accessibilityID: String { "device-tab-\(rawValue.lowercased())" }
    var symbol: String { self == .performance ? "speedometer" : "computermouse" }
}

/// Renders the device detail view UI.
struct DeviceDetailView: View {
    @Environment(\.isDocumentationPreview) private var isDocumentationPreview
    let deviceStore: DeviceStore
    let editorStore: EditorStore
    let selected: MouseDevice
    let state: MouseState?
    private let isLoading: Bool
    private let previewRules: HostConfiguration?
    private let previewApplication: String?
    private let previewControl: HostControl
    private let previewDPIButton: Bool
    @State private var tab: DeviceDetailTab
    @State private var showsOnboardAssignments = false
    @State private var buttonApplication: String?
    private let cardSpacing: CGFloat = 14
    private let detailTwoColumnMinWidth: CGFloat = 360
    private let twoColumnBreakpointPadding: CGFloat = 100
    private let detailContentMaxWidth: CGFloat = 1400
    private let horizontalPadding: CGFloat = 20
    private let verticalPadding: CGFloat = 18

    private let swatches: [LightingSwatch] = [LightingSwatch(hex: 0xFF0000), LightingSwatch(hex: 0x00FF00), LightingSwatch(hex: 0x0000FF), LightingSwatch(hex: 0xFFFF00), LightingSwatch(hex: 0x00FFFF), LightingSwatch(hex: 0xFF00FF), LightingSwatch(hex: 0xFFFFFF), LightingSwatch(hex: 0xFF8000)]

    init(
        deviceStore: DeviceStore, editorStore: EditorStore, selected: MouseDevice, state: MouseState?, isLoading: Bool = false, initialTab: DeviceDetailTab = .performance, previewRules: HostConfiguration? = nil, previewApplication: String? = nil, previewControl: HostControl = .middle,
        previewDPIButton: Bool = false
    ) {
        self.deviceStore = deviceStore
        self.editorStore = editorStore
        self.selected = selected
        self.state = state
        self.isLoading = isLoading
        self.previewRules = previewRules
        self.previewApplication = previewApplication
        self.previewControl = previewControl
        self.previewDPIButton = previewDPIButton
        _tab = State(initialValue: initialTab)
        _buttonApplication = State(initialValue: previewApplication)
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                deviceHeader(width: detailContentWidth(for: proxy.size.width))
                detailScrollView(width: detailContentWidth(for: proxy.size.width))
            }
        }.background(WindowDragBlocker()).task(id: selected.id) { if !isDocumentationPreview { await deviceStore.refreshConnectionDiagnostics(for: selected) } }
    }

    private var supportsHostActions: Bool { HostConfiguration.supports(selected) }

    private var hasOnboardAssignments: Bool { state?.capabilities.button_remap == true || (state == nil && selected.button_layout?.writableSlots.isEmpty == false) }

    private var hasBasicAssignments: Bool { hasOnboardAssignments && ButtonMappingScope.performance.hasSlots(in: selected) }

    private var hasSideAssignments: Bool { hasOnboardAssignments && ButtonMappingScope.buttons.hasSlots(in: selected) }

    private var showsButtonsTab: Bool { supportsHostActions || hasSideAssignments }

    private func deviceHeader(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let state { DeviceOverviewBar(deviceStore: deviceStore, editorStore: editorStore, selected: selected, state: state) } else { GenericDeviceOverviewBar(deviceStore: deviceStore, selected: selected) }
            if showsButtonsTab { tabBar }
        }.frame(width: width, alignment: .leading).padding(.horizontal, horizontalPadding).padding(.top, verticalPadding).frame(maxWidth: .infinity, alignment: .top).zIndex(10)
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(DeviceDetailTab.allCases, id: \.self) { item in
                Button {
                    tab = item
                } label: {
                    Label(item.rawValue, systemImage: item.symbol).font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(tab == item ? .white : .secondary).padding(.horizontal, 12).padding(.vertical, 7).background(
                        .white.opacity(tab == item ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 6)
                    ).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(tab == item ? .isSelected : []).accessibilityIdentifier(item.accessibilityID)
            }
        }.padding(3).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9)).accessibilityElement(children: .contain).accessibilityLabel("Device sections")
    }

    private func detailScrollView(width: CGFloat) -> some View {
        let isBusy = editorStore.isButtonProfileOperationInFlight || editorStore.isOnboardProfileLoadInFlight
        let statusText = editorStore.buttonProfileOperationStatusText ?? editorStore.onboardProfileLoadStatusText
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) { if tab == .buttons, showsButtonsTab { buttonsContent } else { performanceContent } }.frame(width: width, alignment: .leading).padding(.horizontal, horizontalPadding).padding(.vertical, verticalPadding).frame(maxWidth: .infinity, alignment: .top)
        }.id(tab).accessibilityIdentifier("device-detail-scroll-view").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).loadingScrim(isPresented: isBusy, label: statusText)
    }

    @ViewBuilder private var performanceContent: some View {
        if let state {
            detailColumns(state: state)
        } else if isLoading {
            DeviceConnectionLoadingCard(
                headline: selected.transport == .bluetooth ? "Connecting to \(selected.product_name)" : "Loading \(selected.product_name)",
                subtitle: selected.transport == .bluetooth ? "Establishing the Bluetooth control link and reading your settings." : "Reading device settings and preparing controls.")
        } else {
            DeviceUnavailableContent(deviceStore: deviceStore, selected: selected)
        }
        DiagnosticsFooter(deviceStore: deviceStore, device: selected, state: state)
    }

    @ViewBuilder private var buttonsContent: some View {
        if supportsHostActions {
            HostActionsPage(
                availableDevice: selected, onboardBindings: editorStore.liveButtonBindings, initialConfiguration: previewRules, initialApplication: previewApplication, initialControl: previewDPIButton && dpiButtonEditor == nil ? .dpiButton : previewControl,
                initialDPIButton: previewDPIButton && dpiButtonEditor != nil, dpiButtonEditor: dpiButtonEditor, selectedApplication: $buttonApplication, updateThumbPaddle: { try await deviceStore.environment.backend.updateThumbPaddle($0) }
            ).id("\(selected.id)-\(selected.serial ?? "")-\(state?.active_onboard_profile ?? 0)")
            if hasSideAssignments, buttonApplication == nil {
                DisclosureGroup("Onboard Button Bindings", isExpanded: $showsOnboardAssignments) {
                    if showsOnboardAssignments { ButtonMappingTableCard(deviceStore: deviceStore, editorStore: editorStore, title: "Onboard Button Bindings", scope: .buttons, previewRules: previewRules).padding(.top, 8) }
                }.font(.system(size: 12, weight: .semibold, design: .rounded)).padding(.horizontal, 14).padding(.vertical, 10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).accessibilityIdentifier("device-onboard-bindings")
            }
        } else if hasSideAssignments {
            ButtonMappingTableCard(deviceStore: deviceStore, editorStore: editorStore, title: "Buttons", scope: .buttons)
        }
    }

    private var dpiButtonEditor: ButtonMappingTableCard? {
        guard hasOnboardAssignments, ButtonMappingScope.dpiButton.hasSlots(in: selected) else { return nil }
        return ButtonMappingTableCard(deviceStore: deviceStore, editorStore: editorStore, title: "DPI Button", scope: .dpiButton, fillsHeight: true, previewRules: previewRules)
    }

    private func detailColumns(state: MouseState) -> some View {
        let sections = detailSections(state: state)
        return DetailColumnsLayout(minTwoColumnCardWidth: detailTwoColumnMinWidth, twoColumnBreakpointPadding: twoColumnBreakpointPadding, spacing: cardSpacing) {
            ForEach(sections, id: \.self) { section in detailCard(for: section, state: state, lightingOnly: sections == [.lighting]).layoutValue(key: PreferredDetailColumnLayoutKey.self, value: section.preferredColumn) }
        }
    }

    private func detailSections(state: MouseState) -> [DetailSection] {
        var sections: [DetailSection] = []
        if state.capabilities.dpi_stages { sections.append(.dpiStages) }
        if selected.showsLightingControls, state.capabilities.lighting { sections.append(.lighting) }
        let settings = DeviceSettingsGroup.available(for: selected, state: state)
        if !settings.isEmpty { sections.append(.deviceSettings(settings)) }
        let scrolling = DeviceSettingsGroup.scrolling(for: selected, state: state)
        if hasBasicAssignments || scrolling != nil { sections.append(.basicControls(scrolling)) }
        if editorStore.showsConnectBehaviorCard { sections.append(.onConnect) }
        return sections
    }

    @ViewBuilder private func detailCard(for section: DetailSection, state: MouseState, lightingOnly: Bool) -> some View {
        switch section {
        case .dpiStages: DpiStagesCard(editorStore: editorStore, fillsHeight: true).id(editorStore.selectedOnboardProfileID).id(selected.id)
        case .onConnect: OnConnectBehaviorCard(editorStore: editorStore, fillsHeight: true)
        case .lighting: LightingCard(editorStore: editorStore, selected: selected, swatches: swatches, isLightingOnly: lightingOnly, fillsHeight: true).zIndex(1)
        case .deviceSettings(let groups): DeviceSettingsCard(editorStore: editorStore, device: selected, reportedPollRate: state.poll_rate, groups: groups, fillsHeight: true).id(selected.id)
        case .basicControls(let scrolling):
            if hasBasicAssignments {
                ButtonMappingTableCard(deviceStore: deviceStore, editorStore: editorStore, title: "Mouse Controls", scope: .performance, fillsHeight: true, scrolling: scrolling, previewRules: previewRules)
            } else if let scrolling {
                Card(title: "Mouse Controls", fillsHeight: true) { DeviceSettingsRows(editorStore: editorStore, device: selected, reportedPollRate: nil, groups: [scrolling]) }
            }
        }
    }

    private func detailContentWidth(for availableWidth: CGFloat) -> CGFloat { min(max(availableWidth - (horizontalPadding * 2), 0), detailContentMaxWidth) }

}

/// Defines detail section values.
private enum DetailSection: Hashable {
    case dpiStages
    case onConnect
    case lighting
    case deviceSettings([DeviceSettingsGroup])
    case basicControls(DeviceSettingsGroup?)

    var preferredColumn: Int? {
        switch self {
        case .dpiStages, .deviceSettings: 0
        case .lighting, .basicControls: 1
        case .onConnect: nil
        }
    }
}

/// Identifies a card's preferred column in the performance layout.
private struct PreferredDetailColumnLayoutKey: LayoutValueKey { static let defaultValue: Int? = nil }

/// Stores detail columns layout data.
private struct DetailColumnsLayout: Layout {
    let minTwoColumnCardWidth: CGFloat
    let twoColumnBreakpointPadding: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(for: proposal, subviews: subviews)
        let width = proposal.width ?? frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(for: ProposedViewSize(width: bounds.width, height: proposal.height), subviews: subviews)
        for (index, frame) in frames.enumerated() {
            let placed = CGRect(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY, width: frame.width, height: frame.height)
            subviews[index].place(at: placed.origin, proposal: ProposedViewSize(width: placed.width, height: placed.height))
        }
    }

    private func frames(for proposal: ProposedViewSize, subviews: Subviews) -> [CGRect] {
        let availableWidth = proposal.width ?? 0
        let useTwoColumns = subviews.count > 1 && availableWidth >= ((minTwoColumnCardWidth * 2) + spacing + twoColumnBreakpointPadding)

        if !useTwoColumns { return singleColumnFrames(for: availableWidth, subviews: subviews) }

        return twoColumnFrames(for: availableWidth, subviews: subviews)
    }

    private func singleColumnFrames(for width: CGFloat, subviews: Subviews) -> [CGRect] {
        let resolvedWidth = max(width, 0)
        var y: CGFloat = 0
        var frames: [CGRect] = []

        for subview in subviews {
            let proposedWidth = resolvedWidth
            let size = subview.sizeThatFits(ProposedViewSize(width: proposedWidth, height: nil))
            let x = (resolvedWidth - proposedWidth) / 2
            frames.append(CGRect(x: x, y: y, width: proposedWidth, height: size.height))
            y += size.height + spacing
        }

        return frames
    }

    private func twoColumnFrames(for width: CGFloat, subviews: Subviews) -> [CGRect] {
        let columnWidth = (width - spacing) / 2
        var columnHeights: [CGFloat] = [0, 0]
        var bottomCards: [Int?] = [nil, nil]
        let preferredColumns = Set(subviews.compactMap { $0[PreferredDetailColumnLayoutKey.self] })
        var frames = subviews.enumerated().map { index, subview in
            let preferredColumn = subview[PreferredDetailColumnLayoutKey.self]
            let shorterColumn = columnHeights[0] <= columnHeights[1] ? 0 : 1
            let column = preferredColumns.count == 2 ? preferredColumn ?? shorterColumn : shorterColumn
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let frame = CGRect(x: CGFloat(column) * (columnWidth + spacing), y: columnHeights[column], width: columnWidth, height: size.height)
            columnHeights[column] += size.height + spacing
            bottomCards[column] = index
            return frame
        }
        if let left = bottomCards[0], let right = bottomCards[1] {
            let bottom = max(frames[left].maxY, frames[right].maxY)
            frames[left].size.height = bottom - frames[left].minY
            frames[right].size.height = bottom - frames[right].minY
        }
        return frames
    }
}

/// Stores device overview bar data.
struct DeviceOverviewBar: View {
    @Environment(\.isDocumentationPreview) private var isDocumentationPreview
    let deviceStore: DeviceStore
    let editorStore: EditorStore
    let selected: MouseDevice
    let state: MouseState
    @State private var isProfilePickerPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(selected.product_name).font(.system(size: 32, weight: .black, design: .rounded)).foregroundStyle(.white).accessibilityIdentifier("selected-device-name").accessibilityLabel(selected.product_name)
                    if showsUnsupportedUSBMarker { UnsupportedUSBInlineBanner() }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 8) {
                    if let battery = state.battery_percent {
                        let batteryIcon = BatteryPresentation.icon(percent: battery, charging: deviceStore.selectedDeviceControlsEnabled ? state.charging : nil, thresholdRaw: state.low_battery_threshold_raw)
                        HStack(spacing: 8) {
                            BatteryIconView(icon: batteryIcon)
                            Text("\(battery)%")
                        }.font(.system(size: 24, weight: .black, design: .rounded)).foregroundStyle(batteryIcon.accent == .low ? BatteryPresentation.lowBatteryColor : .white).batteryHoverTooltip(deviceStore.batteryHelp(for: selected, percent: battery, charging: state.charging), yOffset: 34)
                    }
                }
            }.zIndex(1)

            HStack(spacing: 10) {
                Pill(text: state.connection, color: selected.transport == .bluetooth ? Color(hex: 0x66D9FF) : Color(hex: 0xA8F46A)).accessibilityIdentifier("selected-device-connection")
                DeviceStatusBadge(indicator: deviceStore.currentDeviceStatusIndicator, helpText: deviceStore.currentDeviceConnectionTooltip)

                if editorStore.supportsProfilePicker {
                    Spacer(minLength: 12)
                    Text("Profile").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.50))
                    OnboardProfilePillButton(editorStore: editorStore) { isProfilePickerPresented.toggle() }.popover(isPresented: $isProfilePickerPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { ProfilePickerPopover(editorStore: editorStore) }
                }
            }

            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
        }.task(id: selected.id) {
            guard !isDocumentationPreview, editorStore.supportsProfilePicker else { return }
            await editorStore.prepareProfilePickerForDisplay()
        }.onChange(of: selected.id) { _, _ in isProfilePickerPresented = false }.zIndex(6)
    }

    private var showsUnsupportedUSBMarker: Bool { deviceStore.selectedDeviceIsUnsupportedUSB && deviceStore.selectedDeviceID == selected.id }
}

/// Renders the generic device detail view UI.
struct GenericDeviceDetailView: View {
    let deviceStore: DeviceStore
    let selected: MouseDevice

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                GenericDeviceOverviewBar(deviceStore: deviceStore, selected: selected)

                if resolvedProfile == nil {
                    Card(title: "Limited Support") {
                        Text(primaryMessage).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).frame(maxWidth: .infinity, alignment: .leading)

                        Text(secondaryMessage).hintTextStyle().frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            diagnosticRow(label: "Vendor ID", value: String(format: "0x%04X", selected.vendor_id))
                            diagnosticRow(label: "Product ID", value: String(format: "0x%04X", selected.product_id))
                            diagnosticRow(label: "Location ID", value: String(format: "0x%08X", selected.location_id))
                            diagnosticRow(label: "Transport", value: selected.transport.connectionLabel)
                            diagnosticRow(label: "Resolved profile", value: "None")
                        }.padding(.top, 2)
                    }
                }

                DiagnosticsFooter(deviceStore: deviceStore, device: selected, state: nil)
            }.frame(maxWidth: 820, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .top)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(WindowDragBlocker())
    }

    private var resolvedProfile: DeviceProfile? { DeviceProfiles.resolve(vendorID: selected.vendor_id, productID: selected.product_id, transport: selected.transport) }

    private var primaryMessage: String { "This device is not fully supported yet." }

    private var secondaryMessage: String { "OpenSnek will show the controls it can verify safely. Use Diagnostics in bug reports so unsupported devices are easier to map." }

    @ViewBuilder private func diagnosticRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.68)).frame(width: 110, alignment: .leading)
            Text(value).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.82)).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Provides status and transport details while hardware telemetry is unavailable.
private struct DeviceUnavailableContent: View {
    let deviceStore: DeviceStore
    let selected: MouseDevice

    private var receiverWaitingForMouse: Bool { deviceStore.usbControlAvailabilityByDeviceID[selected.id] == .receiverPresentMouseUnavailable }

    var body: some View {
        Card(title: deviceStore.currentDeviceStatusIndicator.label) {
            Text(deviceStore.selectedDeviceInteractionMessage ?? "Live telemetry is unavailable for this device right now.").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).frame(maxWidth: .infinity, alignment: .leading)
            if receiverWaitingForMouse { DisclosureGroup("Connection details") { connectionLines.padding(.top, 8) }.id(selected.id) } else { connectionLines }
        }
    }

    private var connectionLines: some View {
        VStack(alignment: .leading, spacing: 6) { ForEach(deviceStore.diagnosticsConnectionLines(for: selected), id: \.self) { line in Text(line).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.78)) } }.padding(.top, 2)
    }
}

/// Renders the device connection loading card UI.
private struct DeviceConnectionLoadingCard: View {
    let headline: String
    let subtitle: String

    var body: some View { DeviceConnectionLoadingContent(headline: headline, subtitle: subtitle).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 42).background(DeviceConnectionLoadingBackground()) }
}

/// Renders the device connection loading content UI.
private struct DeviceConnectionLoadingContent: View {
    let headline: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 18) {
            ProgressView().controlSize(.large).tint(.white.opacity(0.92))

            VStack(spacing: 8) {
                Text(headline).font(.system(size: 24, weight: .black, design: .rounded)).foregroundStyle(.white)

                Text(subtitle).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
        }
    }
}

/// Stores device connection loading background data.
private struct DeviceConnectionLoadingBackground: View { var body: some View { RoundedRectangle(cornerRadius: 28).fill(Color.white.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.white.opacity(0.10), lineWidth: 1)) } }

/// Stores generic device overview bar data.
struct GenericDeviceOverviewBar: View {
    let deviceStore: DeviceStore
    let selected: MouseDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(selected.product_name).font(.system(size: 32, weight: .black, design: .rounded)).foregroundStyle(.white)
                    if showsUnsupportedUSBMarker { UnsupportedUSBInlineBanner() }
                }

                Spacer()
            }

            HStack(spacing: 10) {
                Pill(text: selected.connectionLabel, color: selected.transport == .bluetooth ? Color(hex: 0x66D9FF) : Color(hex: 0xA8F46A))
                DeviceStatusBadge(indicator: deviceStore.currentDeviceStatusIndicator, helpText: deviceStore.currentDeviceConnectionTooltip)
            }

            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
        }.zIndex(6)
    }

    private var showsUnsupportedUSBMarker: Bool { deviceStore.selectedDeviceIsUnsupportedUSB && deviceStore.selectedDeviceID == selected.id }
}

/// Stores unsupported USB inline banner data.
private struct UnsupportedUSBInlineBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("⚠️").font(.system(size: 12))
            Text("Unsupported USB device. Only verified controls are shown.").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.88)).lineLimit(2)
        }.padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(Color(hex: 0xFF9F0A).opacity(0.18)).overlay(Capsule().stroke(Color(hex: 0xFF9F0A).opacity(0.42), lineWidth: 1))).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Renders the diagnostics footer UI.
struct DiagnosticsFooter: View {
    let deviceStore: DeviceStore
    let device: MouseDevice
    let state: MouseState?

    var body: some View {
        HStack {
            Spacer()
            DeviceDiagnosticsButton(deviceStore: deviceStore, device: device, state: state)
            Spacer()
        }.frame(maxWidth: .infinity).padding(.top, 2)
    }
}

/// Stores device status badge data.
struct DeviceStatusBadge: View {
    let indicator: DeviceStatusIndicator
    var helpText: String?

    var body: some View {
        DeviceStatusBadgeContent(indicator: indicator).padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(Color.white.opacity(0.06)).overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))).contentShape(Capsule()).hoverTooltip(
            helpText, xOffset: 6, yOffset: 34, maxWidth: 360
        ).accessibilityElement(children: .combine).accessibilityLabel(indicator.label).accessibilityIdentifier("device-status-badge")
    }
}

/// Renders the device status badge content UI.
private struct DeviceStatusBadgeContent: View {
    let indicator: DeviceStatusIndicator

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(indicator.color).frame(width: 9, height: 9).shadow(color: indicator.color.opacity(0.45), radius: 6, y: 0)

            Text(indicator.label).font(.system(size: 11, weight: .black, design: .rounded)).foregroundStyle(.white.opacity(0.82)).accessibilityIdentifier("device-status-label").accessibilityLabel(indicator.label)
        }
    }
}

/// Renders the device diagnostics button UI.
struct DeviceDiagnosticsButton: View {
    let deviceStore: DeviceStore
    let device: MouseDevice
    let state: MouseState?
    @State private var showsDiagnostics = false

    var body: some View {
        Button {
            showsDiagnostics = true
        } label: {
            Label("Diagnostics", systemImage: "doc.text.magnifyingglass").font(.system(size: 11, weight: .black, design: .rounded))
        }.buttonStyle(.bordered).controlSize(.small).tint(.white.opacity(0.2)).sheet(isPresented: $showsDiagnostics) { DeviceDiagnosticsSheet(deviceStore: deviceStore, device: device, state: state) }
    }
}

/// Renders the device diagnostics sheet UI.
struct DeviceDiagnosticsSheet: View {
    let deviceStore: DeviceStore
    let device: MouseDevice
    let state: MouseState?
    @Environment(\.dismiss) private var dismiss

    private var diagnosticsText: String { deviceStore.diagnosticsDump(for: device, state: state) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DeviceDiagnosticsSheetHeader(deviceName: device.product_name, copy: copyDiagnostics, done: { dismiss() })

            Text("Use this dump in bug reports when a device is unsupported, partially supported, or behaving unexpectedly.").hintTextStyle()

            DeviceDiagnosticsConnectionPanel(lines: deviceStore.diagnosticsConnectionLines(for: device))

            DeviceDiagnosticsTextPanel(text: diagnosticsText)
        }.padding(18).frame(minWidth: 760, minHeight: 540, alignment: .topLeading).task(id: device.id) { await deviceStore.refreshConnectionDiagnostics(for: device) }
    }

    private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticsText, forType: .string)
    }
}

/// Renders the device diagnostics sheet header UI.
private struct DeviceDiagnosticsSheetHeader: View {
    let deviceName: String
    let copy: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Device Diagnostics").font(.system(size: 21, weight: .black, design: .rounded))
                Text(deviceName).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
            }

            Spacer()

            Button("Copy", action: copy).buttonStyle(.borderedProminent)

            Button("Done", action: done).buttonStyle(.bordered)
        }
    }
}

/// Renders the device diagnostics connection panel UI.
private struct DeviceDiagnosticsConnectionPanel: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connection Paths").font(.system(size: 12, weight: .black, design: .rounded))
            ForEach(lines, id: \.self) { line in connectionLine(line) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panelBackground)
    }

    private func connectionLine(_ line: String) -> some View { Text(line).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.secondary) }

    private var panelBackground: some View { RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1)) }
}

/// Renders the device diagnostics text panel UI.
private struct DeviceDiagnosticsTextPanel: View {
    let text: String

    var body: some View {
        ScrollView { Text(text).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(12) }.background(
            RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.05)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1)))
    }
}
