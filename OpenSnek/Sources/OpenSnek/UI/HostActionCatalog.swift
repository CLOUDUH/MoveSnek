// MoveSnek, 2026. See NOTICE.
import Foundation
import OpenSnekCore

/// A named action in the button editor. Keyboard presets use the same storage as recorded shortcuts.
struct HostActionPreset: Identifiable, Sendable {
    let title: String
    let symbol: String
    let action: HostAction
    var id: String { title }

    init(_ title: String, _ symbol: String, _ action: HostAction) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    init(_ title: String, _ symbol: String, keys: String) {
        guard let shortcut = HostShortcut(keys) else { preconditionFailure("Invalid built-in shortcut: \(keys)") }
        self.init(title, symbol, .shortcut(shortcut))
    }

    var isPan: Bool { action == .mouseButton(.tiltLeft) || action == .mouseButton(.tiltRight) }

    var keys: String? {
        guard case .shortcut(let shortcut) = action else { return nil }
        if shortcut.modifiers == 0, shortcut.keyCode == 116 || shortcut.keyCode == 121 { return shortcut.keyCode == 116 ? "⇞" : "⇟" }
        return shortcut.display.replacingOccurrences(of: "Ctrl+", with: "⌃").replacingOccurrences(of: "Shift+", with: "⇧").replacingOccurrences(of: "Option+", with: "⌥").replacingOccurrences(of: "Cmd+", with: "⌘").replacingOccurrences(of: "Left", with: "←").replacingOccurrences(
            of: "Right", with: "→"
        ).replacingOccurrences(of: "Up", with: "↑").replacingOccurrences(of: "Down", with: "↓")
    }

    func matches(_ other: HostAction) -> Bool {
        if case .shortcut(let a) = action, case .shortcut(let b) = other { return a.modifiers == b.modifiers && a.keyCode == b.keyCode }
        if case .mouseButton(let a, _, _) = action, case .mouseButton(let b, _, _) = other { return a == b }
        return action == other
    }

    static func named(_ action: HostAction, fallback: String) -> Self {
        if let preset = all.first(where: { $0.matches(action) }) { return preset }
        switch action {
        case .shortcut(let shortcut): return .init(shortcut.display, "keyboard", action)
        case .mouseButton(let control, _, _): return .init(control.label, "computermouse", action)
        default: return .init(fallback, "computermouse", action)
        }
    }

    static func nativePan(for control: HostControl, binding: ButtonBindingDraft?) -> HostControl? {
        guard control == .tiltLeft || control == .tiltRight else { return nil }
        switch binding?.kind {
        case nil, .default: return control
        case .scrollLeft: return .tiltLeft
        case .scrollRight: return .tiltRight
        default: return nil
        }
    }

    /// Keep the visible label tied to the live onboard assignment, never a reserved keyboard marker.
    static func nativeTitle(_ control: HostControl, family: HostDeviceFamily, binding: ButtonBindingDraft?, reserved: Bool) -> String {
        if reserved { return "No Action" }
        if let binding, binding.kind != .default {
            switch binding.kind {
            case .keyboardSimple: return AppStateKeyboardSupport.keyboardDisplayLabel(forHidKey: binding.hidKey, hidModifiers: binding.hidModifiers)
            case .scrollLeft: return "Pan Left"
            case .scrollRight: return "Pan Right"
            case .clearLayer: return "No Action"
            default: return binding.kind.label
            }
        }
        switch control {
        case .back: return "Mouse Back"
        case .forward: return "Mouse Forward"
        case .frontSide: return family == .basiliskV3Pro ? "Mouse Forward" : "No Action"
        case .thumbPaddle: return family == .basiliskV3Pro ? "DPI Clutch" : "HyperShift"
        case .dpiButton: return "DPI Cycle"
        case .tiltLeft: return "Pan Left"
        case .tiltRight: return "Pan Right"
        default: return control.label
        }
    }

    /// Groups are rendered inline in a single chooser, with no cascading submenus.
    struct Group: Identifiable, Sendable {
        let title: String
        let items: [HostActionPreset]
        var id: String { title }
    }

    static let groups: [Group] = [
        .init(
            title: "Mouse & Scrolling",
            items: [
                .init("Pan Left", "arrow.left.to.line", .mouseButton(.tiltLeft)), .init("Pan Right", "arrow.right.to.line", .mouseButton(.tiltRight)), .init("Mouse Back", "chevron.backward", .mouseButton(.back)), .init("Mouse Forward", "chevron.forward", .mouseButton(.forward)),
                .init("Middle Click", "computermouse", .mouseButton(.middle)), .init("No Action", "nosign", .disabled)
            ]),
        .init(
            title: "Navigation Keys",
            items: [
                .init("Left Arrow", "arrow.left", keys: "Left"), .init("Right Arrow", "arrow.right", keys: "Right"), .init("Up Arrow", "arrow.up", keys: "Up"), .init("Down Arrow", "arrow.down", keys: "Down"), .init("Command + Left", "command", keys: "Cmd+Left"),
                .init("Command + Right", "command", keys: "Cmd+Right"), .init("Page Up", "arrow.up.to.line", keys: "PageUp"), .init("Page Down", "arrow.down.to.line", keys: "PageDown")
            ]),
        .init(
            title: "Tabs & Zoom",
            items: [
                .init("Previous Tab", "chevron.left.square", keys: "Ctrl+Shift+Tab"), .init("Next Tab", "chevron.right.square", keys: "Ctrl+Tab"), .init("New Tab", "plus.square", keys: "Cmd+T"), .init("Close Tab", "xmark.square", keys: "Cmd+W"),
                .init("Zoom In", "plus.magnifyingglass", keys: "Cmd+="), .init("Zoom Out", "minus.magnifyingglass", keys: "Cmd+-")
            ]),
        .init(
            title: "Windows & Desktops",
            items: [
                .init("Mission Control", "rectangle.3.group", .missionControl), .init("Show Desktop", "desktopcomputer", .showDesktop), .init("Previous Desktop", "rectangle.lefthalf.inset.filled", .previousDesktop), .init("Next Desktop", "rectangle.righthalf.inset.filled", .nextDesktop),
                .init("Toggle Full Screen", "arrow.up.left.and.arrow.down.right", .fullScreen), .init("Minimize Window", "minus.rectangle", keys: "Cmd+M")
            ]),
        .init(
            title: "Editing",
            items: [
                .init("Copy", "doc.on.doc", keys: "Cmd+C"), .init("Paste", "doc.on.clipboard", keys: "Cmd+V"), .init("Undo", "arrow.uturn.backward", keys: "Cmd+Z"), .init("Redo", "arrow.uturn.forward", keys: "Cmd+Shift+Z"), .init("Cut", "scissors", keys: "Cmd+X"),
                .init("Select All", "checkmark.square", keys: "Cmd+A"), .init("Find", "magnifyingglass", keys: "Cmd+F"), .init("Save", "square.and.arrow.down", keys: "Cmd+S")
            ])
    ]

    static let all = groups.flatMap(\.items)

    /// Only literal mouse actions can also stand for their native default.
    /// Panning must distinguish system scrolling from an absolute direction.
    static func defaultPreset(for nativeTitle: String) -> Self? {
        all.first { preset in
            guard preset.title == nativeTitle, !preset.isPan else { return false }
            if case .mouseButton = preset.action { return true }
            return preset.action == .disabled
        }
    }
}

/// A missing app assignment tracks the global rule. An explicit passthrough bypasses it.
enum HostActionSelection: Equatable {
    case global, gesture, action(HostAction)

    static func selection(for binding: HostButtonBinding?, canInherit: Bool) -> Self {
        switch binding {
        case .gesture: .gesture
        case .action(let action): .action(action)
        case nil: canInherit ? .global : .action(.passthrough)
        }
    }

    static func updatingDirection(_ direction: HostGesture, action: HostAction?, local: HostButtonBinding?, global: HostButtonBinding?) -> HostButtonBinding? {
        var actions: [HostGesture: HostAction] = [:]
        if case .gesture(let existing) = local { actions = existing }
        actions[direction] = action
        if actions.isEmpty, case .gesture = global { return nil }
        return .gesture(actions)
    }
}

/// Show what the control actually does, even when the value is inherited.
extension HostActionSelection {
    func pan(nativePan: HostControl?, legacySpeed: Double) -> (control: HostControl, speed: Double)? {
        guard case .action(let action) = self else { return nil }
        if action == .passthrough, let nativePan { return WheelTilt.pan(for: .mouseButton(nativePan), legacySpeed: legacySpeed) }
        return WheelTilt.pan(for: action, legacySpeed: legacySpeed)
    }

    func presentation(nativeTitle: String) -> (title: String, symbol: String) {
        switch self {
        case .global: return (nativeTitle, "globe")
        case .gesture: return ("Gesture", "hand.draw")
        case .action(.passthrough): return (nativeTitle, HostActionPreset.all.first { $0.title == nativeTitle }?.symbol ?? "computermouse")
        case .action(let action):
            let value = HostActionPreset.named(action, fallback: nativeTitle)
            return (value.title, value.symbol)
        }
    }
}
