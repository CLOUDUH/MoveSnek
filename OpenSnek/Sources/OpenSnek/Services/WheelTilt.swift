// MoveSnek, 2026. See NOTICE.
import AppKit
import OpenSnekCore

/// Horizontal wheel events from a supported mouse, in the session event tap.
enum WheelTilt {
    static let speedRange = 0.0...1.0
    static let defaultSpeed = 1.0

    static func normalizedSpeed(_ speed: Double) -> Double {
        guard speed.isFinite else { return defaultSpeed }
        return (min(speedRange.upperBound, max(speedRange.lowerBound, speed)) * 10).rounded() / 10
    }

    /// Read-only fallback for bindings created before speed belonged to each action.
    static func legacySpeed(for family: HostDeviceFamily, defaults: UserDefaults = .standard) -> Double {
        guard let stored = defaults.object(forKey: "opensnek.wheelTiltSpeed." + family.rawValue) as? Double else { return defaultSpeed }
        return normalizedSpeed(stored)
    }

    /// Keep the V3 Pro input convention used by existing application shortcuts.
    /// A chosen pan direction is applied only once, after the rule lookup.
    static func needsPolarityCorrection(_ family: HostDeviceFamily) -> Bool { family == .basiliskV3Pro }

    static func isDiscreteHorizontal(_ event: CGEvent) -> Bool {
        guard event.type == .scrollWheel, event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0, event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0, event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0, event.getIntegerValueField(.scrollWheelEventDeltaAxis2) != 0
        else { return false }
        return event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0 && event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0 && event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0
    }

    /// HID AC Pan is independent of the system's scroll setting. A Quartz event
    /// may arrive first, so fall back to its device-relative sign for known mice.
    static func control(hidDelta: Int?, event: CGEvent, correctPolarity: Bool) -> HostControl {
        let right: Bool
        if let hidDelta, hidDelta != 0 {
            right = hidDelta > 0
        } else {
            let inverted = NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice == true
            right = (event.getIntegerValueField(.scrollWheelEventDeltaAxis2) < 0) != inverted
        }
        return right != correctPolarity ? .tiltRight : .tiltLeft
    }

    /// The latest pulse advances the release window, even when suppressed.
    private struct Pulse {
        let control: HostControl
        let application: String?
        let timestamp: UInt64
    }

    /// AC Pan is a stream of relative deltas without a separate release.
    /// Only consecutive same-side samples inside one burst belong to a hold.
    struct PulseGate {
        private var last: Pulse?
        private static let quietInterval: UInt64 = 160_000_000

        mutating func accepts(_ control: HostControl, mode: HostTriggerMode?, application: String?, timestamp: UInt64) -> Bool {
            guard mode == .single else {
                last = nil
                return true
            }
            defer { last = Pulse(control: control, application: application, timestamp: timestamp) }
            guard let last, last.control == control, last.application == application, timestamp >= last.timestamp else { return true }
            return timestamp - last.timestamp >= Self.quietInterval
        }
    }

    /// Return the action to dispatch. Keep native repeat rate and modifiers for
    /// wheel panning. An explicitly selected pan direction is absolute.
    static func resolve(_ event: CGEvent, hidDelta: Int?, family: HostDeviceFamily, legacySpeed: Double = defaultSpeed, rules: HostDeviceRules, application: String?, accept: (HostControl, HostTriggerMode?) -> Bool = { _, _ in true }) -> HostAction {
        let correctPolarity = needsPolarityCorrection(family)
        let control = control(hidDelta: hidDelta, event: event, correctPolarity: correctPolarity)
        var action = HostAction.passthrough
        if rules.enabled, case .action(let assigned) = rules.binding(for: control, application: application) { action = rules.action(for: assigned, application: application) }
        guard accept(control, action.triggerMode(default: .continuous)) else { return .disabled }
        let speed: Double
        let flip: Bool
        if action == .passthrough {
            speed = normalizedSpeed(legacySpeed)
            flip = correctPolarity
        } else if let pan = pan(for: action, legacySpeed: legacySpeed) {
            speed = pan.speed
            flip = (event.getIntegerValueField(.scrollWheelEventDeltaAxis2) > 0) != (pan.control == .tiltLeft)
        } else {
            return action
        }
        guard speed > 0 else { return .disabled }
        adjust(event, flip: flip, speed: speed)
        return .passthrough
    }

    /// The same value is used by the editor and by pan actions on side buttons.
    static func pan(for action: HostAction, legacySpeed: Double) -> (control: HostControl, speed: Double)? {
        guard case .mouseButton(let control, let speed, _) = action, control == .tiltLeft || control == .tiltRight else { return nil }
        return (control, normalizedSpeed(speed ?? legacySpeed))
    }

    /// Scale displacement, never the number of events. Quartz recalculates point
    /// and fixed-point deltas on line writes, so snapshot them before editing.
    private static func adjust(_ event: CGEvent, flip: Bool, speed: Double) {
        guard flip || speed != defaultSpeed else { return }
        let factor = (flip ? -1.0 : 1.0) * normalizedSpeed(speed)
        func scaled(_ field: CGEventField) -> Int64 {
            let original = event.getIntegerValueField(field)
            if factor == -1 { return 0 &- original }
            let value = (Double(original) * factor).rounded()
            return Int64(min(Double(Int32.max), max(Double(Int32.min), value)))
        }
        let lines = scaled(.scrollWheelEventDeltaAxis2)
        let fixed = scaled(.scrollWheelEventFixedPtDeltaAxis2)
        let points = scaled(.scrollWheelEventPointDeltaAxis2)
        let accelerated = scaled(.scrollWheelEventAcceleratedDeltaAxis2)
        let raw = scaled(.scrollWheelEventRawDeltaAxis2)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: lines)
        event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: points)
        event.setIntegerValueField(.scrollWheelEventAcceleratedDeltaAxis2, value: accelerated)
        event.setIntegerValueField(.scrollWheelEventRawDeltaAxis2, value: raw)
    }

    static func panEvent(for control: HostControl, speed: Double = defaultSpeed) -> CGEvent? {
        guard normalizedSpeed(speed) > 0, control == .tiltLeft || control == .tiltRight, let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: control == .tiltLeft ? 1 : -1, wheel3: 0) else { return nil }
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: HostMouseOutput.eventMarker)
        adjust(event, flip: false, speed: speed)
        return event
    }
}

/// Only horizontal arrows (including modified arrows) and pans can repeat.
extension HostAction {
    func triggerMode(default fallback: HostTriggerMode) -> HostTriggerMode? {
        switch self {
        case .shortcut(let shortcut) where shortcut.keyCode == 123 || shortcut.keyCode == 124: return shortcut.trigger ?? fallback
        case .mouseButton(let control, _, let trigger) where control == .tiltLeft || control == .tiltRight: return trigger ?? fallback
        default: return nil
        }
    }

    func withTrigger(_ mode: HostTriggerMode) -> HostAction {
        guard triggerMode(default: mode) != nil else { return self }
        switch self {
        case .shortcut(var shortcut):
            shortcut.trigger = mode
            return .shortcut(shortcut)
        case .mouseButton(let control, let speed, _): return .mouseButton(control, speed: speed, trigger: mode)
        default: return self
        }
    }
}
