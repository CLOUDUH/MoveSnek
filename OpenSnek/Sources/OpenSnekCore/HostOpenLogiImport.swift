// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation

/// Imported rules and details about bindings that the preview could not translate.
public struct HostImportPreview: Sendable {
    public let rules: HostDeviceRules
    public let globalGestures: [HostGesture: HostAction]
    public let applicationGestures: [String: [HostGesture: HostAction]]
    public let warnings: [String]

    public var ruleCount: Int { rules.global.count + globalGestures.count + rules.applications.values.reduce(0) { $0 + $1.buttons.count } + applicationGestures.values.reduce(0) { $0 + $1.count } }
}

/// Reads the OpenLogi binding tables emitted by its TOML serializer.
public enum HostOpenLogiImport {
    private static let supportedControls: [String: HostControl] = ["LeftClick": .left, "RightClick": .right, "MiddleClick": .middle, "Back": .back, "Forward": .forward, "WheelTiltLeft": .tiltLeft, "WheelTiltRight": .tiltRight]

    /// Holds the imported mouse button rules and the unplaced OpenLogi gesture rules.
    private struct ImportedDevice {
        var rules = HostDeviceRules()
        var globalGestures: [HostGesture: HostAction] = [:]
        var applicationGestures: [String: [HostGesture: HostAction]] = [:]

        func preview(warnings: [String] = []) -> HostImportPreview { HostImportPreview(rules: rules, globalGestures: globalGestures, applicationGestures: applicationGestures, warnings: warnings) }
    }

    /// A single supported rule located within a TOML table.
    private enum Rule {
        case button(HostControl)
        case gesture(HostGesture)

        init?(path: [String]) { if path.count == 1, let button = HostOpenLogiImport.supportedControls[path[0]] { self = .button(button) } else if path.count == 2, path[0] == "GestureButton", let gesture = HostGesture(rawValue: path[1].lowercased()) { self = .gesture(gesture) } else { return nil } }

        func add(_ action: HostAction, application: String?, to device: inout ImportedDevice) {
            switch self {
            case let .button(control): if let application { device.rules.applications[application, default: HostApplicationProfile(name: application)].buttons[control] = .action(action) } else { device.rules.global[control] = .action(action) }
            case let .gesture(gesture):
                if let application {
                    if device.rules.applications[application] == nil { device.rules.applications[application] = HostApplicationProfile(name: application) }
                    device.applicationGestures[application, default: [:]][gesture] = action
                } else {
                    device.globalGestures[gesture] = action
                }
            }
        }
    }

    public static func preview(_ contents: String) -> HostImportPreview {
        var devices: [String: ImportedDevice] = [:]
        var warnings: [String] = []
        var section: [String] = []
        for (index, rawLine) in contents.components(separatedBy: .newlines).enumerated() {
            let line = unquotedPrefix(rawLine, before: "#").trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[") {
                section = parseSection(line)
                continue
            }
            guard section.count >= 3, section[0] == "devices" else { continue }
            let device = section[1]
            let kind = section[2]
            guard kind == "bindings" || kind == "per_app_bindings" && section.count >= 4 else { continue }
            guard let (key, value) = parseAssignment(line) else {
                warnings.append("Line \(index + 1): unsupported binding format.")
                continue
            }

            let application = kind == "per_app_bindings" ? section[3] : nil
            let tail = Array(section.dropFirst(application == nil ? 3 : 4))
            let action = key == "CustomShortcut" ? HostShortcut(value).map(HostAction.shortcut) : parseAction(value)
            guard let rule = Rule(path: key == "CustomShortcut" ? tail : tail + [key]), let action else {
                warnings.append("Line \(index + 1): skipped unsupported binding.")
                continue
            }
            rule.add(action, application: application, to: &devices[device, default: ImportedDevice()])
        }
        let ranked = devices.sorted {
            let lhs = $0.value.preview().ruleCount
            let rhs = $1.value.preview().ruleCount
            return lhs == rhs ? $0.key < $1.key : lhs > rhs
        }
        if ranked.count > 1 { warnings.append("Imported the device with the most gesture and app bindings. Other device entries were skipped.") }
        if ranked.isEmpty { warnings.append("No supported mouse bindings were found.") }
        return (ranked.first?.value ?? ImportedDevice()).preview(warnings: warnings)
    }

    private static func parseAction(_ value: String) -> HostAction? {
        switch value {
        case "LeftClick", "MouseLeft": .mouseButton(.left)
        case "RightClick", "MouseRight": .mouseButton(.right)
        case "MouseBack": .mouseButton(.back)
        case "MouseForward": .mouseButton(.forward)
        case "MiddleClick", "MouseMiddle": .mouseButton(.middle)
        case "WheelTiltLeft", "WheelTiltRight": .passthrough
        case "None", "Disabled": .disabled
        case "MissionControl": .missionControl
        case "ShowDesktop": .showDesktop
        case "PreviousDesktop": .previousDesktop
        case "NextDesktop": .nextDesktop
        default: nil
        }
    }

    private static func parseAssignment(_ line: String) -> (String, String)? {
        let prefix = unquotedPrefix(line, before: "=")
        guard prefix.endIndex < line.endIndex else { return nil }
        let key = prefix.trimmingCharacters(in: .whitespaces)
        let payload = line[line.index(after: prefix.endIndex)...].trimmingCharacters(in: .whitespaces)
        guard let value = stringLiteral(payload) else { return nil }
        return (key, value)
    }

    private static func parseSection(_ line: String) -> [String] {
        guard line.last == "]", !line.hasPrefix("[[") else { return [] }
        var remaining = String(line.dropFirst().dropLast())
        var result: [String] = []
        while !remaining.isEmpty {
            let prefix = unquotedPrefix(remaining, before: ".")
            let token = prefix.trimmingCharacters(in: .whitespaces)
            guard !token.isEmpty else { return [] }
            if token.hasPrefix("\"") || token.hasPrefix("'") {
                guard let value = stringLiteral(token) else { return [] }
                result.append(value)
            } else {
                result.append(token)
            }
            guard prefix.endIndex < remaining.endIndex else { break }
            remaining = String(remaining[remaining.index(after: prefix.endIndex)...])
        }
        return result
    }

    private static func stringLiteral(_ value: String) -> String? {
        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 { return String(value.dropFirst().dropLast()) }
        guard value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
        return try? JSONDecoder().decode(String.self, from: Data(value.utf8))
    }

    private static func unquotedPrefix(_ value: String, before separator: Character) -> Substring {
        var quote: Character?
        var escaped = false
        for index in value.indices {
            let character = value[index]
            if escaped {
                escaped = false
                continue
            }
            if let active = quote { if active == "\"" && character == "\\" { escaped = true } else if active == character { quote = nil } } else if character == "\"" || character == "'" { quote = character } else if character == separator { return value[..<index] }
        }
        return value[...]
    }
}
