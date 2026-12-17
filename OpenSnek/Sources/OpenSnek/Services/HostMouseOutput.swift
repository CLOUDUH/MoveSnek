// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import OpenSnekCore

/// Posts synthetic actions and keeps only the latest Space request while a switch is underway.
@MainActor final class HostMouseOutput {
    // A tagged event must bypass the capture tap even if its key or button is remapped.
    nonisolated static let eventMarker: Int64 = 0x4F53_4E45_4B

    /// macOS symbolic shortcut identifiers from the Mission Control keyboard settings.
    private enum SystemShortcut: Int32 {
        case missionControl = 32
        case showDesktop = 36
        case previousDesktop = 79
        case nextDesktop = 81
    }

    private typealias ReadShortcut = @convention(c) (Int32, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    private typealias IsShortcutEnabled = @convention(c) (Int32) -> Bool
    private typealias SendDockNotification = @convention(c) (CFString, UnsafeRawPointer?) -> Void

    private let workspace: NSWorkspace
    private var spaceObserver: NSObjectProtocol?
    private var spaceTimeout: Task<Void, Never>?
    private var latestSpace: SystemShortcut?
    private var spaceGeneration: UInt64 = 0
    private var fullScreenTask: Task<Void, Never>?

    init(workspace: NSWorkspace = .shared) { self.workspace = workspace }

    @discardableResult func post(_ action: HostAction, target: pid_t? = nil) -> Bool {
        switch action {
        case .passthrough, .disabled, .performGesture: return false
        case .shortcut(let shortcut): return postKeys(keyCode: shortcut.keyCode, flags: Self.flags(for: shortcut.modifiers))
        case .mouseButton(let control, let speed, _) where control == .tiltLeft || control == .tiltRight:
            if let speed, WheelTilt.normalizedSpeed(speed) == 0 { return true }
            guard let pan = WheelTilt.panEvent(for: control, speed: speed ?? WheelTilt.defaultSpeed) else { return false }
            pan.post(tap: .cghidEventTap)
            return true
        case .mouseButton(let control, _, _): return postClick(control)
        case .missionControl: return postDockNotification("com.apple.expose.awake") || postSystemShortcut(.missionControl)
        case .showDesktop: return postDockNotification("com.apple.showdesktop.awake") || postSystemShortcut(.showDesktop)
        case .fullScreen: return toggleFullScreen(target: target)
        case .previousDesktop: return postSpace(.previousDesktop)
        case .nextDesktop: return postSpace(.nextDesktop)
        }
    }

    @discardableResult func postClick(_ control: HostControl, original: HostMouseClick? = nil) -> Bool {
        guard let native = HostNativeMouseButton(control: control), let position = CGEvent(source: nil)?.location, let button = CGMouseButton(rawValue: native.rawValue), let down = CGEvent(mouseEventSource: nil, mouseType: native.pressEvents.down, mouseCursorPosition: position, mouseButton: button),
            let up = CGEvent(mouseEventSource: nil, mouseType: native.pressEvents.up, mouseCursorPosition: position, mouseButton: button)
        else { return false }
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(native.rawValue))
            event.setIntegerValueField(.mouseEventClickState, value: original?.count ?? 1)
            if let original {
                event.flags = original.flags
                event.setIntegerValueField(.mouseEventNumber, value: original.eventNumber)
            }
        }
        postPair(down, up)
        return true
    }

    func reset() {
        latestSpace = nil
        finishSpaceWait()
        fullScreenTask?.cancel()
    }

    private func toggleFullScreen(target: pid_t?) -> Bool {
        guard let target, workspace.frontmostApplication?.processIdentifier == target else { return false }
        if fullScreenTask != nil { return true }
        let request = Task.detached(priority: .userInitiated) { Self.setFullScreenForFocusedWindow(target: target) }
        fullScreenTask = Task { [weak self] in
            let needsShortcut = await withTaskCancellationHandler {
                await request.value
            } onCancel: {
                request.cancel()
            }
            guard let self else { return }
            fullScreenTask = nil
            if needsShortcut, !Task.isCancelled, workspace.frontmostApplication?.processIdentifier == target { _ = Self.fullScreenShortcut.map { postKeys(keyCode: $0.keyCode, flags: Self.flags(for: $0.modifiers)) } }
        }
        return true
    }

    private static let fullScreenShortcut = HostShortcut("Ctrl+Cmd+F")

    /// Returns whether the standard macOS shortcut should handle this window instead.
    nonisolated private static func setFullScreenForFocusedWindow(target: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(target)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return true }
        // The type ID above verifies the Core Foundation object before bridging it.
        let window = unsafeDowncast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, 0.15)
        let attribute = "AXFullScreen" as CFString
        var current: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, attribute, &current) == .success, let enabled = current as? Bool else { return true }
        guard !Task.isCancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return false }
        let result = AXUIElementSetAttributeValue(window, attribute, enabled ? kCFBooleanFalse : kCFBooleanTrue)
        // A timeout can mean the window accepted the request and has started transitioning.
        return result != .success && result != .cannotComplete
    }

    private func postKeys(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        // Use a private state table so held physical modifiers do not become part of a chord.
        // Allocate both events before posting either, so failure cannot leave a key held.
        guard let source = CGEventSource(stateID: .privateState), let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true), let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        postPair(down, up)
        return true
    }

    private func postPair(_ down: CGEvent, _ up: CGEvent) {
        for event in [down, up] {
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
            event.post(tap: .cghidEventTap)
        }
    }

    private static func flags(for modifiers: UInt8) -> CGEventFlags {
        var result: CGEventFlags = []
        if modifiers & 1 != 0 { result.insert(.maskControl) }
        if modifiers & 2 != 0 { result.insert(.maskShift) }
        if modifiers & 4 != 0 { result.insert(.maskAlternate) }
        if modifiers & 8 != 0 { result.insert(.maskCommand) }
        return result
    }

    private func postSystemShortcut(_ shortcut: SystemShortcut) -> Bool {
        guard let chord = Self.systemKeyChord(shortcut) else {
            AppLog.warning("HostActions", "The system shortcut for \(shortcut) is unavailable. Check Keyboard Shortcuts → Mission Control.")
            return false
        }
        return postKeys(keyCode: chord.keyCode, flags: chord.flags)
    }

    private func postDockNotification(_ name: String) -> Bool {
        // macOS 27.2.1 can ignore an injected Mission Control shortcut even
        // with Accessibility enabled. Ask Dock to perform the action directly.
        guard let framework = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY | RTLD_LOCAL) else { return false }
        defer { dlclose(framework) }
        guard let symbol = dlsym(framework, "CoreDockSendNotification") else { return false }
        let send = unsafeBitCast(symbol, to: SendDockNotification.self)
        send(name as CFString, nil)
        return true
    }

    private static func systemKeyChord(_ shortcut: SystemShortcut) -> (keyCode: UInt16, flags: CGEventFlags)? {
        // Read WindowServer's current assignment. Unlike UserDefaults, it includes
        // system defaults and reflects changes while OpenSnek is running.
        guard let framework = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL) else { return savedSystemKeyChord(shortcut) }
        defer { dlclose(framework) }
        guard let readSymbol = dlsym(framework, "CGSGetSymbolicHotKeyValue"), let enabledSymbol = dlsym(framework, "CGSIsSymbolicHotKeyEnabled") else { return savedSystemKeyChord(shortcut) }
        let read = unsafeBitCast(readSymbol, to: ReadShortcut.self)
        let enabled = unsafeBitCast(enabledSymbol, to: IsShortcutEnabled.self)
        guard enabled(shortcut.rawValue) else { return nil }
        var keyCharacter: Int32 = 0
        var keyCode: Int32 = 0
        var flags: Int32 = 0
        guard read(shortcut.rawValue, &keyCharacter, &keyCode, &flags) == 0, (0...127).contains(keyCode) else { return nil }
        return (UInt16(keyCode), CGEventFlags(rawValue: UInt64(UInt32(bitPattern: flags))))
    }

    private static func savedSystemKeyChord(_ shortcut: SystemShortcut) -> (keyCode: UInt16, flags: CGEventFlags)? {
        let values = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")?["AppleSymbolicHotKeys"] as? [String: Any]
        guard let entry = values?[String(shortcut.rawValue)] as? [String: Any], entry["enabled"] as? Bool == true, let assignment = entry["value"] as? [String: Any], assignment["type"] as? String == "standard", let parameters = assignment["parameters"] as? [NSNumber], parameters.count == 3,
            (0...127).contains(parameters[1].intValue)
        else { return nil }
        return (parameters[1].uint16Value, CGEventFlags(rawValue: parameters[2].uint64Value))
    }

    private func postSpace(_ shortcut: SystemShortcut) -> Bool {
        guard spaceObserver == nil else {
            latestSpace = shortcut
            return true
        }
        spaceGeneration &+= 1
        let generation = spaceGeneration
        spaceObserver = workspace.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.spaceChanged(generation: generation) } }
        guard postSystemShortcut(shortcut) else {
            finishSpaceWait()
            return false
        }
        // Requests at a Space boundary produce no change notification.
        spaceTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            self?.spaceChanged(generation: generation)
        }
        return true
    }

    private func spaceChanged(generation: UInt64) {
        // A notification already queued on the actor can survive observer removal.
        guard spaceObserver != nil, generation == spaceGeneration else { return }
        let pending = latestSpace
        latestSpace = nil
        finishSpaceWait()
        if let pending { _ = postSpace(pending) }
    }

    private func finishSpaceWait() {
        spaceTimeout?.cancel()
        spaceTimeout = nil
        if let spaceObserver { workspace.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
    }
}
