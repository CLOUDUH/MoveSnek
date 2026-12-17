// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import ApplicationServices
import Foundation
import IOKit.hid
import OpenSnekCore

/// One attached Basilisk device, keyed by its USB parent or Bluetooth pointing service.
struct HostMouseDevice: Hashable {
    static let vendorID = 0x1532
    static let bluetoothVendorID = 0x068E
    static let receiverProductID = 0x00EA
    static let wiredProductID = 0x00EB
    static let usbProductIDs = [receiverProductID, wiredProductID] + DeviceProfiles.basiliskV3ProUSB.supportedProducts.sorted()
    static let bluetoothProductIDs = DeviceProfiles.basiliskV3ProBluetooth.supportedProducts.union(DeviceProfiles.basiliskV4HyperspeedBluetooth.supportedProducts)

    let productID: Int
    let locationID: Int
    let registryID: UInt64
    let transport: DeviceTransportKind

    var family: HostDeviceFamily? { HostConfiguration.family(vendorID: transport == .usb ? Self.vendorID : Self.bluetoothVendorID, productID: productID, transport: transport) }

    var isBasiliskV3Pro: Bool {
        switch transport {
        case .usb: DeviceProfiles.basiliskV3ProUSB.supportedProducts.contains(productID)
        case .bluetooth: DeviceProfiles.basiliskV3ProBluetooth.supportedProducts.contains(productID)
        }
    }

    func physicalControl(for nativeControl: HostControl) -> HostControl { nativeControl == .forward && isBasiliskV3Pro ? .frontSide : nativeControl }

    func nativeMouseControl(for physicalControl: HostControl) -> HostControl { physicalControl == .frontSide && isBasiliskV3Pro ? .forward : physicalControl }
}

/// Pointer event metadata retained when a gesture resolves to a regular click.
struct HostMouseClick {
    let flags: CGEventFlags
    let count: Int64
    let eventNumber: Int64

    init(_ event: CGEvent) {
        flags = event.flags
        count = max(1, event.getIntegerValueField(.mouseEventClickState))
        eventNumber = event.getIntegerValueField(.mouseEventNumber)
    }
}

/// Native button numbering and event families shared by capture and replay.
enum HostNativeMouseButton: UInt32, CaseIterable {
    case left, right, middle, back, forward

    var control: HostControl {
        switch self {
        case .left: .left
        case .right: .right
        case .middle: .middle
        case .back: .back
        case .forward: .forward
        }
    }

    init?(control: HostControl) {
        guard let native = Self.allCases.first(where: { $0.control == control }) else { return nil }
        self = native
    }

    init?(type: CGEventType, buttonNumber: Int64) {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: self = .left
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: self = .right
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            guard let number = UInt32(exactly: buttonNumber), let button = Self(rawValue: number), button.rawValue >= Self.middle.rawValue else { return nil }
            self = button
        default: return nil
        }
    }

    var pressEvents: (down: CGEventType, up: CGEventType) {
        switch self {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle, .back, .forward: (.otherMouseDown, .otherMouseUp)
        }
    }
}

/// Owns the session event tap and its nonexclusive HID input listener on the main run loop.
@MainActor final class HostMouseInput {
    /// Attributed physical input. A true handler result claims its system event.
    enum Event {
        case buttonDown(HostMouseDevice, HostControl, timestamp: UInt64, nativeClick: HostMouseClick?)
        case buttonUp(HostMouseDevice, HostControl)
        case motion(HostMouseDevice, dx: Int, dy: Int, timestamp: UInt64)
        case scroll(HostMouseDevice, CGEvent, hidDelta: Int?)
        case deviceRemoved(HostMouseDevice)
        case captureReset
    }

    /// A recognized gesture still owns the pointer until the matching button up.
    enum GestureMotion { case track, suppress }

    /// Startup failures that can leave host actions unavailable without affecting native input.
    enum StartError: LocalizedError {
        case inputMonitoring
        case accessibility
        case posting
        case hid(IOReturn)
        case eventTap

        var errorDescription: String? {
            switch self {
            case .inputMonitoring: "Allow Input Monitoring for OpenSnek to use host actions."
            case .accessibility: "Allow Accessibility for OpenSnek to use host actions."
            case .posting: "macOS has not granted OpenSnek permission to post shortcuts. Reopen OpenSnek after granting Accessibility."
            case .hid(let status): "OpenSnek could not listen for mouse input (\(status))."
            case .eventTap: "OpenSnek could not start its mouse event tap."
            }
        }
    }

    /// A Quartz button event's pair identity, independent of application focus.
    private struct PressKey: Hashable {
        let control: HostControl
        let eventNumber: Int64
        var reservedOwner: HostMouseDevice?
    }

    /// Pre-indexed mouse elements and the USB connection they belong to, if supported.
    private struct HIDMouse {
        let device: IOHIDDevice
        let owner: HostMouseDevice?
        let buttons: [HostControl: [IOHIDElement]]
        let isPointing: Bool
    }

    /// HID elements for one reserved button on an attributed receiver interface.
    private struct ReservedInput {
        let device: IOHIDDevice
        let owner: HostMouseDevice
        let elements: [IOHIDElement]
    }

    /// A short-lived sample of the physical horizontal wheel direction.
    private struct PanSample {
        let owner: HostMouseDevice
        let timestamp: UInt64
        let delta: Int
    }

    /// Both relative axes of a single physical report are evaluated together.
    private struct MotionSample {
        let owner: HostMouseDevice
        let timestamp: UInt64
        var dx = 0
        var dy = 0
    }

    /// The CF callback already runs on the main run loop. This wrapper lends
    /// its object to the main actor synchronously and never stores it past the callback.
    private struct MainRunLoopCallback<Value>: @unchecked Sendable { let value: Value }

    private let hidOptions = IOOptionBits(kIOHIDOptionsTypeNone)
    private static let timebase = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (numerator: UInt64(info.numer), denominator: UInt64(info.denom))
    }()

    var handle: ((Event) -> Bool)?
    var allowsReservedControl: ((HostMouseDevice, HostControl) -> Bool)?
    var shouldCheckNativeButton: ((HostControl) -> Bool)?
    var gestureMotion: ((HostMouseDevice) -> GestureMotion?)?
    var cancelLostPress: ((HostMouseDevice, HostControl) -> Void)?
    var reservedMotionOwners: Set<HostMouseDevice> = []
    var capturesTilt = false
    /// Leave a way to operate the pointer even when its primary button is reassigned.
    static let nativeClickBypass: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand]
    var isRunning: Bool { tap != nil }

    func reservationIdentity(for device: MouseDevice) -> HostMouseDevice? {
        var match: HostMouseDevice?
        for interface in mice.values {
            guard let owner = interface.owner, owner.transport == device.transport, owner.productID == device.product_id, owner.locationID == device.location_id else { continue }
            if let match, match != owner { return nil }
            match = owner
        }
        return match
    }

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var motionTap: CFMachPort?
    private var motionSource: CFRunLoopSource?
    private var motionEnabled = false

    // The high-frequency Quartz stream is needed only to suppress cursor movement during a gesture.
    // HID continues to supply the raw deltas, including motion just before a reserved key arrives.
    func setGestureMotionActive(_ active: Bool) {
        guard active != motionEnabled, let motionTap else { return }
        motionEnabled = active
        CGEvent.tapEnable(tap: motionTap, enable: active)
    }

    private var manager: IOHIDManager?
    private var scopedInputContext: UnsafeMutableRawPointer?
    private var scopedInputDevices: [IOHIDDevice] = []
    private var mice: [UInt64: HIDMouse] = [:]
    private var mouseRegistryIDs: [ObjectIdentifier: UInt64] = [:]
    private var reservedInputs: [HostControl: [ReservedInput]] = [:]
    private var knownSenders: [UInt64: HostMouseDevice] = [:]
    private var rejectedSenders: Set<UInt64> = []
    private var claimed: [PressKey: HostMouseDevice] = [:]
    private var cancelled: [PressKey: HostMouseDevice] = [:]
    private var panSamples: [UInt64: PanSample] = [:]
    private var motion: MotionSample?
    private var motionFlushQueued = false
    private var recentReservedMotion: [MotionSample] = []
    private static let reservedMotionLookback: UInt64 = 30_000_000

    func start() throws {
        guard tap == nil else { return }
        guard CGPreflightListenEventAccess() else { throw StartError.inputMonitoring }
        guard AXIsProcessTrusted() else { throw StartError.accessibility }
        guard CGPreflightPostEventAccess() else { throw StartError.posting }
        let context = Unmanaged.passUnretained(self).toOpaque()
        try openHID(context: context)
        do { try openTap(context: context) } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let motionSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), motionSource, .commonModes) }
        if let motionTap { CFMachPortInvalidate(motionTap) }
        motionTap = nil
        motionSource = nil
        motionEnabled = false
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tapSource = nil
        tap = nil
        closeHID()
        resetCapture(keepPairedReleases: false)
    }

    private func openHID(context: UnsafeMutableRawPointer) throws {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, hidOptions)
        let otherMice = [kIOHIDDeviceUsagePageKey: 1, kIOHIDDeviceUsageKey: 2]
        let usb = HostMouseDevice.usbProductIDs.map { [kIOHIDVendorIDKey: HostMouseDevice.vendorID, kIOHIDProductIDKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(manager, ([otherMice] + usb) as CFArray)
        IOHIDManagerSetInputValueMatchingMultiple(manager, Self.motionElements())
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.addHID, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.removeHID, context)
        let status = IOHIDManagerOpen(manager, hidOptions)
        switch status {
        case kIOReturnSuccess: IOHIDManagerRegisterInputValueCallback(manager, Self.readHID, context)
        case kIOReturnNotPermitted:
            // A privileged interface can fail the whole manager open.
            scopedInputContext = context
            AppLog.warning("HostActions", "Opening all mouse HID interfaces was denied. Using scoped capture with explicit attribution.")
        default: throw StartError.hid(status)
        }
        self.manager = manager
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        if let present = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> { for device in present { register(device) } }
    }

    private func closeHID() {
        for device in scopedInputDevices { closeScopedInput(device) }
        scopedInputDevices.removeAll()
        scopedInputContext = nil
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
            IOHIDManagerClose(manager, hidOptions)
        }
        manager = nil
        mice.removeAll()
        mouseRegistryIDs.removeAll()
        reservedInputs.removeAll()
        knownSenders.removeAll()
        rejectedSenders.removeAll()
    }

    private func openTap(context: UnsafeMutableRawPointer) throws {
        let primary = try makeTap([.otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp], context: context)
        tap = primary.port
        tapSource = primary.source
        let motion = try makeTap([.mouseMoved], context: context)
        motionTap = motion.port
        motionSource = motion.source
        CGEvent.tapEnable(tap: motion.port, enable: false)
        CFRunLoopAddSource(CFRunLoopGetMain(), motion.source, .commonModes)
        CFRunLoopAddSource(CFRunLoopGetMain(), primary.source, .commonModes)
        CGEvent.tapEnable(tap: primary.port, enable: true)
    }

    private func makeTap(_ types: [CGEventType], context: UnsafeMutableRawPointer) throws -> (port: CFMachPort, source: CFRunLoopSource) {
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: Self.readQuartz, userInfo: context) else { throw StartError.eventTap }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            throw StartError.eventTap
        }
        return (tap, source)
    }

    private static let addHID: IOHIDDeviceCallback = { context, result, _, device in
        guard let context, result == kIOReturnSuccess else { return }
        let owner = Unmanaged<HostMouseInput>.fromOpaque(context).takeUnretainedValue()
        let callback = MainRunLoopCallback(value: device)
        MainActor.assumeIsolated { owner.register(callback.value) }
    }

    private static let removeHID: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        let owner = Unmanaged<HostMouseInput>.fromOpaque(context).takeUnretainedValue()
        let callback = MainRunLoopCallback(value: device)
        MainActor.assumeIsolated { owner.unregister(callback.value) }
    }

    private static let readHID: IOHIDValueCallback = { context, result, _, value in
        guard let context, result == kIOReturnSuccess else { return }
        let owner = Unmanaged<HostMouseInput>.fromOpaque(context).takeUnretainedValue()
        let callback = MainRunLoopCallback(value: value)
        MainActor.assumeIsolated { owner.record(callback.value) }
    }

    private static let readQuartz: CGEventTapCallBack = { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let owner = Unmanaged<HostMouseInput>.fromOpaque(context).takeUnretainedValue()
        let callback = MainRunLoopCallback(value: event)
        let suppress = MainActor.assumeIsolated { owner.consume(type, event: callback.value) }
        return suppress ? nil : Unmanaged.passUnretained(event)
    }

    private func register(_ device: IOHIDDevice) {
        let service = IOHIDDeviceGetService(device)
        guard let id = Self.registryID(service), mice[id] == nil else { return }
        var buttons: [HostControl: [IOHIDElement]] = [:]
        for button in HostNativeMouseButton.allCases where !button.control.isPrimaryClick {
            let match = [kIOHIDElementUsagePageKey: 0x09, kIOHIDElementUsageKey: Int(button.rawValue) + 1] as CFDictionary
            if let elements = IOHIDDeviceCopyMatchingElements(device, match, hidOptions) as? [IOHIDElement], !elements.isEmpty { buttons[button.control] = elements }
        }
        let owner = Self.supportedUSBParent(of: service) ?? Self.supportedBluetoothPointingDevice(device, registryID: id)
        let isPointing = Self.hasPointingCollection(device)
        mice[id] = HIDMouse(device: device, owner: owner, buttons: buttons, isPointing: isPointing)
        mouseRegistryIDs[ObjectIdentifier(device)] = id
        knownSenders.removeAll(keepingCapacity: true)
        rejectedSenders.removeAll(keepingCapacity: true)
        guard let owner else { return }
        var hasReservedInput = false
        if owner.transport == .usb {
            for mapping in HostThumbPaddleBinding.usbMappings(productID: owner.productID) {
                let match = [kIOHIDElementUsagePageKey: 0x07, kIOHIDElementUsageKey: mapping.keyboardUsage] as CFDictionary
                if let elements = IOHIDDeviceCopyMatchingElements(device, match, hidOptions) as? [IOHIDElement], !elements.isEmpty {
                    reservedInputs[mapping.control, default: []].append(ReservedInput(device: device, owner: owner, elements: elements))
                    hasReservedInput = true
                }
            }
        }
        if let context = scopedInputContext {
            let pan = [kIOHIDElementUsagePageKey: 0x0C, kIOHIDElementUsageKey: 0x0238] as CFDictionary
            if isPointing || hasReservedInput || (IOHIDDeviceCopyMatchingElements(device, pan, hidOptions) as? [IOHIDElement])?.isEmpty == false { openScopedInput(device, context: context) }
        }
    }

    private func unregister(_ device: IOHIDDevice) {
        if let index = scopedInputDevices.firstIndex(of: device) { closeScopedInput(scopedInputDevices.remove(at: index)) }
        var removedReservedInput = false
        for control in Array(reservedInputs.keys) {
            if let index = reservedInputs[control]?.firstIndex(where: { $0.device == device }) {
                reservedInputs[control]?.remove(at: index)
                removedReservedInput = true
            }
        }
        // Some drivers discard the service before delivering a removal notification.
        if let registryID = mouseRegistryIDs.removeValue(forKey: ObjectIdentifier(device)) ?? mice.first(where: { $0.value.device == device })?.key {
            panSamples.removeValue(forKey: registryID)
            if let mouse = mice.removeValue(forKey: registryID) {
                mouseRegistryIDs.removeValue(forKey: ObjectIdentifier(mouse.device))
                if let owner = mouse.owner, removedReservedInput || mouse.isPointing || !mice.values.contains(where: { $0.owner == owner }) { resetCapture(for: owner) }
            }
        }
        knownSenders.removeAll()
        rejectedSenders.removeAll()
    }

    private static func motionElements() -> CFArray { [[kIOHIDElementUsagePageKey: 1, kIOHIDElementUsageKey: 0x30], [kIOHIDElementUsagePageKey: 1, kIOHIDElementUsageKey: 0x31], [kIOHIDElementUsagePageKey: 0x0C, kIOHIDElementUsageKey: 0x0238]] as CFArray }

    static func hasPointingCollection(_ device: IOHIDDevice) -> Bool {
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]
        return pairs?.contains { $0[kIOHIDDeviceUsagePageKey] == 1 && $0[kIOHIDDeviceUsageKey] == 2 } ?? false
    }

    private func openScopedInput(_ device: IOHIDDevice, context: UnsafeMutableRawPointer) {
        let status = IOHIDDeviceOpen(device, hidOptions)
        guard status == kIOReturnSuccess else {
            AppLog.warning("HostActions", "Opening the matching mouse input interface failed (\(status)).")
            return
        }
        scopedInputDevices.append(device)
        IOHIDDeviceSetInputValueMatchingMultiple(device, Self.motionElements())
        IOHIDDeviceRegisterInputValueCallback(device, Self.readHID, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    private func closeScopedInput(_ device: IOHIDDevice) {
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceClose(device, hidOptions)
    }

    private func record(_ value: IOHIDValue) {
        let wantsMotion = !claimed.isEmpty || !reservedMotionOwners.isEmpty
        guard wantsMotion || capturesTilt else { return }
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let isTilt = page == 0x0C && usage == 0x0238
        guard isTilt ? capturesTilt : wantsMotion && page == 1 && (usage == 0x30 || usage == 0x31) else { return }
        let device = IOHIDElementGetDevice(element)
        guard let id = mouseRegistryIDs[ObjectIdentifier(device)] ?? Self.registryID(IOHIDDeviceGetService(device)), let owner = mice[id]?.owner else { return }
        let gesture = isTilt ? nil : gestureMotion?(owner)
        guard isTilt || gesture == .track || (gesture == nil && reservedMotionOwners.contains(owner)) else { return }
        let delta = IOHIDValueGetIntegerValue(value)
        guard IOHIDElementIsRelative(element), delta != 0 else { return }
        let timestamp = Self.nanoseconds(IOHIDValueGetTimeStamp(value))
        if isTilt {
            panSamples[id] = PanSample(owner: owner, timestamp: timestamp, delta: delta)
        } else {
            let sample = MotionSample(owner: owner, timestamp: timestamp, dx: usage == 0x30 ? delta : 0, dy: usage == 0x31 ? delta : 0)
            if gesture == .track { recordMotion(owner: owner, timestamp: timestamp, dx: sample.dx, dy: sample.dy) } else { retainReservedMotion(sample) }
        }
    }

    private func retainReservedMotion(_ sample: MotionSample) {
        if let index = recentReservedMotion.indices.last, recentReservedMotion[index].timestamp == sample.timestamp, recentReservedMotion[index].owner == sample.owner {
            recentReservedMotion[index].dx += sample.dx
            recentReservedMotion[index].dy += sample.dy
        } else {
            if recentReservedMotion.count >= 64 { recentReservedMotion.removeFirst(32) }
            recentReservedMotion.append(sample)
        }
    }

    private func recoverReservedMotion(for owner: HostMouseDevice, pressedAt timestamp: UInt64) {
        let now = DispatchTime.now().uptimeNanoseconds
        defer { recentReservedMotion.removeAll { $0.owner == owner } }
        guard timestamp > 0, timestamp <= now, gestureMotion?(owner) == .track else { return }
        // The keyboard and mouse interfaces can deliver their callbacks out of order.
        // Only replay the same receiver's recent motion at or after the physical press.
        for sample in recentReservedMotion where sample.owner == owner && sample.timestamp >= timestamp && sample.timestamp <= now && now - sample.timestamp <= Self.reservedMotionLookback {
            guard gestureMotion?(owner) == .track else { break }
            recordMotion(owner: owner, timestamp: sample.timestamp, dx: sample.dx, dy: sample.dy)
        }
    }

    private func recordMotion(owner: HostMouseDevice, timestamp: UInt64, dx: Int, dy: Int) {
        if motion?.timestamp != timestamp || motion?.owner != owner {
            flushMotion()
            motion = MotionSample(owner: owner, timestamp: timestamp)
        }
        motion?.dx += dx
        motion?.dy += dy
        guard !motionFlushQueued else { return }
        motionFlushQueued = true
        Task { @MainActor [weak self] in
            self?.motionFlushQueued = false
            self?.flushMotion()
        }
    }

    private func flushMotion() {
        guard let sample = motion else { return }
        motion = nil
        _ = handle?(.motion(sample.owner, dx: sample.dx, dy: sample.dy, timestamp: sample.timestamp))
    }

    private func consume(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetCapture(keepPairedReleases: true)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if type == .mouseMoved, claimed.isEmpty { return false }
        if type == .scrollWheel, !capturesTilt { return false }
        // Ignore our replay events and events injected by another user process.
        guard event.getIntegerValueField(.eventSourceUserData) != HostMouseOutput.eventMarker, event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return false }
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged: return consumeButton(type, event: event)
        case .keyDown, .keyUp: return consumeReservedButton(type, event: event)
        case .mouseMoved:
            guard let owner = eventOwner(event) else { return false }
            return gestureMotion?(owner) != nil
        case .scrollWheel: return consumeTilt(event)
        default: return false
        }
    }

    private func consumeButton(_ type: CGEventType, event: CGEvent) -> Bool {
        guard let button = HostNativeMouseButton(type: type, buttonNumber: event.getIntegerValueField(.mouseEventButtonNumber)) else { return false }
        let control = button.control
        if type == button.pressEvents.down {
            if shouldCheckNativeButton?(control) == false, !claimed.keys.contains(where: { $0.control == control }), !cancelled.keys.contains(where: { $0.control == control }) { return false }
            if button == .left, event.flags.contains(Self.nativeClickBypass) { return false }
            return consumeDown(PressKey(control: control, eventNumber: event.getIntegerValueField(.mouseEventNumber)), event: event)
        }
        guard !claimed.isEmpty || !cancelled.isEmpty else { return false }
        let key = PressKey(control: control, eventNumber: event.getIntegerValueField(.mouseEventNumber))
        let released = type == button.pressEvents.up
        // Never use the global button number to claim another mouse's release.
        if let owner = cancelled[key] {
            if let direct = senderID(event), eventOwner(event, sender: direct) != owner { return false }
            if released { cancelled.removeValue(forKey: key) }
            return true
        }
        guard let owner = claimed[key] else {
            // Quartz only promises to pair down/up event numbers. Some drags have a
            // different number, so require their own sender before suppressing them.
            guard !released, !claimed.isEmpty, let sender = eventOwner(event) else { return false }
            return claimed.contains { $0.key.control == control && $0.value == sender }
        }
        if let direct = senderID(event), eventOwner(event, sender: direct) != owner { return false }
        if released {
            flushMotion()
            claimed.removeValue(forKey: key)
            _ = handle?(.buttonUp(owner, owner.physicalControl(for: control)))
        }
        return true
    }

    private func consumeReservedButton(_ type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard let control = HostThumbPaddleBinding.control(forVirtualKey: code) else { return false }
        let down = type == .keyDown
        let repeating = down && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let owner: HostMouseDevice
        let unattributedTimestamp: UInt64?
        if let sender = senderID(event) {
            guard let attributed = eventOwner(event, sender: sender), attributed.transport == .usb, HostThumbPaddleBinding.virtualKey(for: control, productID: attributed.productID) == code else { return false }
            owner = attributed
            unattributedTimestamp = nil
        } else {
            let current = reservedSource(for: control, virtualKey: code, eventTimestamp: event.timestamp, pressed: down)
            let source = current ?? (repeating ? reservedSource(for: control, virtualKey: code, eventTimestamp: nil, pressed: true) : nil)
            guard let source else { return false }
            owner = source.owner
            unattributedTimestamp = source.timestamp
        }
        // Reserved keyboards have no Quartz mouse event number for pairing.
        let key = PressKey(control: control, eventNumber: code, reservedOwner: owner)
        if !down {
            if claimed[key] != nil {
                flushMotion()
                claimed.removeValue(forKey: key)
                _ = handle?(.buttonUp(owner, control))
                return true
            }
            return cancelled.removeValue(forKey: key) != nil
        }
        if repeating { return claimed[key] != nil || cancelled[key] != nil }
        if claimed.removeValue(forKey: key) != nil { cancelLostPress?(owner, control) }
        if cancelled.removeValue(forKey: key) != nil, allowsReservedControl?(owner, control) != true {
            // Suppress the stale calibrated marker until its replacement pair ends.
            cancelled[key] = owner
            return true
        }
        guard allowsReservedControl?(owner, control) == true else { return false }
        let physicalTimestamp = unattributedTimestamp == nil && reservedMotionOwners.contains(owner) ? reservedSource(for: control, virtualKey: code, eventTimestamp: event.timestamp, pressed: true, owner: owner)?.timestamp : nil
        let pressTimestamp = unattributedTimestamp ?? physicalTimestamp ?? event.timestamp
        _ = handle?(.buttonDown(owner, control, timestamp: pressTimestamp, nativeClick: nil))
        claimed[key] = owner
        if gestureMotion?(owner) == .track { recoverReservedMotion(for: owner, pressedAt: pressTimestamp) }
        return true
    }

    private func reservedSource(for control: HostControl, virtualKey: Int64, eventTimestamp: UInt64?, pressed: Bool, owner: HostMouseDevice? = nil) -> (owner: HostMouseDevice, timestamp: UInt64)? {
        var source: (owner: HostMouseDevice, timestamp: UInt64)?
        for input in reservedInputs[control] ?? [] where (owner == nil || input.owner == owner) && HostThumbPaddleBinding.virtualKey(for: control, productID: input.owner.productID) == virtualKey {
            for element in input.elements {
                guard let value = cachedHIDValue(input.device, element), (IOHIDValueGetIntegerValue(value) != 0) == pressed else { continue }
                let timestamp = Self.nanoseconds(IOHIDValueGetTimeStamp(value))
                if let eventTimestamp, !near(eventTimestamp, timestamp, tolerance: 20_000_000) { continue }
                guard source == nil || source?.owner == input.owner else { return nil }
                source = (input.owner, min(source?.timestamp ?? timestamp, timestamp))
            }
        }
        return source
    }

    private func consumeDown(_ key: PressKey, event: CGEvent) -> Bool {
        guard key.eventNumber != 0 else { return false }
        let owner: HostMouseDevice?
        if let sender = senderID(event) {
            owner = eventOwner(event, sender: sender)
        } else {
            // macOS sometimes omits the sender on extra buttons. Only current,
            // recent HID state from one device can substitute for that identity.
            owner = uniquelyPressed(key.control, eventTimestamp: event.timestamp)
        }
        guard let owner else { return false }
        // If a release was lost, a fresh press of this exact button replaces it.
        let control = owner.physicalControl(for: key.control)
        if let stale = claimed.first(where: { $0.key.reservedOwner == nil && $0.key.control == key.control && $0.value == owner }) {
            claimed.removeValue(forKey: stale.key)
            cancelLostPress?(owner, control)
        }
        cancelled = cancelled.filter { $0.key.control != key.control || $0.value != owner }
        guard handle?(.buttonDown(owner, control, timestamp: event.timestamp, nativeClick: HostMouseClick(event))) == true else { return false }
        claimed[key] = owner
        return true
    }

    private func uniquelyPressed(_ control: HostControl, eventTimestamp: UInt64) -> HostMouseDevice? {
        // An unknown device's input may be invisible in scoped mode.
        guard scopedInputContext == nil else { return nil }
        var owner: HostMouseDevice?
        var earliestTimestamp: UInt64?
        for mouse in mice.values {
            for element in mouse.buttons[control] ?? [] {
                guard let value = cachedHIDValue(mouse.device, element), IOHIDValueGetIntegerValue(value) != 0 else { continue }
                guard let candidate = mouse.owner, owner == nil || owner == candidate else { return nil }
                owner = candidate
                let timestamp = Self.nanoseconds(IOHIDValueGetTimeStamp(value))
                earliestTimestamp = min(earliestTimestamp ?? timestamp, timestamp)
            }
        }
        guard let earliestTimestamp, near(eventTimestamp, earliestTimestamp, tolerance: 20_000_000) else { return nil }
        return owner
    }

    private func cachedHIDValue(_ device: IOHIDDevice, _ element: IOHIDElement) -> IOHIDValue? {
        withUnsafeTemporaryAllocation(of: Unmanaged<IOHIDValue>.self, capacity: 1) { buffer in
            guard let result = buffer.baseAddress, IOHIDDeviceGetValueWithOptions(device, element, result, IOHIDDeviceGetValueOptions.withoutUpdate.rawValue) == kIOReturnSuccess else { return nil }
            return result.pointee.takeUnretainedValue()
        }
    }

    private func consumeTilt(_ event: CGEvent) -> Bool {
        guard WheelTilt.isDiscreteHorizontal(event), let owner = eventOwner(event) else { return false }
        var match: UInt64?
        for (id, sample) in panSamples where sample.owner == owner && near(event.timestamp, sample.timestamp, tolerance: 20_000_000) {
            guard match == nil else { return false }
            match = id
        }
        let delta = match.flatMap { panSamples.removeValue(forKey: $0)?.delta }
        // Shift + a vertical wheel can also look like a horizontal Quartz event.
        guard delta != nil || !event.flags.contains(.maskShift) else { return false }
        return handle?(.scroll(owner, event, hidDelta: delta)) == true
    }

    private func senderID(_ event: CGEvent) -> UInt64? {
        // Quartz's sender field is not a documented source identifier. A registry
        // entry must resolve to the exact supported device before we claim it.
        guard let field = CGEventField(rawValue: 87) else { return nil }
        let raw = event.getIntegerValueField(field)
        return raw > 0 ? UInt64(raw) : nil
    }

    private func eventOwner(_ event: CGEvent, sender: UInt64? = nil) -> HostMouseDevice? {
        guard let id = sender ?? senderID(event) else { return nil }
        if let mouse = mice[id] { return mouse.owner }
        if let owner = knownSenders[id] { return owner }
        guard !rejectedSenders.contains(id) else { return nil }
        let senderService = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard senderService != IO_OBJECT_NULL else {
            rejectSender(id)
            return nil
        }
        defer { IOObjectRelease(senderService) }
        guard let owner = registeredPointingAncestor(of: senderService) ?? Self.supportedUSBParent(of: senderService), mice.values.contains(where: { $0.owner == owner }) else {
            rejectSender(id)
            return nil
        }
        if knownSenders.count >= 128 { knownSenders.removeAll(keepingCapacity: true) }
        knownSenders[id] = owner
        return owner
    }

    private func rejectSender(_ id: UInt64) {
        if rejectedSenders.count >= 128 { rejectedSenders.removeAll(keepingCapacity: true) }
        rejectedSenders.insert(id)
    }

    static func supportedUSBParent(of service: io_registry_entry_t) -> HostMouseDevice? {
        guard service != IO_OBJECT_NULL else { return nil }
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<12 {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 {
                guard Self.intProperty(entry, "idVendor") == HostMouseDevice.vendorID, let product = Self.intProperty(entry, "idProduct"), HostMouseDevice.usbProductIDs.contains(product), let location = Self.intProperty(entry, "locationID"), let registry = Self.registryID(entry) else { return nil }
                return HostMouseDevice(productID: product, locationID: location, registryID: registry, transport: .usb)
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(entry)
            entry = parent
        }
        return nil
    }

    private func registeredPointingAncestor(of service: io_registry_entry_t) -> HostMouseDevice? {
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<12 {
            if let id = Self.registryID(entry), let owner = mice[id]?.owner { return owner }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(entry)
            entry = parent
        }
        return nil
    }

    private static func supportedBluetoothPointingDevice(_ device: IOHIDDevice, registryID: UInt64) -> HostMouseDevice? {
        guard hasPointingCollection(device), (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)?.localizedCaseInsensitiveContains("Bluetooth") == true, let vendor = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue,
            [HostMouseDevice.vendorID, HostMouseDevice.bluetoothVendorID].contains(vendor), let product = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue, HostMouseDevice.bluetoothProductIDs.contains(product)
        else { return nil }
        let location = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.intValue ?? 0
        return HostMouseDevice(productID: product, locationID: location, registryID: registryID, transport: .bluetooth)
    }

    private static func intProperty(_ service: io_registry_entry_t, _ key: String) -> Int? { (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue }

    private static func registryID(_ service: io_registry_entry_t) -> UInt64? {
        guard service != IO_OBJECT_NULL else { return nil }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? id : nil
    }

    static func nanoseconds(_ timestamp: UInt64) -> UInt64 {
        let (numerator, denominator) = timebase
        guard denominator != 0 else { return 0 }
        return timestamp / denominator * numerator + timestamp % denominator * numerator / denominator
    }

    private func near(_ first: UInt64, _ second: UInt64, tolerance: UInt64) -> Bool {
        guard first != 0, second != 0 else { return false }
        return max(first, second) - min(first, second) <= tolerance
    }

    private func resetCapture(keepPairedReleases: Bool) {
        if keepPairedReleases { keepPairedReleasesFor(claimed) } else { cancelled.removeAll() }
        claimed.removeAll()
        panSamples.removeAll()
        motion = nil
        recentReservedMotion.removeAll(keepingCapacity: true)
        _ = handle?(.captureReset)
    }

    private func resetCapture(for owner: HostMouseDevice) {
        let lost = claimed.filter { $0.value == owner }
        keepPairedReleasesFor(lost)
        for key in lost.keys { claimed.removeValue(forKey: key) }
        if motion?.owner == owner { motion = nil }
        recentReservedMotion.removeAll { $0.owner == owner }
        reservedMotionOwners.remove(owner)
        _ = handle?(.deviceRemoved(owner))
    }

    private func keepPairedReleasesFor(_ presses: [PressKey: HostMouseDevice]) {
        guard !presses.isEmpty else { return }
        // A removed device may never deliver its paired releases.
        if cancelled.count + presses.count > 128 { cancelled.removeAll(keepingCapacity: true) }
        cancelled.merge(presses) { _, new in new }
    }
}
