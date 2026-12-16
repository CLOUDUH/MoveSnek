// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import IOKit.hid

/// Reads or changes the K780's onboard function row through a Unifying receiver.
/// OpenLogi's FnInversion implementation provides the wire semantics. No key events are observed.
public enum LogitechK780FunctionKeys {
    private static let queue = DispatchQueue(label: "open.snek.logitech-fn-lock", qos: .userInitiated)
    public static let receiverMatch = [kIOHIDVendorIDKey: 0x046D, kIOHIDProductIDKey: 0xC52B, kIOHIDPrimaryUsagePageKey: 0xFF00, kIOHIDPrimaryUsageKey: 1]

    /// A validated wireless-status endpoint on one receiver.
    public struct WakeSource: Sendable {
        public let receiverID: UInt64
        public let slot: UInt8
        public let featureIndex: UInt8?
        fileprivate let inversion: InversionEndpoint?
    }

    /// A user-requested snapshot. The K780 reports battery levels in coarse steps.
    public struct Status: Sendable {
        public let usesStandardKeys: Bool
        public let batteryPercent: Int?
    }

    /// The live Fn Lock state and optional reconnection metadata.
    private struct KeyState: Sendable {
        let usesStandardKeys: Bool?
        let wakeSource: WakeSource?
        var batteryPercent: Int?
    }

    public static func readStatus() async throws -> Status {
        let state = try await query(desired: nil, readBattery: true)
        guard let standard = state.usesStandardKeys else { throw Failure.offline }
        return Status(usesStandardKeys: standard, batteryPercent: state.batteryPercent)
    }

    public static func read() async throws -> Bool {
        guard let state = try await query(desired: nil).usesStandardKeys else { throw Failure.offline }
        return state
    }

    static func batteryPercent(from report: [UInt8]) -> Int? {
        guard report.count >= 3, (1...100).contains(report[0]), report[2] == 0 else { return nil }
        return Int(report[0])
    }

    public static func set(_ useFunctionKeys: Bool) async throws -> Bool {
        guard let state = try await query(desired: useFunctionKeys).usesStandardKeys else { throw Failure.offline }
        return state
    }

    public static func applyStandardKeysWhileEnabled(knownSource: WakeSource?, _ stillEnabled: @escaping @Sendable () -> Bool) async throws -> WakeSource? { try await query(desired: true, requestWakeSource: true, knownSource: knownSource, stillEnabled: stillEnabled).wakeSource }

    private static func query(desired: Bool?, readBattery: Bool = false, requestWakeSource: Bool = false, knownSource: WakeSource? = nil, stillEnabled: @escaping @Sendable () -> Bool = { true }) async throws -> KeyState {
        try await withCheckedThrowingContinuation { continuation in queue.async { continuation.resume(with: Result { try transact(desired: desired, readBattery: readBattery, requestWakeSource: requestWakeSource, knownSource: knownSource, stillEnabled: stillEnabled) }) } }
    }

    private static func transact(desired: Bool?, readBattery: Bool, requestWakeSource: Bool, knownSource: WakeSource?, stillEnabled: () -> Bool) throws -> KeyState {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, Channel.options)
        IOHIDManagerSetDeviceMatching(manager, receiverMatch as CFDictionary)
        let matches = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter { device in receiverMatch.allSatisfy { USBHIDSupport.intProperty(device, key: $0.key as CFString) == $0.value } }
        guard let receiver = matches.first else { throw Failure.noReceiver }
        guard matches.count == 1 else { throw Failure.multipleReceivers }
        let channel = Channel(receiver)
        return try channel.withReports {
            if let knownSource, USBHIDSupport.registryEntryID(receiver) == knownSource.receiverID, let result = try channel.verifyKnown(knownSource) { return result }
            let slot = try channel.uniqueKeyboardSlot()
            do {
                let inversion = try channel.inversionFeature(slot: slot)
                let state = try channel.updateInversion(inversion, slot: slot, desired: desired, stillEnabled: stillEnabled)
                let source = requestWakeSource ? channel.resolveWakeSource(slot: slot, inversion: inversion) : nil
                // Only a UI read requests battery data. A missing battery feature must never block Fn Lock.
                let battery = readBattery ? try? channel.readBattery(slot: slot) : nil
                return KeyState(usesStandardKeys: state, wakeSource: source, batteryPercent: battery)
            } catch Failure.offline where requestWakeSource { return KeyState(usesStandardKeys: nil, wakeSource: channel.resolveWakeSource(slot: slot, inversion: nil)) }
        }
    }

    /// Fn-inversion capabilities in descending order of preference.
    fileprivate enum Inversion: UInt16, CaseIterable, Sendable {
        case multiHost = 0x40A3
        case singleHost = 0x40A2
        case legacy = 0x40A0
    }

    /// The Fn-inversion endpoint verified on the paired keyboard.
    fileprivate struct InversionEndpoint: Sendable {
        let type: Inversion
        let index: UInt8
    }

    /// Errors shown alongside the keyboard control.
    private enum Failure: LocalizedError {
        case noReceiver, multipleReceivers, noKeyboard, multipleKeyboards, permissions, offline, unsupported, unexpectedReply, writeNotConfirmed
        case connection(IOReturn)
        case rejected(UInt8)

        var errorDescription: String? {
            switch self {
            case .noReceiver: "Connect the Logitech K780 through its Unifying USB receiver."
            case .multipleReceivers: "More than one supported Logitech receiver is connected. Leave only the K780’s receiver connected to change its function keys."
            case .noKeyboard: "No Logitech K780 was found on the connected Unifying receiver."
            case .multipleKeyboards: "More than one K780 is paired to this receiver. The target is ambiguous."
            case .permissions: "Allow Input Monitoring for OpenSnek to access the Logitech receiver."
            case .offline: "The receiver or K780 didn’t answer. Wake the keyboard on this Mac’s Easy-Switch channel and try again."
            case .unsupported: "The K780 did not advertise a supported Fn Lock feature."
            case .unexpectedReply: "The Logitech receiver returned an unexpected Fn Lock response."
            case .writeNotConfirmed: "The keyboard did not confirm the requested function-key setting."
            case .connection(let status): "The Logitech receiver could not be accessed (\(status))."
            case .rejected(let code): "The Logitech receiver rejected the request (code \(code))."
            }
        }
    }

    /// Expected response address and transaction identity.
    private struct Request {
        let address: UInt8
        let feature: UInt8
        let function: UInt8
        var selector: UInt8?

        func matches(_ report: [UInt8]) -> Bool {
            guard report.count == 7 || report.count == 20, report[0] == (report.count == 7 ? 0x10 : 0x11), report[1] == address else { return false }
            if report[2] == feature, report[3] == function { return selector == nil || selector == report[4] }
            let errorMarker: UInt8 = address == 0xFF ? 0x8F : 0xFF
            return report[2] == errorMarker && report[3] == feature && report[4] == function
        }
    }

    /// A nonexclusive HID++ transaction with bounded waits on the serial queue's run loop.
    private final class Channel {
        static let options = IOOptionBits(kIOHIDOptionsTypeNone)
        let device: IOHIDDevice
        private var reply: [UInt8]?
        private var expected: Request?
        private var nextSoftwareID: UInt8 = .random(in: 2...14)

        init(_ device: IOHIDDevice) { self.device = device }

        func withReports<Value>(_ operation: () throws -> Value) throws -> Value {
            guard let runLoop = CFRunLoopGetCurrent() else { throw Failure.unexpectedReply }
            let status = IOHIDDeviceOpen(device, Self.options)
            if status == kIOReturnNotPermitted { throw Failure.permissions }
            guard status == kIOReturnSuccess else { throw Failure.connection(status) }
            return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { buffer in
                guard let base = buffer.baseAddress else { throw Failure.unexpectedReply }
                IOHIDDeviceRegisterInputReportCallback(device, base, buffer.count, Self.observe, Unmanaged.passUnretained(self).toOpaque())
                IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
                defer {
                    IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
                    IOHIDDeviceClose(device, Self.options)
                }
                return try operation()
            }
        }

        private static let observe: IOHIDReportCallback = { context, result, _, type, _, report, count in
            guard let context, result == kIOReturnSuccess, type == kIOHIDReportTypeInput, count == 7 || count == 20 else { return }
            let channel = Unmanaged<Channel>.fromOpaque(context).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: count))
            guard channel.expected?.matches(bytes) == true, channel.reply == nil else { return }
            channel.reply = bytes
        }

        /// The pairing register identifies the physical device before any per-slot command.
        func isK780(pairedIn slot: UInt8) throws -> Bool {
            let index = 0x20 + slot - 1
            do {
                let data = try send(.init(address: 0xFF, feature: 0x83, function: 0xB5, selector: index), arguments: [index], long: false)
                guard data.count >= 8 else { throw Failure.unexpectedReply }
                return data[3] == 0x40 && data[4] == 0x5B && data[7] & 0x0F == 1
            } catch Failure.rejected(let code) where [0x02, 0x03, 0x08].contains(code) {
                // The C52B returns invalid-value (0x03) for an empty pairing slot.
                return false
            }
        }

        func uniqueKeyboardSlot() throws -> UInt8 {
            let slots = try (UInt8(1)...6).filter { try isK780(pairedIn: $0) }
            guard let slot = slots.first else { throw Failure.noKeyboard }
            guard slots.count == 1 else { throw Failure.multipleKeyboards }
            return slot
        }

        func verifyKnown(_ source: WakeSource) throws -> KeyState? {
            guard try isK780(pairedIn: source.slot), let inversion = source.inversion else { return nil }
            do {
                // Routine checks only read the pairing record and current state. Any write
                // takes the full discovery path again to reject an ambiguous pairing.
                guard try readInversion(inversion, slot: source.slot) else { return nil }
                return KeyState(usesStandardKeys: true, wakeSource: source)
            } catch Failure.offline { return KeyState(usesStandardKeys: nil, wakeSource: source) } catch Failure.rejected { return nil }
        }

        func inversionFeature(slot: UInt8) throws -> InversionEndpoint {
            for type in Inversion.allCases { if let feature = try featureIndex(type.rawValue, slot: slot) { return InversionEndpoint(type: type, index: feature) } }
            throw Failure.unsupported
        }

        private func featureIndex(_ id: UInt16, slot: UInt8) throws -> UInt8? {
            let reply = try call(slot: slot, feature: 0, function: 0, arguments: [UInt8(id >> 8), UInt8(truncatingIfNeeded: id)])
            return reply[0] == 0 ? nil : reply[0]
        }

        func updateInversion(_ feature: InversionEndpoint, slot: UInt8, desired: Bool?, stillEnabled: () -> Bool) throws -> Bool {
            let state = try readInversion(feature, slot: slot)
            guard let desired, desired != state else { return state }
            guard stillEnabled() else { throw CancellationError() }
            try writeInversion(desired, feature: feature, slot: slot)
            let confirmed = try readInversion(feature, slot: slot)
            guard confirmed == desired else { throw Failure.writeNotConfirmed }
            return confirmed
        }

        func resolveWakeSource(slot: UInt8, inversion: InversionEndpoint?) -> WakeSource? {
            guard let receiverID = USBHIDSupport.registryEntryID(device) else { return nil }
            let featureIndex = inversion == nil ? nil : try? featureIndex(0x1D4B, slot: slot)
            return WakeSource(receiverID: receiverID, slot: slot, featureIndex: featureIndex, inversion: inversion)
        }

        func readBattery(slot: UInt8) throws -> Int? {
            guard let index = try featureIndex(0x1000, slot: slot) else { return nil }
            return try batteryPercent(from: call(slot: slot, feature: index, function: 0, arguments: []))
        }

        func readInversion(_ feature: InversionEndpoint, slot: UInt8) throws -> Bool {
            let isMultiHost = feature.type == .multiHost
            let reply = try call(slot: slot, feature: feature.index, function: 0, arguments: isMultiHost ? [0xFF] : [])
            if isMultiHost, reply.count < 4 { throw Failure.unexpectedReply }
            let state = isMultiHost ? reply[1] : reply[0]
            let inversion = feature.type == .legacy ? state & 0x0F : state
            guard inversion == 0 || inversion == 1 else { throw Failure.unexpectedReply }
            return inversion == 0
        }

        func writeInversion(_ desired: Bool, feature: InversionEndpoint, slot: UInt8) throws {
            // Firmware inversion 0 makes unmodified keys act as F1–F12.
            let state: UInt8 = desired ? 0 : 1
            var arguments = [state]
            if feature.type == .multiHost {
                var host: UInt8 = 0xFF
                if let hostsInfo = try featureIndex(0x1815, slot: slot) {
                    let info = try call(slot: slot, feature: hostsInfo, function: 0, arguments: [])
                    guard info.count >= 4, info[3] < info[2] else { throw Failure.unexpectedReply }
                    host = info[3]
                }
                arguments.insert(host, at: 0)
            }
            _ = try call(slot: slot, feature: feature.index, function: 1, arguments: arguments)
        }

        private func call(slot: UInt8, feature: UInt8, function: UInt8, arguments: [UInt8]) throws -> [UInt8] {
            let request = Request(address: slot, feature: feature, function: function << 4 | nextSoftwareID)
            nextSoftwareID = nextSoftwareID == 14 ? 2 : nextSoftwareID + 1
            return try send(request, arguments: arguments, long: true)
        }

        private func send(_ request: Request, arguments: [UInt8], long: Bool) throws -> [UInt8] {
            let reportID: UInt8 = long ? 0x11 : 0x10
            var report = [reportID, request.address, request.feature, request.function] + arguments
            report += Array(repeating: 0, count: (long ? 20 : 7) - report.count)
            expected = request
            reply = nil
            defer { clearResponse() }
            let result = report.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), base, buffer.count)
            }
            guard result == kIOReturnSuccess else { throw Failure.connection(result) }
            let deadline = ContinuousClock.now + .milliseconds(500)
            while reply == nil, ContinuousClock.now < deadline { CFRunLoopRunInMode(.defaultMode, 0.05, false) }
            guard let response = reply else { throw Failure.offline }
            if response[2] != request.feature { throw Failure.rejected(response[5]) }
            return Array(response.dropFirst(4))
        }

        private func clearResponse() {
            expected = nil
            reply = nil
        }
    }
}
