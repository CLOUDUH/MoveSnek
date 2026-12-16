// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import ApplicationServices
import Carbon
import Foundation
import IOKit.hid
import OpenSnekCore
import OpenSnekHardware

/// Confirms that a temporary paddle marker reaches both HID and the user's Quartz session.
@MainActor enum HostThumbPaddleProbe {
    static func verify(at device: MouseDevice, mapping: HostThumbPaddleBinding.Mapping) async throws {
        guard HostThumbPaddleBinding.mapping(for: mapping.control, device: device)?.slot == mapping.slot else { throw Failure.unsupported }
        guard CGPreflightListenEventAccess() else { throw Failure.inputMonitoring }
        guard !IsSecureEventInputEnabled() else { throw Failure.secureInput }
        let session = Session(mapping: mapping)
        defer { session.stop() }
        try session.start(for: device)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(16)
        while clock.now < deadline {
            try Task.checkCancellation()
            if session.reportVerification() { return }
            try await clock.sleep(for: .milliseconds(40))
        }
        if session.reportVerification() { return }
        throw Failure.missingPair(raw: session.rawPairs.count, quartz: session.quartzPairs.count, middle: session.sawMiddle, mapping: mapping)
    }

    /// Failure details distinguish a missing hardware marker from a missing Quartz event.
    private enum Failure: LocalizedError {
        case unsupported
        case inputMonitoring
        case secureInput
        case missingReceiver
        case inputOpen
        case keyboardOpen
        case quartzTap
        case missingPair(raw: Int, quartz: Int, middle: Bool, mapping: HostThumbPaddleBinding.Mapping)

        var errorDescription: String? {
            switch self {
            case .unsupported: "This button cannot be calibrated through the selected connection."
            case .inputMonitoring: "Allow Input Monitoring for OpenSnek before calibrating this button."
            case .secureInput: "macOS Secure Input is active. Close any password prompt or temporarily disable Secure Keyboard Entry in your terminal, then retry calibration."
            case .missingReceiver: "The selected mouse's input interfaces are no longer available."
            case .inputOpen: "OpenSnek could not open an input interface for the selected mouse."
            case .keyboardOpen: "OpenSnek could not listen to the selected mouse's keyboard interfaces. Check Input Monitoring and reopen OpenSnek."
            case .quartzTap: "macOS did not allow OpenSnek to observe the reserved key during calibration."
            case let .missingPair(raw, quartz, middle, mapping):
                if raw > 0 {
                    "The receiver reported the reserved \(mapping.keyName) key, but macOS did not deliver a matching press and release."
                } else if middle {
                    "The receiver reported the scroll wheel click. It did not report a complete \(mapping.keyName) press and release from the \(mapping.control.label)."
                } else if quartz > 0 {
                    "macOS reported \(mapping.keyName), but OpenSnek could not match it to the selected receiver."
                } else {
                    "OpenSnek did not receive a complete press and release. Try again and press the \(mapping.control.label), then the scroll wheel once."
                }
            }
        }
    }

    /// Both callback sources use the main CF run loop and borrow each event synchronously.
    private struct CallbackValue<Value>: @unchecked Sendable { let value: Value }

    /// Hardware and Quartz timestamps are compared in monotonic nanoseconds.
    private struct Pair {
        let down: UInt64
        let up: UInt64

        func matches(_ other: Pair) -> Bool { Self.near(down, other.down) && Self.near(up, other.up) }

        static func near(_ first: UInt64, _ second: UInt64) -> Bool { first != 0 && second != 0 && max(first, second) - min(first, second) <= 20_000_000 }
    }

    /// A Quartz pair with positive source attribution on both edges.
    private struct QuartzPair {
        let times: Pair
        let directSender: Bool
    }

    /// Keyboard elements indexed before calibration so the event tap can check current HID state.
    private struct KeyboardInput {
        let device: IOHIDDevice
        let markers: [IOHIDElement]
    }

    /// Owns passive observer registrations for one calibration window.
    @MainActor private final class Session {
        private let options = IOOptionBits(kIOHIDOptionsTypeNone)
        private static let keyboardPage = Int(kHIDPage_KeyboardOrKeypad)
        private let mapping: HostThumbPaddleBinding.Mapping

        init(mapping: HostThumbPaddleBinding.Mapping) { self.mapping = mapping }
        private var manager: IOHIDManager?
        private var devices: [IOHIDDevice] = []
        private var registryIDs: Set<UInt64> = []
        private var usbParents: Set<UInt64> = []
        private var keyboards: [KeyboardInput] = []
        private var tap: CFMachPort?
        private var tapSource: CFRunLoopSource?
        private var rawDown: [UInt64: UInt64] = [:]
        private var quartzDown: (timestamp: UInt64, sender: UInt64?)?
        private var hasKeyboardInput = false
        private(set) var rawPairs: [Pair] = []
        private(set) var quartzPairs: [QuartzPair] = []
        private(set) var sawMiddle = false

        func reportVerification() -> Bool {
            guard let match = quartzPairs.first(where: { quartz in rawPairs.contains { $0.matches(quartz.times) } }) else { return false }
            AppLog.info("HostActions", "\(mapping.control.label) calibration observed a complete \(mapping.keyName) pair (Quartz source: \(match.directSender ? "receiver" : "matched HID timestamps")).")
            return true
        }

        func start(for target: MouseDevice) throws {
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, options)
            self.manager = manager
            IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: target.vendor_id, kIOHIDProductIDKey: target.product_id, kIOHIDLocationIDKey: target.location_id] as CFDictionary)
            guard let matches = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, !matches.isEmpty else { throw Failure.missingReceiver }
            let context = Unmanaged.passUnretained(self).toOpaque()
            for device in matches { register(device, target: target, context: context) }
            guard !devices.isEmpty else { throw Failure.inputOpen }
            guard hasKeyboardInput else { throw Failure.keyboardOpen }
            try openTap(context: context)
        }

        func stop() {
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
            if let tap { CFMachPortInvalidate(tap) }
            tap = nil
            tapSource = nil
            for device in devices {
                IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
                IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
                IOHIDDeviceClose(device, options)
            }
            devices.removeAll()
            manager = nil
        }

        private func register(_ device: IOHIDDevice, target: MouseDevice, context: UnsafeMutableRawPointer) {
            let usagePairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]
            let isKeyboard = usagePairs?.contains { $0[kIOHIDDeviceUsagePageKey] == 1 && $0[kIOHIDDeviceUsageKey] == 6 } ?? false
            let isMouse = HostMouseInput.hasPointingCollection(device)
            guard isKeyboard || isMouse else { return }
            guard let registryID = USBHIDSupport.registryEntryID(device), let parent = HostMouseInput.supportedUSBParent(of: IOHIDDeviceGetService(device)), parent.productID == target.product_id, parent.locationID == target.location_id, IOHIDDeviceOpen(device, options) == kIOReturnSuccess else {
                return
            }
            devices.append(device)
            registryIDs.insert(registryID)
            usbParents.insert(parent.registryID)
            var elements: [[String: Int]] = []
            if isKeyboard {
                hasKeyboardInput = true
                let match = [kIOHIDElementUsagePageKey: Self.keyboardPage, kIOHIDElementUsageKey: mapping.keyboardUsage]
                elements.append(match)
                let markers = IOHIDDeviceCopyMatchingElements(device, match as CFDictionary, options) as? [IOHIDElement] ?? []
                keyboards.append(KeyboardInput(device: device, markers: markers))
            }
            if isMouse { elements.append([kIOHIDElementUsagePageKey: 0x09, kIOHIDElementUsageKey: 3]) }
            IOHIDDeviceSetInputValueMatchingMultiple(device, elements as CFArray)
            IOHIDDeviceRegisterInputValueCallback(device, Self.hidCallback, context)
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        }

        private func openTap(context: UnsafeMutableRawPointer) throws {
            let events = [CGEventType.keyDown, .keyUp]
            let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: Self.quartzCallback, userInfo: context) else { throw Failure.quartzTap }
            self.tap = tap
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { throw Failure.quartzTap }
            tapSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        private static let hidCallback: IOHIDValueCallback = { context, result, _, value in
            guard let context, result == kIOReturnSuccess else { return }
            let receiver = Unmanaged<Session>.fromOpaque(context).takeUnretainedValue()
            let borrowed = CallbackValue(value: value)
            MainActor.assumeIsolated { receiver.record(borrowed.value) }
        }

        private static let quartzCallback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                let receiver = Unmanaged<Session>.fromOpaque(context).takeUnretainedValue()
                let borrowed = CallbackValue(value: event)
                MainActor.assumeIsolated { receiver.record(type, event: borrowed.value) }
            }
            return Unmanaged.passUnretained(event)
        }

        private func record(_ value: IOHIDValue) {
            let element = IOHIDValueGetElement(value)
            guard let registryID = USBHIDSupport.registryEntryID(IOHIDElementGetDevice(element)), registryIDs.contains(registryID) else { return }
            let pressed = IOHIDValueGetIntegerValue(value) != 0
            let usagePage = Int(IOHIDElementGetUsagePage(element))
            let usage = Int(IOHIDElementGetUsage(element))
            if usagePage == 0x09, usage == 3, pressed { sawMiddle = true }
            guard usagePage == Self.keyboardPage, usage == mapping.keyboardUsage else { return }
            let timestamp = HostMouseInput.nanoseconds(IOHIDValueGetTimeStamp(value))
            if pressed { if rawDown[registryID] == nil { rawDown[registryID] = timestamp } } else if let start = rawDown.removeValue(forKey: registryID), start < timestamp { append(Pair(down: start, up: timestamp), to: &rawPairs) }
        }

        private func record(_ type: CGEventType, event: CGEvent) {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                quartzDown = nil
                if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return
            }
            guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0, event.getIntegerValueField(.keyboardEventKeycode) == mapping.virtualKey else { return }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            let sender = senderID(event)
            guard sourceMatchesWhenKnown(sender) else { return }
            // A senderless pair must also be attributable by the same cached
            // HID check used by the runtime capture, not just callback order.
            if sender == nil, !hasCurrentMarker(pressed: type == .keyDown, at: event.timestamp) { return }
            if type == .keyDown {
                quartzDown = (event.timestamp, sender)
            } else if type == .keyUp, let start = quartzDown {
                quartzDown = nil
                guard start.timestamp < event.timestamp, start.sender == nil || sender == nil || start.sender == sender else { return }
                let pair = QuartzPair(times: Pair(down: start.timestamp, up: event.timestamp), directSender: start.sender != nil && sender != nil)
                append(pair, to: &quartzPairs)
            }
        }

        private func senderID(_ event: CGEvent) -> UInt64? {
            guard let field = CGEventField(rawValue: 87) else { return nil }
            let id = event.getIntegerValueField(field)
            return id > 0 ? UInt64(id) : nil
        }

        private func sourceMatchesWhenKnown(_ sender: UInt64?) -> Bool {
            guard let sender else { return true }
            if registryIDs.contains(sender) { return true }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
            guard service != IO_OBJECT_NULL else { return false }
            defer { IOObjectRelease(service) }
            return HostMouseInput.supportedUSBParent(of: service).map { usbParents.contains($0.registryID) } ?? false
        }

        private func hasCurrentMarker(pressed: Bool, at timestamp: UInt64) -> Bool {
            keyboards.contains { keyboard in
                keyboard.markers.contains { element in
                    withUnsafeTemporaryAllocation(of: Unmanaged<IOHIDValue>.self, capacity: 1) { buffer in
                        guard let value = buffer.baseAddress, IOHIDDeviceGetValueWithOptions(keyboard.device, element, value, IOHIDDeviceGetValueOptions.withoutUpdate.rawValue) == kIOReturnSuccess else { return false }
                        let observed = value.pointee.takeUnretainedValue()
                        let time = HostMouseInput.nanoseconds(IOHIDValueGetTimeStamp(observed))
                        return (IOHIDValueGetIntegerValue(observed) != 0) == pressed && Pair.near(time, timestamp)
                    }
                }
            }
        }

        private func append<T>(_ pair: T, to pairs: inout [T]) {
            if pairs.count == 8 { pairs.removeFirst() }
            pairs.append(pair)
        }
    }
}
