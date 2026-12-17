// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import ApplicationServices
import Darwin
import OpenSnekCore

/// Owns the session's active press and its binding snapshot.
@MainActor final class HostActionsController {
    /// Binding and device identity latched for the duration of a physical press.
    private struct Press {
        let control: HostControl
        let processID: pid_t?
        let gestures: [HostGesture: HostAction]
        let physicalDown: UInt64
        let capturedDown: UInt64
        let nativeClick: HostMouseClick?
        var firstMotion: UInt64?
        var tracker = HostGestureTracker()
        var recognized = false
    }

    private let input = HostMouseInput()
    private let output = HostMouseOutput()
    private var configuration = HostConfiguration.initial
    var reservationsChanged: (() -> Void)?
    private var presses: [HostMouseDevice: Press] = [:] { didSet { input.setGestureMotionActive(!presses.isEmpty) } }
    private var tiltBursts: [HostMouseDevice: WheelTilt.PulseGate] = [:]
    private let heldActions = HostActionRepeater()
    private var configuredGestures: [HostDeviceFamily: Set<HostControl>] = [:]
    private var configuredNativeButtons: Set<HostControl> = []
    private var legacyTiltSpeeds: [HostDeviceFamily: Double] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastStartError: String?
    private var retryCaptureAt: ContinuousClock.Instant?
    private var ownership: Int32?
    private var reservations: [HostMouseDevice: Set<HostControl>] = [:] { didSet { updateReservedMotionOwners() } }
    private var reservationReadFailures: [HostMouseDevice: Set<HostControl>] = [:]
    private var reservationDevices: [HostMouseDevice: MouseDevice] = [:]
    private var reservationTask: Task<Void, Never>?
    private var nextReservationCheck = ContinuousClock.Instant.now
    private static let reservationRetryInterval: Duration = .seconds(4)
    private static let reservationAuditInterval: Duration = .seconds(12)
    private var preferencesDirty = true

    init() {
        input.handle = { [weak self] event in self?.receive(event) ?? false }
        input.shouldCheckNativeButton = { [weak self] control in self?.configuredNativeButtons.contains(control) == true }
        input.allowsReservedControl = { [weak self] device, control in self?.reservations[device]?.contains(control) == true }
        input.gestureMotion = { [weak self] device in
            guard let press = self?.presses[device] else { return nil }
            return press.recognized ? .suppress : .track
        }
        input.cancelLostPress = { [weak self] device, control in
            guard let self else { return }
            heldActions.cancel(device: device, control: control)
            guard presses[device]?.control == control else { return }
            presses.removeValue(forKey: device)
        }
    }

    func refreshButtonReservations(using backend: LocalBridgeBackend, devices: [MouseDevice]) {
        guard input.isRunning, !devices.isEmpty else {
            clearReservationCheck()
            return
        }
        let now = ContinuousClock.Instant.now
        if reservationTask != nil || now < nextReservationCheck, devices.count == reservationDevices.count, devices.allSatisfy({ device in reservationDevices.values.contains(device) }) { return }
        let attached = Dictionary(devices.compactMap { device in input.reservationIdentity(for: device).map { ($0, device) } }, uniquingKeysWith: { first, _ in first })
        if reservationDevices != attached {
            cancelReservationTask()
            // Another receiver coming or going must not revoke this receiver's proven buttons.
            reservations = reservations.filter { attached[$0.key] == reservationDevices[$0.key] && attached[$0.key] != nil }
            reservationReadFailures = reservationReadFailures.filter { attached[$0.key] == reservationDevices[$0.key] && attached[$0.key] != nil }
            reservationDevices = attached
        }
        guard !attached.isEmpty, reservationTask == nil, now >= nextReservationCheck else { return }
        let v3Rules = configuration[.basiliskV3Pro]
        reservationTask = Task { [weak self, reservations, reservationReadFailures] in
            var ready: [HostMouseDevice: Set<HostControl>] = [:]
            var failed: [HostMouseDevice: Set<HostControl>] = [:]
            var hadReadFailure = false
            for (identity, device) in attached {
                for mapping in HostThumbPaddleBinding.mappings(for: device) {
                    guard !Task.isCancelled else { return }
                    let control = mapping.control
                    do { if try await backend.refreshHostButtonReservation(.init(device: device, operation: .status, control: control), reapplyVerifiedV3Mapping: v3Rules.manages(control)) == .ready { ready[identity, default: []].insert(control) } } catch {
                        hadReadFailure = true
                        // A transient USB timeout is not evidence that the calibrated report changed.
                        // Tolerate one failure, with no grace period after an explicit non-ready status.
                        if reservations[identity]?.contains(control) == true, reservationReadFailures[identity]?.contains(control) != true {
                            ready[identity, default: []].insert(control)
                            failed[identity, default: []].insert(control)
                        }
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.reservations = ready
            self.reservationReadFailures = failed
            self.reservationTask = nil
            if ready.isEmpty && self.configuredNativeButtons.isEmpty { self.refreshCapture() }
            self.nextReservationCheck = .now + (hadReadFailure ? Self.reservationRetryInterval : Self.reservationAuditInterval)
        }
    }

    private func cancelReservationTask() {
        reservationTask?.cancel()
        reservationTask = nil
        nextReservationCheck = .now
    }

    private func clearReservationCheck() {
        cancelReservationTask()
        reservationDevices.removeAll()
        reservationReadFailures.removeAll()
        if !reservations.isEmpty { reservations.removeAll() }
    }

    private func updateReservedMotionOwners() {
        input.reservedMotionOwners = Set(
            reservations.compactMap { device, reserved in
                guard let family = device.family, let gestures = configuredGestures[family], !reserved.isDisjoint(with: gestures) else { return nil }
                return device
            })
    }

    func refresh(ownsInput: Bool) {
        if ownsInput {
            if observers.isEmpty { observePreferences() }
            if preferencesDirty { reloadConfiguration() } else { refreshCapture() }
        } else if !observers.isEmpty || input.isRunning {
            stop()
        }
    }

    func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        input.stop()
        clearReservationCheck()
        releaseOwnership()
        resetActiveInput()
        lastStartError = nil
        retryCaptureAt = nil
        preferencesDirty = true
    }

    private func resetActiveInput() {
        heldActions.cancelAll()
        tiltBursts.removeAll()
        presses.removeAll()
        output.reset()
    }

    private func observePreferences() {
        for center in [NotificationCenter.default, DistributedNotificationCenter.default()] {
            let isRemote = center !== NotificationCenter.default
            let token = center.addObserver(forName: HostConfiguration.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if isRemote { UserDefaults.standard.synchronize() }
                    self?.reloadConfiguration()
                }
            }
            observers.append((center, token))
        }
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: HostThumbPaddleBinding.reservationsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelReservationTask()
                self?.reservationsChanged?()
            }
        }
        observers.append((center, token))
    }

    private func reloadConfiguration() {
        let previous = configuration
        configuration = HostConfiguration.load()
        if previous != configuration {
            heldActions.cancelAll()
            tiltBursts.removeAll()
            cancelReservationTask()
            reservationsChanged?()
        }
        configuredGestures.removeAll(keepingCapacity: true)
        configuredNativeButtons.removeAll(keepingCapacity: true)
        for family in HostDeviceFamily.allCases {
            let rules = configuration[family]
            guard rules.enabled else { continue }
            let bindings = [rules.global] + rules.applications.values.map(\.buttons)
            for binding in bindings {
                for (control, action) in binding where !control.isPrimaryClick {
                    if case .gesture(let values) = action {
                        guard values.values.contains(where: { $0 != .passthrough }) else { continue }
                        configuredGestures[family, default: []].insert(control)
                    }
                    if action != .action(.passthrough) {
                        // The V3 Pro's front control arrives as native Mouse Button 5.
                        configuredNativeButtons.insert(family == .basiliskV3Pro && control == .frontSide ? .forward : control)
                    }
                }
            }
        }
        legacyTiltSpeeds.removeAll(keepingCapacity: true)
        for family in HostDeviceFamily.allCases {
            let speed = WheelTilt.legacySpeed(for: family)
            if speed != WheelTilt.defaultSpeed { legacyTiltSpeeds[family] = speed }
        }
        input.capturesTilt = !legacyTiltSpeeds.isEmpty || configuredNativeButtons.contains(.tiltLeft) || configuredNativeButtons.contains(.tiltRight) || configuration[.basiliskV3Pro].enabled
        updateReservedMotionOwners()
        preferencesDirty = false
        refreshCapture()
    }

    private func refreshCapture() {
        // Keep consuming a verified marker if the user clears the last action before restoring the button.
        guard !configuredNativeButtons.isEmpty || input.capturesTilt || !reservations.isEmpty else {
            if input.isRunning { input.stop() }
            clearReservationCheck()
            releaseOwnership()
            lastStartError = nil
            return
        }
        guard !input.isRunning else { return }
        if let retryCaptureAt, ContinuousClock.now < retryCaptureAt { return }
        retryCaptureAt = nil
        guard claimOwnership() else { return }
        do {
            try input.start()
            lastStartError = nil
            AppLog.info("HostActions", "mouse event capture active")
        } catch {
            releaseOwnership()
            retryCaptureAt = .now + .seconds(3)
            let reason = error.localizedDescription
            if reason != lastStartError { AppLog.warning("HostActions", "mouse event capture unavailable: \(reason)") }
            lastStartError = reason
        }
    }

    private func claimOwnership() -> Bool {
        if ownership != nil { return true }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("io.opensnek.OpenSnek.host-input.lock").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return false
        }
        ownership = descriptor
        return true
    }

    private func releaseOwnership() {
        guard let ownership else { return }
        close(ownership)
        self.ownership = nil
    }

    private func receive(_ event: HostMouseInput.Event) -> Bool {
        switch event {
        case let .buttonDown(device, control, timestamp, nativeClick): return begin(device: device, control: control, timestamp: timestamp, nativeClick: nativeClick)
        case let .buttonUp(device, control): return end(device: device, control: control)
        case let .motion(device, dx, dy, timestamp): return move(device: device, dx: dx, dy: dy, timestamp: timestamp)
        case let .scroll(device, event, delta):
            guard let family = device.family else { return false }
            let rules = configuration[family]
            let speed = legacyTiltSpeeds[family] ?? WheelTilt.defaultSpeed
            guard speed != WheelTilt.defaultSpeed || rules.enabled else { return false }
            let application = rules.enabled && !rules.applications.isEmpty ? NSWorkspace.shared.frontmostApplication : nil
            let identifier = application?.bundleIdentifier
            let action = WheelTilt.resolve(event, hidDelta: delta, family: family, legacySpeed: speed, rules: rules, application: identifier) { control, mode in tiltBursts[device, default: .init()].accepts(control, mode: mode, application: identifier, timestamp: event.timestamp) }
            if action == .disabled { return true }
            guard action != .passthrough else { return false }
            return perform(action, device: device, target: application?.processIdentifier ?? NSWorkspace.shared.frontmostApplication?.processIdentifier)
        case let .deviceRemoved(device):
            heldActions.cancel(device: device)
            tiltBursts.removeValue(forKey: device)
            presses.removeValue(forKey: device)
            if reservationDevices.removeValue(forKey: device) != nil { cancelReservationTask() }
            reservationReadFailures.removeValue(forKey: device)
            if reservations[device] != nil { reservations.removeValue(forKey: device) }
            return false
        case .captureReset:
            resetActiveInput()
            return false
        }
    }

    private func begin(device: HostMouseDevice, control: HostControl, timestamp: UInt64, nativeClick: HostMouseClick?) -> Bool {
        guard !control.isPrimaryClick, let family = device.family else { return false }
        let rules = configuration[family]
        guard rules.enabled else { return false }
        let application = NSWorkspace.shared.frontmostApplication
        let identifier = application?.bundleIdentifier
        switch rules.binding(for: control, application: identifier) {
        case .gesture(let bindings):
            guard control.canTriggerGesture else { return false }
            let gestures = bindings.mapValues { rules.action(for: $0, application: identifier) }
            guard gestures.values.contains(where: { $0 != .passthrough }) else { return false }
            guard presses[device] == nil else { return false }
            presses[device] = Press(control: control, processID: application?.processIdentifier, gestures: gestures, physicalDown: timestamp, capturedDown: DispatchTime.now().uptimeNanoseconds, nativeClick: nativeClick)
            return true
        case .action(let binding):
            let action = rules.action(for: binding, application: identifier)
            if action == .mouseButton(device.nativeMouseControl(for: control)) { return false }
            return performHeld(action, device: device, control: control, target: application?.processIdentifier)
        }
    }

    private func move(device: HostMouseDevice, dx: Int, dy: Int, timestamp: UInt64) -> Bool {
        guard var press = presses[device], !press.recognized else { return false }
        if press.firstMotion == nil { press.firstMotion = timestamp }
        let gesture = press.tracker.move(dx: dx, dy: dy)
        press.recognized = gesture != nil
        presses[device] = press
        if let gesture, let action = press.gestures[gesture] {
            let reportsTiming = AppLog.currentLevel == .debug
            let dispatch = reportsTiming ? DispatchTime.now().uptimeNanoseconds : 0
            _ = performHeld(action, device: device, control: press.control, target: press.processID)
            if reportsTiming {
                let posted = DispatchTime.now().uptimeNanoseconds
                func elapsed(from: UInt64, to: UInt64) -> String { String(format: "%.1f", (Double(to) - Double(from)) / 1_000_000) }
                AppLog.debug(
                    "HostActions",
                    "\(press.control.label) \(gesture.label), ms: press delivery \(elapsed(from: press.physicalDown, to: press.capturedDown)), first motion \(elapsed(from: press.physicalDown, to: press.firstMotion ?? timestamp)), recognition \(elapsed(from: press.physicalDown, to: dispatch)), action submission \(elapsed(from: dispatch, to: posted))."
                )
            }
        }
        return true
    }

    private func end(device: HostMouseDevice, control: HostControl) -> Bool {
        heldActions.cancel(device: device, control: control)
        guard let completed = presses[device], completed.control == control else { return false }
        presses.removeValue(forKey: device)
        guard completed.tracker.release() == .click else { return true }
        let action = completed.gestures[.click] ?? .passthrough
        if action == .passthrough, completed.processID == NSWorkspace.shared.frontmostApplication?.processIdentifier { _ = output.postClick(device.nativeMouseControl(for: control), original: completed.nativeClick) } else { _ = perform(action, device: device, target: completed.processID) }
        return true
    }

    private func performHeld(_ action: HostAction, device: HostMouseDevice, control: HostControl, target: pid_t?) -> Bool {
        guard perform(action, device: device, target: target) else { return false }
        guard let target, action.triggerMode(default: .single) == .continuous else { return true }
        let legacySpeed = device.family.flatMap { legacyTiltSpeeds[$0] } ?? WheelTilt.defaultSpeed
        if WheelTilt.pan(for: action, legacySpeed: legacySpeed)?.speed == 0 { return true }
        heldActions.start(device: device, control: control) { [weak self] in
            guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return false }
            return self.perform(action, device: device, target: target)
        }
        return true
    }

    private func perform(_ action: HostAction, device: HostMouseDevice, target: pid_t?) -> Bool {
        if action == .disabled { return true }
        if case .shortcut = action { guard let target, NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return false } }
        if case .mouseButton(let control, nil, _) = action, control == .tiltLeft || control == .tiltRight, let family = device.family, let speed = legacyTiltSpeeds[family] { return output.post(.mouseButton(control, speed: speed), target: target) }
        return output.post(action, target: target)
    }
}
