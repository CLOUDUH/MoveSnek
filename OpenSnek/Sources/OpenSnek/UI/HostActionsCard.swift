// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
@preconcurrency import ApplicationServices
import Combine
import OpenSnekCore
import SwiftUI
import UniformTypeIdentifiers

/// Edits global and foreground-application rules in one mouse workspace.
struct HostActionsPage: View {
    let availableDevice: MouseDevice?
    private let isPreview: Bool
    private let selectedApplication: Binding<String?>?
    private let updateThumbPaddle: ((HostThumbPaddleBinding.Request) async throws -> HostThumbPaddleBinding.Status)?
    private let dpiButtonEditor: ButtonMappingTableCard?

    @State private var rules: HostDeviceRules
    @State private var selectedControl: HostControl
    @State private var isDPIButtonSelected: Bool
    @State private var localApplication: String?
    @State private var applicationIcons: [String: NSImage] = [:]
    @State private var lookedUpApplicationIDs: Set<String> = []
    @State private var isChoosingFile = false
    @State private var applicationToRemove: String?
    @State private var isConfirmingRemoval = false
    @State private var errorMessage: String?
    @State private var canModifyEvents = true
    @State private var canMonitorInput = true
    @State private var reservationStatus: HostThumbPaddleBinding.Status?
    @State private var reservationReadError: String?
    @State private var reservationInFlight = false
    @State private var waitingForPress = false
    @State private var confirmingRestore = false
    @State private var setupTask: Task<Void, Never>?
    @State private var gestureDraft: [HostGesture: HostAction]?

    init(
        availableDevice: MouseDevice?, initialConfiguration: HostConfiguration? = nil, initialApplication: String? = nil, initialControl: HostControl = .middle, initialDPIButton: Bool = false, dpiButtonEditor: ButtonMappingTableCard? = nil, selectedApplication: Binding<String?>? = nil,
        updateThumbPaddle: ((HostThumbPaddleBinding.Request) async throws -> HostThumbPaddleBinding.Status)? = nil
    ) {
        self.availableDevice = availableDevice
        self.selectedApplication = selectedApplication
        self.updateThumbPaddle = updateThumbPaddle
        self.dpiButtonEditor = dpiButtonEditor
        isPreview = initialConfiguration != nil
        let family = availableDevice.flatMap(HostConfiguration.family(for:)) ?? .basiliskV4Hyperspeed
        _rules = State(initialValue: (initialConfiguration ?? .initial)[family])
        let controls = Self.controls(for: availableDevice)
        _selectedControl = State(initialValue: controls.contains(initialControl) ? initialControl : controls.first ?? initialControl)
        _isDPIButtonSelected = State(initialValue: initialDPIButton)
        _localApplication = State(initialValue: initialApplication)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            scopeCard.disabled(reservationInFlight)
            ViewThatFits(in: .horizontal) {
                EqualHeightButtonCards(spacing: 14, listWidth: 220) {
                    buttonsCard.disabled(reservationInFlight)
                    editorCard
                }.frame(minWidth: 584)
                VStack(spacing: 14) {
                    buttonsCard.disabled(reservationInFlight)
                    editorCard
                }
            }
        }.onDisappear { setupTask?.cancel() }.onChange(of: applicationID) { _, _ in
            gestureDraft = nil
            isDPIButtonSelected = false
        }.onChange(of: selectedControl) { _, _ in
            reservationStatus = nil
            gestureDraft = nil
            errorMessage = nil
        }.accessibilityIdentifier("host-actions-page").onAppear(perform: refresh).onReceive(NotificationCenter.default.publisher(for: HostConfiguration.didChangeNotification)) { _ in reloadRules() }.onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification), perform: refreshAfterActivation
        ).task(id: selectedControl) { await readReservation() }.fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.applicationBundle], onCompletion: readSelection).confirmationDialog(
            "Remove app rules?", isPresented: $isConfirmingRemoval, titleVisibility: .visible, presenting: applicationToRemove
        ) { identifier in
            Button("Remove App", role: .destructive) { removeApplication(identifier) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The app will use the global rules.")
        }.confirmationDialog("Restore \(label(selectedControl))?", isPresented: $confirmingRestore, titleVisibility: .visible) {
            if let mapping, let device = availableDevice { Button("Restore Device Binding", role: .destructive) { Task { await restore(mapping, device: device) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores the original hardware action and clears only this button’s global and app rules for this mouse model.")
        }
    }

    private var family: HostDeviceFamily { availableDevice.flatMap(HostConfiguration.family(for:)) ?? .basiliskV4Hyperspeed }

    private var controls: [HostControl] { Self.controls(for: availableDevice) }

    private static func controls(for device: MouseDevice?) -> [HostControl] {
        let available = (device.map(HostControl.supportedControls(for:)) ?? HostControl.allCases).filter { !$0.isPrimaryClick }
        guard let device, HostConfiguration.family(for: device) == .basiliskV3Pro else { return available }
        return [.middle, .tiltLeft, .tiltRight, .back, .thumbPaddle, .frontSide, .dpiButton].filter { available.contains($0) }
    }

    private var applicationID: String? {
        get { (selectedApplication ?? $localApplication).wrappedValue }
        nonmutating set { (selectedApplication ?? $localApplication).wrappedValue = newValue }
    }

    private var ownBinding: HostButtonBinding? { binding(for: selectedControl) }

    private var inheritedBinding: HostButtonBinding? { applicationID == nil ? nil : rules.global[selectedControl] }

    private var effectiveBinding: HostButtonBinding { rules.binding(for: selectedControl, application: applicationID) }

    private var mode: HostButtonMode {
        switch ownBinding {
        case nil: applicationID == nil ? .action : .inherit
        case .action: .action
        case .gesture: .gesture
        }
    }

    private var sortedAppIDs: [String] {
        rules.applications.keys.sorted {
            let first = rules.applications[$0]?.name ?? $0
            let second = rules.applications[$1]?.name ?? $1
            let order = first.localizedCaseInsensitiveCompare(second)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    private var scopeCard: some View {
        Card(title: "Applications", accessibilityIdentifier: "host-actions-card") {
            HStack(alignment: .top, spacing: 8) {
                scopeTile(.init(title: "All Applications", symbol: "globe", selected: applicationID == nil, identifier: "host-profile-global")) { applicationID = nil }
                ViewThatFits(in: .horizontal) {
                    applicationTiles.fixedSize(horizontal: true, vertical: false)
                    ScrollViewReader { reader in ScrollView(.horizontal) { applicationTiles.padding(.bottom, 4) }.onChange(of: applicationID, initial: true) { _, identifier in if let identifier { reader.scrollTo(identifier, anchor: .center) } } }
                }
                Spacer(minLength: 0)
                scopeTile(.init(title: "Add App", symbol: "plus", identifier: "host-profile-add-app")) {
                    errorMessage = nil
                    isChoosingFile = true
                }
            }.accessibilityIdentifier("host-profile-scope")
            if rules.enabled { permissionActions }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
    }

    private var applicationTiles: some View {
        HStack(spacing: 8) {
            ForEach(sortedAppIDs, id: \.self) { identifier in
                let name = rules.applications[identifier]?.name ?? identifier
                scopeTile(.init(title: name, icon: applicationIcons[identifier], symbol: "app", selected: applicationID == identifier, identifier: "host-profile-\(identifier)")) { applicationID = identifier }.id(identifier).contextMenu {
                    Button("Remove App…", role: .destructive) {
                        applicationToRemove = identifier
                        isConfirmingRemoval = true
                    }
                }
            }
        }
    }

    private func scopeTile(_ tile: ApplicationScopeTile, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group { if let icon = tile.icon { Image(nsImage: icon).resizable().scaledToFit() } else { Image(systemName: tile.symbol).font(.system(size: 17, weight: .medium)) } }.frame(width: 21, height: 21).frame(width: 35, height: 35).background(
                .white.opacity(tile.selected ? 0.14 : 0.035), in: RoundedRectangle(cornerRadius: 7)
            ).overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(tile.selected ? 0.33 : 0.08)) }.contentShape(Rectangle()).accessibilityHidden(true)
        }.buttonStyle(.plain).help(tile.title).accessibilityLabel(tile.title).accessibilityIdentifier(tile.identifier).accessibilityAddTraits(tile.selected ? .isSelected : [])
    }

    private var buttonsCard: some View {
        Card(title: "Physical Buttons", fillsHeight: true) {
            ForEach(controls, id: \.self) { control in
                let selected = !isDPIButtonSelected && selectedControl == control
                physicalButton(.init(label: label(control), icon: control.mouseButtonIcon(for: availableDevice), selected: selected, gesture: isGesture(control), identifier: "host-control-\(control.rawValue)")) {
                    selectedControl = control
                    isDPIButtonSelected = false
                }
            }
            if dpiButtonEditor != nil && applicationID == nil {
                physicalButton(.init(label: "DPI Button", icon: MouseBindingIcon.position(for: ButtonMappingScope.dpiButtonSlot, profile: availableDevice?.profile_id), selected: isDPIButtonSelected, identifier: "host-control-dpi-button")) { isDPIButtonSelected = true }
            }
        }
    }

    private func isGesture(_ control: HostControl) -> Bool {
        if case .gesture = rules.binding(for: control, application: applicationID) { return true }
        return false
    }

    private func physicalButton(_ item: PhysicalButtonItem, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                MouseBindingLabel(text: item.label, icon: item.icon, size: 19)
                Spacer(minLength: 4)
                if item.gesture { Image(systemName: "hand.draw").foregroundStyle(.secondary).accessibilityLabel("Gesture") }
            }.padding(.horizontal, 8).padding(.vertical, 5).background(item.selected ? Color.white.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(item.selected ? .isSelected : []).accessibilityIdentifier(item.identifier)
    }

    @ViewBuilder private var editorCard: some View { if applicationID == nil, isDPIButtonSelected, let dpiButtonEditor { dpiButtonEditor } else { hostEditorCard } }

    private var hostEditorCard: some View {
        Card(title: label(selectedControl), accessibilityIdentifier: "host-app-rules", fillsHeight: true) {
            if let applicationID, let name = rules.applications[applicationID]?.name { Label(name, systemImage: "app").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Picker("Mode", selection: Binding(get: { mode }, set: { value in setMode(value) })) {
                if applicationID != nil { Text("Inherit Global").tag(HostButtonMode.inherit) }
                Text("Action").tag(HostButtonMode.action)
                if selectedControl.canTriggerGesture { Text("Gesture").tag(HostButtonMode.gesture) }
            }.pickerStyle(.segmented).disabled(reservationInFlight).accessibilityIdentifier("host-button-mode")
            Group { if mode == .inherit { inheritedSummary } else if mode == .gesture { DeviceControlGroup(title: "Gesture Actions", items: HostGesture.allCases.map(HostGestureRow.init)) { directionRow($0.gesture) } } else { actionRow } }.disabled(
                reservationInFlight || (selectedControl == .dpiButton && mapping == nil))
            if !selectedControl.canTriggerGesture { Text("The wheel sends single steps for this control. Assign an action to each step.").hintTextStyle() }
            reservationControls
        }.id(selectedControl.rawValue + (applicationID ?? "global"))
    }

    private var actionRow: some View {
        let action: HostAction? = if case .action(let choice) = ownBinding, choice != .passthrough { choice } else { nil }
        return HostInlineActionRow(
            ruleID: "button-\(selectedControl.rawValue)", direction: nil, label: "Action", icon: selectedControl.mouseButtonIcon(for: availableDevice), detail: nil, action: action, inherited: nil, inheritanceLabel: fallbackLabel, allowsPassthrough: false,
            onChange: { action in setBinding(action.map(HostButtonBinding.action) ?? (applicationID == nil ? nil : .action(.passthrough))) })
    }

    @ViewBuilder private var inheritedSummary: some View {
        switch effectiveBinding {
        case .action(let action): LabeledContent("Action", value: action == .passthrough ? fallbackLabel : HostActionChoice.display(action))
        case .gesture(let gestures):
            DeviceControlGroup(title: "Global Gesture Actions", items: HostGesture.allCases.map(HostGestureRow.init)) { row in
                LabeledContent(row.gesture.label, value: gestures[row.gesture].map(HostActionChoice.display) ?? defaultActionLabel(row.gesture)).padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
    }

    private func directionRow(_ direction: HostGesture) -> some View {
        let values: [HostGesture: HostAction] = if case .gesture(let actions) = ownBinding { actions } else { [:] }
        let inherited: HostAction? = if case .gesture(let actions) = inheritedBinding { actions[direction] } else { nil }
        return HostInlineActionRow(
            ruleID: "\(selectedControl.rawValue)-\(direction.rawValue)", direction: direction, label: direction.label, icon: direction == .click ? selectedControl.mouseButtonIcon(for: availableDevice) : nil, detail: nil, action: values[direction], inherited: inherited,
            inheritanceLabel: inherited == nil ? defaultActionLabel(direction) : "Inherit Global", allowsPassthrough: direction == .click && mapping == nil && inherited != nil, onChange: { action in setDirection(direction, action: action) })
    }

    private var fallbackLabel: String {
        if mapping != nil, reservationStatus == .ready || rules.manages(selectedControl) { return "No Action" }
        return "Use Device Binding"
    }

    private func defaultActionLabel(_ direction: HostGesture) -> String { direction == .click && mapping == nil ? "Use Device Binding" : "No Action" }

    private var mapping: HostThumbPaddleBinding.Mapping? { availableDevice.flatMap { HostThumbPaddleBinding.mapping(for: selectedControl, device: $0) } }

    @ViewBuilder private var reservationControls: some View {
        if selectedControl == .dpiButton, mapping == nil {
            Text("Wake the mouse or reconnect its USB cable or receiver to set up this button.").hintTextStyle()
        } else if let mapping, let device = availableDevice, updateThumbPaddle != nil {
            if reservationInFlight {
                HStack {
                    Label(waitingForPress ? "Press and release \(label(mapping.control)) now" : "Updating button…", systemImage: "hand.tap")
                    if waitingForPress { Button("Cancel Setup") { setupTask?.cancel() } }
                }
            } else if reservationStatus == nil, !isPreview {
                if let reservationReadError {
                    Text(reservationReadError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Button("Retry") { Task { await readReservation() } }
                } else {
                    Text("Checking button…").hintTextStyle()
                }
            } else {
                if rules.manages(selectedControl), reservationStatus != .ready {
                    Button("Set Up \(label(mapping.control))…") { setupTask = Task { await calibrate(mapping, device: device) } }.disabled(!canModifyEvents || !canMonitorInput).accessibilityIdentifier("host-control-setup-\(selectedControl.rawValue)")
                }
                if reservationStatus == .ready || reservationStatus == .needsRestore { Button("Restore Device Binding…") { confirmingRestore = true } }
                if reservationStatus == .needsRestore {
                    Text("The device binding changed. Set up this button again or restore its original action.").hintTextStyle()
                } else if rules.manages(selectedControl) || reservationStatus == .ready {
                    Text("Setup replaces the hardware action. Apps without a rule use the global action.").hintTextStyle()
                } else if mapping.control == .dpiButton {
                    Text("Choose an action or gesture, then set up this button. To use a hardware action, open Onboard Button Bindings under All Applications.").hintTextStyle()
                }
            }
        }
    }

    private func binding(for control: HostControl) -> HostButtonBinding? {
        if let applicationID { return rules.applications[applicationID]?.buttons[control] }
        return rules.global[control]
    }

    private func setMode(_ mode: HostButtonMode) {
        guard mode != self.mode else { return }
        if case .gesture(let actions) = ownBinding { gestureDraft = actions }
        switch mode {
        case .inherit: setBinding(nil)
        case .action:
            let click: HostAction
            switch effectiveBinding {
            case .gesture(let actions): click = actions[.click] ?? .passthrough
            case .action(let action): click = action
            }
            setBinding(click == .passthrough && applicationID == nil ? nil : .action(click))
        case .gesture:
            guard selectedControl.canTriggerGesture else { return }
            var actions = gestureDraft ?? [:]
            if case .action(let action) = effectiveBinding { actions[.click] = action == .passthrough ? nil : rules.action(for: action, application: applicationID) }
            setBinding(.gesture(actions))
        }
    }

    private func setDirection(_ direction: HostGesture, action: HostAction?) {
        guard case .gesture(var bindings) = ownBinding else { return }
        bindings[direction] = action
        setBinding(.gesture(bindings))
    }

    private func setBinding(_ binding: HostButtonBinding?) {
        update {
            if let applicationID { $0.applications[applicationID]?.buttons[selectedControl] = binding } else { $0.global[selectedControl] = binding }
            switch binding {
            case .gesture(let actions) where !actions.isEmpty: $0.enabled = true
            case .action(let action) where action != .passthrough: $0.enabled = true
            default: break
            }
        }
    }

    private func label(_ control: HostControl) -> String { availableDevice.map { control.label(for: $0) } ?? control.label }

    private func readReservation() async {
        reservationStatus = nil
        reservationReadError = nil
        guard !isPreview, let mapping, let device = availableDevice, let updateThumbPaddle else { return }
        do {
            let status = try await updateThumbPaddle(.init(device: device, operation: .status, control: mapping.control))
            guard !Task.isCancelled, selectedControl == mapping.control, !reservationInFlight else { return }
            reservationStatus = status
        } catch { if !Task.isCancelled, selectedControl == mapping.control { reservationReadError = error.localizedDescription } }
    }

    private func calibrate(_ mapping: HostThumbPaddleBinding.Mapping, device: MouseDevice) async {
        guard let updateThumbPaddle, !reservationInFlight, selectedControl == mapping.control else { return }
        reservationInFlight = true
        errorMessage = nil
        var needsRollback = false
        defer {
            reservationInFlight = false
            waitingForPress = false
            setupTask = nil
        }
        do {
            try Task.checkCancellation()
            let status = try await updateThumbPaddle(.init(device: device, operation: .prepare, control: mapping.control))
            if status == .awaitingPress {
                needsRollback = true
                waitingForPress = true
                try await HostThumbPaddleProbe.verify(at: device, mapping: mapping)
                waitingForPress = false
                try Task.checkCancellation()
                guard HostConfiguration.load()[family].manages(mapping.control) else { throw CancellationError() }
                _ = try await updateThumbPaddle(.init(device: device, operation: .confirm, control: mapping.control))
            }
            reservationStatus = .ready
        } catch {
            waitingForPress = false
            let reason = error.localizedDescription.replacingOccurrences(of: mapping.keyName, with: "button signal")
            do {
                let operation: HostThumbPaddleBinding.Operation = needsRollback ? .restore : .status
                reservationStatus = try await Task { try await updateThumbPaddle(.init(device: device, operation: operation, control: mapping.control)) }.value
                errorMessage = error is CancellationError ? nil : reason
            } catch {
                reservationStatus = .needsRestore
                errorMessage = "\(reason) \(error.localizedDescription)"
            }
        }
    }

    private func restore(_ mapping: HostThumbPaddleBinding.Mapping, device: MouseDevice) async {
        guard let updateThumbPaddle, !reservationInFlight, mapping.control == selectedControl else { return }
        reservationInFlight = true
        defer { reservationInFlight = false }
        do {
            reservationStatus = try await updateThumbPaddle(.init(device: device, operation: .restore, control: mapping.control))
            gestureDraft = nil
            update { $0.removeBindings(for: mapping.control) }
        } catch { errorMessage = error.localizedDescription }
    }

    @ViewBuilder private var permissionActions: some View {
        if !canModifyEvents || !canMonitorInput {
            HStack {
                if !canModifyEvents { Button("Allow Accessibility…", action: requestAccessibility).accessibilityIdentifier("host-actions-accessibility-settings") }
                if !canMonitorInput { Button("Allow Input Monitoring…", action: requestInputMonitoring).accessibilityIdentifier("host-actions-input-monitoring-settings") }
            }
        }
    }

    private func requestAccessibility() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        refreshPermissions()
        if !canModifyEvents, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }

    private func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        refreshPermissions()
        if !canMonitorInput { PermissionSupport.openInputMonitoringSettings() }
    }

    private func refreshPermissions() {
        canModifyEvents = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        canMonitorInput = CGPreflightListenEventAccess()
    }

    private func refreshApplicationIcons() {
        let currentIDs = Set(rules.applications.keys)
        let addedIDs = currentIDs.subtracting(lookedUpApplicationIDs)
        guard currentIDs != lookedUpApplicationIDs else { return }
        applicationIcons = applicationIcons.filter { currentIDs.contains($0.key) }
        for identifier in addedIDs { if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) { applicationIcons[identifier] = NSWorkspace.shared.icon(forFile: url.path) } }
        lookedUpApplicationIDs = currentIDs
    }

    private func readSelection(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer { if didStartAccess { url.stopAccessingSecurityScopedResource() } }
            addApplication(at: url)
        } catch let error as CocoaError where error.code == .userCancelled { return } catch { errorMessage = error.localizedDescription }
    }

    private func addApplication(at url: URL) {
        guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier, !identifier.isEmpty else {
            errorMessage = "Select a macOS application with a bundle identifier."
            return
        }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
        if rules.applications[identifier] == nil { update { $0.applications[identifier] = HostApplicationProfile(name: name) } }
        if rules.applications[identifier] != nil { applicationID = identifier }
    }

    private func removeApplication(_ identifier: String) {
        update { $0.applications.removeValue(forKey: identifier) }
        applicationToRemove = nil
    }

    private func update(_ mutate: (inout HostDeviceRules) -> Void) {
        var configuration = HostConfiguration.load()
        var next = isPreview ? rules : configuration[family]
        mutate(&next)
        do {
            if !isPreview {
                configuration[family] = next
                try configuration.save()
            }
            rules = next
            errorMessage = nil
            refreshApplicationIcons()
            validateSelection()
        } catch { errorMessage = error.localizedDescription }
    }

    private func refresh() {
        reloadRules()
        if !isPreview { refreshPermissions() }
    }

    private func refreshAfterActivation(_ notification: Notification) {
        refresh()
        if !reservationInFlight, reservationReadError != nil { Task { await readReservation() } }
    }

    private func reloadRules() {
        if !isPreview {
            let latest = HostConfiguration.load()[family]
            if rules != latest { rules = latest }
        }
        refreshApplicationIcons()
        validateSelection()
    }

    private func validateSelection() {
        if let applicationID, rules.applications[applicationID] == nil { self.applicationID = nil }
        if !controls.contains(selectedControl), let first = controls.first { selectedControl = first }
        if dpiButtonEditor == nil || applicationID != nil { isDPIButtonSelected = false }
    }
}

/// Describes a selectable device control in the Physical Buttons list.
private struct PhysicalButtonItem {
    let label: String
    let icon: String?
    let selected: Bool
    var gesture = false
    let identifier: String
}

/// Controls how the selected button behaves in the current scope.
private enum HostButtonMode: Hashable { case inherit, action, gesture }

/// Describes one icon in the application chooser.
private struct ApplicationScopeTile {
    let title: String
    var icon: NSImage?
    let symbol: String
    var selected = false
    let identifier: String
}

/// Identifies each of the five directions in a gesture editor.
private struct HostGestureRow: Identifiable {
    let gesture: HostGesture
    var id: HostGesture { gesture }
}

/// Uses consistent arrow symbols for gesture directions.
private extension HostGesture {
    var directionSymbol: String? {
        switch self {
        case .click: nil
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        }
    }
}

/// Edits one action directly on the page. New chords are saved only after validation.
private struct HostInlineActionRow: View {
    let ruleID: String
    let direction: HostGesture?
    let label: String
    let icon: String?
    let detail: String?
    let action: HostAction?
    let inherited: HostAction?
    let inheritanceLabel: String
    var allowsPassthrough = true
    let onChange: (HostAction?) -> Void

    @State private var isEnteringShortcut = false
    @State private var isRecordingShortcut = false
    @State private var shortcutText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ruleLabel
                Spacer(minLength: 8)
                actionMenu
            }
            if isEnteringShortcut { shortcutEditor }
        }.padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 34)
    }

    @ViewBuilder private var ruleLabel: some View {
        if let direction = direction?.directionSymbol {
            Label {
                Text(label)
            } icon: {
                Image(systemName: direction).font(.system(size: 14, weight: .semibold)).frame(width: 24, height: 24).accessibilityHidden(true)
            }.fontWeight(.medium)
        } else {
            MouseBindingLabel(text: label, icon: icon, detail: detail).fontWeight(.medium)
        }
    }

    private var actionMenu: some View {
        Menu {
            ForEach(HostActionChoice.allCases.filter { $0.directionSymbol == nil && (allowsPassthrough || $0 != .passthrough) }, id: \.self) { choice in
                Button {
                    choose(choice)
                } label: {
                    let selected = !isEnteringShortcut && choice == HostActionChoice(action: action)
                    let title = choice == .inherit ? inheritanceTitle : choice.label
                    if selected { Label(title, systemImage: "checkmark") } else if let direction = choice.directionSymbol { Label(title, systemImage: direction) } else { MouseBindingLabel(text: title, icon: choice.mouseIcon, size: nil) }
                }
            }
        } label: {
            let title = action.map(HostActionChoice.display) ?? inheritanceTitle
            let choice = HostActionChoice(action: action ?? inherited)
            if let direction = choice.directionSymbol { Label(title, systemImage: direction).lineLimit(1) } else { MouseBindingLabel(text: title, icon: choice.mouseIcon, size: nil).lineLimit(1) }
        }.fixedSize(horizontal: true, vertical: false).accessibilityLabel("\(label) action").accessibilityIdentifier("host-rule-\(ruleID)")
    }

    private var inheritanceTitle: String {
        guard let inherited else { return inheritanceLabel }
        return "\(inheritanceLabel) · \(HostActionChoice.display(inherited))"
    }

    private var shortcutEditor: some View {
        HStack {
            if isRecordingShortcut {
                Label("Press a key or shortcut…", systemImage: "keyboard").frame(maxWidth: .infinity, minHeight: 24, alignment: .leading).overlay { KeyboardBindingCaptureField(mode: .shortcut(onCapture: commitShortcut)) }.accessibilityIdentifier("host-rule-recording-\(ruleID)")
                Button("Enter Manually") { isRecordingShortcut = false }.accessibilityIdentifier("host-rule-enter-manually-\(ruleID)")
            } else {
                TextField("Enter shortcut, e.g. Cmd+Ctrl+F", text: $shortcutText).accessibilityLabel("\(label) shortcut").accessibilityIdentifier("host-rule-shortcut-\(ruleID)").onSubmit(saveShortcut)
                Button("Save", action: saveShortcut).disabled(HostShortcut(shortcutText) == nil).accessibilityIdentifier("host-rule-save-\(ruleID)")
            }
            Button("Cancel") { isEnteringShortcut = false }.accessibilityIdentifier("host-rule-cancel-\(ruleID)")
        }
    }

    private func choose(_ choice: HostActionChoice) {
        if choice == .shortcut {
            if case .shortcut(let shortcut) = action { shortcutText = shortcut.display } else { shortcutText = "" }
            isEnteringShortcut = true
            isRecordingShortcut = true
        } else {
            isEnteringShortcut = false
            onChange(choice.action(""))
        }
    }

    private func saveShortcut() {
        guard let shortcut = HostShortcut(shortcutText) else { return }
        commitShortcut(shortcut)
    }

    private func commitShortcut(_ shortcut: HostShortcut) {
        onChange(.shortcut(shortcut))
        isEnteringShortcut = false
    }
}

/// Represents the action picker separately from its editable shortcut value.
private enum HostActionChoice: CaseIterable {
    case inherit, passthrough, disabled, mouseBack, mouseForward, mouseMiddle, up, down, left, right, missionControl, showDesktop, fullScreen, previousDesktop, nextDesktop, shortcut

    init(action: HostAction?) {
        switch action {
        case nil: self = .inherit
        case .passthrough: self = .passthrough
        case .disabled: self = .disabled
        case .missionControl: self = .missionControl
        case .showDesktop: self = .showDesktop
        case .fullScreen: self = .fullScreen
        case .previousDesktop: self = .previousDesktop
        case .nextDesktop: self = .nextDesktop
        case .performGesture(.up): self = .up
        case .performGesture(.down): self = .down
        case .performGesture(.left): self = .left
        case .performGesture(.right): self = .right
        case .performGesture(.click): self = .passthrough
        case .shortcut: self = .shortcut
        case .mouseButton(.back): self = .mouseBack
        case .mouseButton(.forward): self = .mouseForward
        case .mouseButton(.middle): self = .mouseMiddle
        case .mouseButton: self = .passthrough
        }
    }

    var directionSymbol: String? {
        switch self {
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        default: nil
        }
    }

    var mouseIcon: String? {
        switch self {
        case .mouseBack: MouseBindingIcon.action(for: .mouseBack)
        case .mouseForward: MouseBindingIcon.action(for: .mouseForward)
        case .mouseMiddle: MouseBindingIcon.action(for: .middleClick)
        default: nil
        }
    }

    var label: String {
        switch self {
        case .inherit: "Inherit"
        case .passthrough: "Keep Physical Action"
        case .disabled: "Disabled"
        case .mouseBack: "Mouse Back"
        case .mouseForward: "Mouse Forward"
        case .mouseMiddle: "Mouse Middle Click"
        case .up: "Up"
        case .down: "Down"
        case .left: "Left"
        case .right: "Right"
        case .missionControl: "Mission Control"
        case .showDesktop: "Show Desktop"
        case .fullScreen: "Toggle Full Screen"
        case .previousDesktop: "Previous Desktop"
        case .nextDesktop: "Next Desktop"
        case .shortcut: "Keyboard Shortcut"
        }
    }

    func action(_ shortcutText: String) -> HostAction? {
        switch self {
        case .inherit: nil
        case .passthrough: .passthrough
        case .disabled: .disabled
        case .mouseBack: .mouseButton(.back)
        case .mouseForward: .mouseButton(.forward)
        case .mouseMiddle: .mouseButton(.middle)
        case .up: .performGesture(.up)
        case .down: .performGesture(.down)
        case .left: .performGesture(.left)
        case .right: .performGesture(.right)
        case .missionControl: .missionControl
        case .showDesktop: .showDesktop
        case .fullScreen: .fullScreen
        case .previousDesktop: .previousDesktop
        case .nextDesktop: .nextDesktop
        case .shortcut: HostShortcut(shortcutText).map(HostAction.shortcut)
        }
    }

    static func display(_ action: HostAction) -> String {
        if case .shortcut(let shortcut) = action { return shortcut.display }
        if case .mouseButton(let control) = action, control != .back && control != .forward && control != .middle { return control.label }
        return HostActionChoice(action: action).label
    }
}

/// Measures both button cards at their fitted widths and gives them the same panel height.
private struct EqualHeightButtonCards: Layout {
    let spacing: CGFloat
    let listWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (listWidth + spacing + 350)
        guard subviews.count == 2 else { return .zero }
        let editWidth = max(width - listWidth - spacing, 0)
        let list = subviews[0].sizeThatFits(.init(width: listWidth, height: nil))
        let editor = subviews[1].sizeThatFits(.init(width: editWidth, height: nil))
        return CGSize(width: width, height: max(list.height, editor.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: listWidth, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + listWidth + spacing, y: bounds.minY), anchor: .topLeading, proposal: .init(width: max(bounds.width - listWidth - spacing, 0), height: bounds.height))
    }
}
