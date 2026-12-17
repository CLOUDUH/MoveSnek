// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation

/// Mouse controls that the Mac can attribute to an individual device.
public enum HostControl: String, CaseIterable, Codable, Sendable {
    case left, right, middle, back, forward, frontSide, thumbPaddle, tiltLeft, tiltRight, dpiButton

    public var label: String {
        switch self {
        case .left: "Left Click"
        case .right: "Right Click"
        case .middle: "Middle Click"
        case .back: "Back Button"
        case .forward: "Forward Button"
        case .frontSide: "Front Side Button"
        case .thumbPaddle: "Thumb Paddle"
        case .tiltLeft: "Scroll Left"
        case .tiltRight: "Scroll Right"
        case .dpiButton: "DPI Button"
        }
    }

    public var canTriggerGesture: Bool {
        switch self {
        case .left, .right, .middle, .back, .forward, .frontSide, .thumbPaddle, .dpiButton: true
        case .tiltLeft, .tiltRight: false
        }
    }

    public var isPrimaryClick: Bool { self == .left || self == .right }

    public var basiliskButtonSlot: Int {
        switch self {
        case .left: 1
        case .right: 2
        case .middle: 3
        case .back: 4
        case .forward: 5
        case .frontSide: 128
        case .thumbPaddle: 57
        case .tiltLeft: 52
        case .tiltRight: 53
        case .dpiButton: 96
        }
    }

    public init?(basiliskButtonSlot: Int) {
        guard let control = Self.allCases.first(where: { $0.basiliskButtonSlot == basiliskButtonSlot }) else { return nil }
        self = control
    }

    public static func supportedControls(for device: MouseDevice) -> [Self] { allCases.filter { $0.buttonSlot(for: device) != nil } }

    public init?(buttonSlot: Int, device: MouseDevice) {
        guard let control = Self.allCases.first(where: { $0.buttonSlot(for: device) == buttonSlot }) else { return nil }
        self = control
    }

    private static func profile(for device: MouseDevice) -> DeviceProfileID? { DeviceProfiles.resolve(vendorID: device.vendor_id, productID: device.product_id, transport: device.transport)?.id }

    public func buttonSlot(for device: MouseDevice) -> Int? {
        if self == .dpiButton { return device.transport == .usb && Self.profile(for: device) == .basiliskV3Pro ? basiliskButtonSlot : nil }
        switch (Self.profile(for: device), device.transport) {
        case (.basiliskV4Hyperspeed, .usb): return basiliskButtonSlot
        case (.basiliskV4HyperspeedWired, .usb), (.basiliskV4Hyperspeed, .bluetooth):
            switch self {
            case .frontSide, .thumbPaddle: return nil
            default: return basiliskButtonSlot
            }
        case (.basiliskV3Pro, let transport):
            switch self {
            case .forward: return nil
            case .frontSide: return 5
            case .thumbPaddle: return transport == .usb ? 15 : nil
            default: return basiliskButtonSlot
            }
        default: return nil
        }
    }

    public func label(for device: MouseDevice) -> String {
        if Self.profile(for: device) == .basiliskV3Pro {
            if self == .frontSide { return Self.forward.label }
            if self == .thumbPaddle { return "Thumb Button" }
        }
        return label
    }
}

/// A click on release or the first recognized direction of a held button.
public enum HostGesture: String, CaseIterable, Codable, Sendable {
    case click, up, down, left, right

    public var label: String { rawValue.capitalized }
}

/// Repetition policy for a horizontal arrow shortcut or pan binding.
public enum HostTriggerMode: String, Codable, Sendable { case single, continuous }

/// Actions executed in the macOS session. They are independent of device firmware bindings.
public enum HostAction: Codable, Equatable, Sendable {
    case passthrough, disabled, missionControl, showDesktop, fullScreen, previousDesktop, nextDesktop
    case shortcut(HostShortcut)
    // Optional so existing button bindings remain readable in both directions.
    case mouseButton(HostControl, speed: Double? = nil, trigger: HostTriggerMode? = nil)
    case performGesture(HostGesture)
}

/// A user-defined chord in macOS virtual key codes, using the Razer editor's modifier order.
public struct HostShortcut: Codable, Equatable, Sendable {
    public let display: String
    public let keyCode: UInt16
    public let modifiers: UInt8
    public var trigger: HostTriggerMode?

    public init?(_ text: String) {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let key = parts.last, let keyCode = Self.keyCodes[key.lowercased()] else { return nil }
        var modifiers: UInt8 = 0
        var labels: [String] = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifierKeys[part.lowercased()], modifiers & modifier.mask == 0 else { return nil }
            modifiers |= modifier.mask
            labels.append(modifier.name)
        }
        self.display = (labels + [key.count == 1 ? key.uppercased() : key.capitalized]).joined(separator: "+")
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public init?(keyCode: UInt16, modifiers: UInt8) {
        guard modifiers & 0xF0 == 0, let key = Self.keyCodes.first(where: { $0.value == keyCode && $0.key != "esc" && $0.key != "enter" })?.key else { return nil }
        let modifierNames = [(1, "Ctrl"), (2, "Shift"), (4, "Option"), (8, "Cmd")]
        let labels = modifierNames.compactMap { Int(modifiers) & $0.0 != 0 ? $0.1 : nil }
        self.display = (labels + [key.count == 1 ? key.uppercased() : key.capitalized]).joined(separator: "+")
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private static let modifierKeys: [String: (mask: UInt8, name: String)] = [
        "ctrl": (1, "Ctrl"), "control": (1, "Ctrl"), "⌃": (1, "Ctrl"), "shift": (2, "Shift"), "⇧": (2, "Shift"), "alt": (4, "Option"), "opt": (4, "Option"), "option": (4, "Option"), "⌥": (4, "Option"), "cmd": (8, "Cmd"), "command": (8, "Cmd"), "super": (8, "Cmd"), "⌘": (8, "Cmd")
    ]

    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
        "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "backspace": 51, "escape": 53, "esc": 53, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90, "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "delete": 117, "left": 123, "right": 124, "down": 125, "up": 126
    ]
}

/// The behavior of one held button or momentary wheel control.
public enum HostButtonBinding: Codable, Equatable, Sendable {
    case action(HostAction)
    case gesture([HostGesture: HostAction])
}

/// A named set of button overrides for one application.
public struct HostApplicationProfile: Codable, Equatable, Sendable {
    public var name: String
    public var buttons: [HostControl: HostButtonBinding]

    public init(name: String, buttons: [HostControl: HostButtonBinding] = [:]) {
        self.name = name
        self.buttons = buttons
    }
}

/// Connections to the same mouse model share their button rules.
public enum HostDeviceFamily: String, CaseIterable, Codable, Sendable {
    case basiliskV4Hyperspeed
    case basiliskV3Pro
}

/// Global and per-application button rules for one supported mouse model.
public struct HostDeviceRules: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var global: [HostControl: HostButtonBinding]
    public var applications: [String: HostApplicationProfile]

    // Old direct-direction buttons reference these existing gesture actions after migration.
    private var legacyGestureButton: HostControl?
    private var legacyGlobalGestures: [HostGesture: HostAction]?
    private var legacyApplicationGestures: [String: [HostGesture: HostAction]]?

    public init(enabled: Bool = false, global: [HostControl: HostButtonBinding] = [:], applications: [String: HostApplicationProfile] = [:]) {
        self.enabled = enabled
        self.global = global
        self.applications = applications
    }

    mutating func retainLegacyGestureActions(control: HostControl?, global: [HostGesture: HostAction], applications: [String: [HostGesture: HostAction]]) {
        legacyGestureButton = control
        legacyGlobalGestures = global
        legacyApplicationGestures = applications.filter { !$0.value.isEmpty }
    }

    public func binding(for control: HostControl, application: String?) -> HostButtonBinding {
        guard !control.isPrimaryClick else { return .action(.passthrough) }
        let baseline = global[control] ?? .action(.passthrough)
        guard let application, let override = applications[application]?.buttons[control] else { return baseline }
        if case .gesture(let globalActions) = baseline, case .gesture(let applicationActions) = override { return .gesture(globalActions.merging(applicationActions) { _, app in app }) }
        return override
    }

    public func action(for binding: HostAction, application: String?) -> HostAction {
        guard case .performGesture(let direction) = binding else { return binding }
        let resolved: HostAction?
        if let legacyGestureButton, case .gesture(let actions) = self.binding(for: legacyGestureButton, application: application) { resolved = actions[direction] } else { resolved = application.flatMap { legacyApplicationGestures?[$0]?[direction] } ?? legacyGlobalGestures?[direction] }
        guard let resolved else { return .passthrough }
        if case .performGesture = resolved { return .passthrough }
        return resolved
    }

    public func manages(_ control: HostControl) -> Bool {
        guard enabled, !control.isPrimaryClick else { return false }
        func isAssigned(_ binding: HostButtonBinding?) -> Bool {
            switch binding {
            case .action(let action): return action != .passthrough
            case .gesture(let actions): return actions.values.contains { $0 != .passthrough }
            case nil: return false
            }
        }
        return isAssigned(global[control]) || applications.values.contains { isAssigned($0.buttons[control]) }
    }

    public mutating func removeBindings(for control: HostControl) {
        global.removeValue(forKey: control)
        for key in Array(applications.keys) { applications[key]?.buttons.removeValue(forKey: control) }
    }

    public mutating func merge(_ preview: HostImportPreview, family: HostDeviceFamily, gestureButton: HostControl = .middle) {
        Self.mergeImported(preview.rules.global, gestures: preview.globalGestures, into: &global, family: family, gestureButton: gestureButton)
        for (identifier, imported) in preview.rules.applications {
            var profile = applications[identifier] ?? HostApplicationProfile(name: imported.name)
            Self.mergeImported(imported.buttons, gestures: preview.applicationGestures[identifier] ?? [:], into: &profile.buttons, family: family, gestureButton: gestureButton)
            applications[identifier] = profile
        }
    }

    private static func mergeImported(_ rules: [HostControl: HostButtonBinding], gestures: [HostGesture: HostAction], into destination: inout [HostControl: HostButtonBinding], family: HostDeviceFamily, gestureButton: HostControl) {
        let previous = destination[gestureButton]
        for (control, rule) in rules { destination[family == .basiliskV3Pro && control == .forward ? .frontSide : control] = rule }
        guard !gestures.isEmpty else { return }
        var actions: [HostGesture: HostAction] = [:]
        if case .gesture(let saved) = previous { actions = saved }
        if case .action(let click) = destination[gestureButton] { actions[.click] = click }
        actions.merge(gestures) { _, imported in imported }
        destination[gestureButton] = .gesture(actions)
    }
}

/// Stores model-scoped rules and migrates older shared profiles on read.
public struct HostConfiguration: Codable, Equatable, Sendable {
    public static let storageKey = "opensnek.hostActions.v1"
    private static let previousStorageKeys = ["opensnek.hostActions.v5", "opensnek.hostActions.v4", "opensnek.hostActions.v3", "opensnek.hostActions.v2", storageKey]
    private static let currentStorageKey = "opensnek.hostActions.v6"
    public static let didChangeNotification = Notification.Name("io.opensnek.OpenSnek.hostActionsChanged")
    public static let initial = HostConfiguration()

    private var devices: [HostDeviceFamily: HostDeviceRules] = [:]

    public var hasEnabledRules: Bool { devices.values.contains { $0.enabled } }

    public subscript(family: HostDeviceFamily) -> HostDeviceRules {
        get { devices[family] ?? .init() }
        set { devices[family] = newValue }
    }

    private init() {}

    public static func family(for device: MouseDevice) -> HostDeviceFamily? { family(vendorID: device.vendor_id, productID: device.product_id, transport: device.transport) }

    public static func family(vendorID: Int, productID: Int, transport: DeviceTransportKind) -> HostDeviceFamily? {
        switch (DeviceProfiles.resolve(vendorID: vendorID, productID: productID, transport: transport)?.id, transport) {
        case (.basiliskV4Hyperspeed, _), (.basiliskV4HyperspeedWired, .usb): .basiliskV4Hyperspeed
        case (.basiliskV3Pro, _): .basiliskV3Pro
        default: nil
        }
    }

    public static func supports(_ device: MouseDevice) -> Bool { family(for: device) != nil }

    public static func load(defaults: UserDefaults = .standard) -> Self {
        for key in [currentStorageKey] + previousStorageKeys {
            guard let data = defaults.data(forKey: key) else { continue }
            if key == currentStorageKey, let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
            if let legacy = try? JSONDecoder().decode(LegacyConfiguration.self, from: data) { return legacy.migrate() }
        }
        return .initial
    }

    public func save(defaults: UserDefaults = .standard) throws {
        let data = try JSONEncoder().encode(self)
        defaults.set(data, forKey: Self.currentStorageKey)
        if defaults === UserDefaults.standard {
            defaults.synchronize()
            DistributedNotificationCenter.default().postNotificationName(Self.didChangeNotification, object: nil, userInfo: nil, deliverImmediately: true)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    /// Earlier releases stored one common gesture button and one shared set of rules.
    private struct LegacyConfiguration: Decodable {
        let enabled: Bool
        let trigger: HostControl?
        let global: LegacyBindings
        let applications: [String: LegacyApplication]
        let placements: [LegacyKey: HostControl]?
        let layoutVersion: Int?

        func migrate() -> HostConfiguration {
            let isPhysicalLayout = (layoutVersion ?? 1) >= 5
            let gestureControl: HostControl? = isPhysicalLayout ? trigger : .middle
            let placements = validatedPlacements()
            var global = self.global.physicalBindings(placements: placements)
            var applications = self.applications.mapValues { LegacyPhysicalApplication(name: $0.name, bindings: $0.bindings.physicalBindings(placements: placements)) }
            if !isPhysicalLayout {
                global.buttons[.frontSide] = .performGesture(.up)
                global.buttons[.thumbPaddle] = .performGesture(.down)
                if global.gestures[.up] == nil { global.gestures[.up] = .missionControl }
                if global.gestures[.down] == nil { global.gestures[.down] = .showDesktop }
                for (identifier, app) in self.applications { for control in [HostControl.frontSide, .thumbPaddle] { applications[identifier]?.bindings.buttons[control] = app.bindings.buttons?[control] } }
            }
            var result = HostConfiguration.initial
            for family in HostDeviceFamily.allCases {
                let sourceTrigger = gestureControl.flatMap { control -> HostControl? in
                    guard control.canTriggerGesture else { return nil }
                    // V3 Pro has one front button. Keep its explicit rule and put
                    // the separate V4 Forward gesture on the V3 Pro wheel click.
                    if family == .basiliskV3Pro, control == .forward, global.buttons[.frontSide] != nil { return .middle }
                    return map(control, family: family)
                }
                var rules = HostDeviceRules(enabled: enabled, global: buttonRules(global.buttons, family: family))
                if let sourceTrigger {
                    var actions = global.gestures
                    actions[.click] = actions[.click] ?? gestureControl.flatMap { global.buttons[$0] }
                    rules.global[sourceTrigger] = .gesture(actions)
                }
                for (identifier, app) in applications {
                    var bindings = buttonRules(app.bindings.buttons, family: family)
                    if let sourceTrigger {
                        var appActions = app.bindings.gestures
                        appActions[.click] = appActions[.click] ?? gestureControl.flatMap { app.bindings.buttons[$0] }
                        if !appActions.isEmpty { bindings[sourceTrigger] = .gesture(appActions) }
                    }
                    rules.applications[identifier] = HostApplicationProfile(name: app.name, buttons: bindings)
                }
                rules.retainLegacyGestureActions(control: sourceTrigger, global: global.gestures, applications: applications.mapValues { $0.bindings.gestures })
                result[family] = rules
            }
            return result
        }

        private func map(_ control: HostControl, family: HostDeviceFamily) -> HostControl { family == .basiliskV3Pro && control == .forward ? .frontSide : control }

        private func buttonRules(_ buttons: [HostControl: HostAction], family: HostDeviceFamily) -> [HostControl: HostButtonBinding] {
            var rules = buttons.mapValues(HostButtonBinding.action)
            if family == .basiliskV3Pro, let forward = rules.removeValue(forKey: .forward), rules[.frontSide] == nil { rules[.frontSide] = forward }
            return rules
        }

        private func validatedPlacements() -> [LegacyKey: HostControl] {
            let ordinary: [LegacyKey: HostControl] = [.a: .frontSide, .b: .forward, .c: .back, .d: .thumbPaddle]
            var defaults = ordinary
            if placements != nil, layoutVersion == nil { defaults[.d] = .middle }
            let proposed = defaults.merging(placements ?? [:]) { _, saved in saved }
            let controls = Set(proposed.values)
            return controls == Set(defaults.values) || controls == Set(ordinary.values) ? proposed : defaults
        }
    }

    /// Logical button slots stored by early releases.
    private enum LegacyKey: String, Codable { case a = "A", b = "B", c = "C", d = "D" }

    /// Application rules before the model had per-button gestures.
    private struct LegacyApplication: Decodable {
        let name: String
        let bindings: LegacyBindings
    }

    /// One in-memory scope converted from logical positions to actual buttons.
    private struct LegacyPhysicalBindings {
        var buttons: [HostControl: HostAction]
        var gestures: [HostGesture: HostAction]
    }

    /// One migrated app scope including its name.
    private struct LegacyPhysicalApplication {
        let name: String
        var bindings: LegacyPhysicalBindings
    }

    /// Converts each logical binding through the saved placement.
    private struct LegacyBindings: Decodable {
        let buttons: [HostControl: HostAction]?
        let gestures: [HostGesture: HostAction]?
        let functionKeys: [LegacyKey: HostAction]?

        func physicalBindings(placements: [LegacyKey: HostControl]) -> LegacyPhysicalBindings {
            var physical = buttons ?? [:]
            for (key, action) in functionKeys ?? [:] {
                guard let control = placements[key] else { continue }
                if control == .middle, physical[.middle] != nil { continue }
                physical[control] = action
            }
            return LegacyPhysicalBindings(buttons: physical, gestures: gestures ?? [:])
        }
    }
}
