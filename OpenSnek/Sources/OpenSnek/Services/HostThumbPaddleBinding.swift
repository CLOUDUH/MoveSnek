// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import CryptoKit
import Foundation
import IOKit.hid
import OpenSnekCore
import OpenSnekHardware

/// Maps otherwise device-only buttons to independent keyboard reports on USB.
enum HostThumbPaddleBinding {
    static let reservationsDidChange = Notification.Name("io.opensnek.OpenSnek.buttonReservationsChanged")

    /// A reserved keyboard report and its independent recovery journal.
    struct Mapping: Sendable {
        let control: HostControl
        let keyboardUsage: Int
        let virtualKey: Int64
        let keyName: String
        let filename: String
        let slot: UInt8
        var usesDeviceJournal = false

        var marker: [UInt8] { [0x02, 0x02, 0, UInt8(keyboardUsage), 0, 0, 0] }
        var restorableMarkers: [[UInt8]] { slot == 57 ? [marker, [0x01, 0x01, 0x06, 0, 0, 0, 0]] : [marker] }

        func journalURL(serial: String) -> URL {
            let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OpenSnek", isDirectory: true)
            guard usesDeviceJournal else { return directory.appendingPathComponent(filename) }
            let deviceID = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
            return directory.appendingPathComponent("\(filename)-\(deviceID).json")
        }
    }

    private static let paddle = Mapping(control: .thumbPaddle, keyboardUsage: 0x6D, virtualKey: 0x4F, keyName: "F18", filename: "ThumbPaddle.json", slot: 57)
    private static let front = Mapping(control: .frontSide, keyboardUsage: 0x6E, virtualKey: 0x50, keyName: "F19", filename: "FrontSideButton.json", slot: 128)
    private static let clutch = Mapping(control: .thumbPaddle, keyboardUsage: 0x6F, virtualKey: 0x5A, keyName: "F20", filename: "BasiliskV3ProSensitivityClutch", slot: 15, usesDeviceJournal: true)

    private static let dpi = Mapping(control: .dpiButton, keyboardUsage: 0x6C, virtualKey: 0x40, keyName: "F17", filename: "BasiliskV3ProDPIButton", slot: 96, usesDeviceJournal: true)

    static func usbMappings(productID: Int) -> [Mapping] {
        if productID == HostMouseDevice.receiverProductID { return [paddle, front] }
        if DeviceProfiles.basiliskV3ProUSB.supportedProducts.contains(productID) { return [clutch, dpi] }
        return []
    }

    static func mappings(for device: MouseDevice) -> [Mapping] {
        guard device.transport == .usb, device.vendor_id == HostMouseDevice.vendorID, device.location_id != 0, !(device.serial ?? "").isEmpty else { return [] }
        return usbMappings(productID: device.product_id)
    }

    static func mapping(for control: HostControl, device: MouseDevice) -> Mapping? { mappings(for: device).first { $0.control == control } }

    static func virtualKey(for control: HostControl, productID: Int) -> Int64? {
        if productID == HostMouseDevice.receiverProductID {
            switch control {
            case .thumbPaddle: return paddle.virtualKey
            case .frontSide: return front.virtualKey
            default: return nil
            }
        }
        guard DeviceProfiles.basiliskV3ProUSB.supportedProducts.contains(productID) else { return nil }
        switch control {
        case .thumbPaddle: return clutch.virtualKey
        case .dpiButton: return dpi.virtualKey
        default: return nil
        }
    }

    static func control(forVirtualKey code: Int64) -> HostControl? {
        switch code {
        case paddle.virtualKey, clutch.virtualKey: .thumbPaddle
        case front.virtualKey: .frontSide
        case dpi.virtualKey: .dpiButton
        default: nil
        }
    }

    /// Operations exposed to the local editor through the normal device backend.
    enum Operation: String, Codable, Sendable { case status, prepare, confirm, restore }

    /// Describes the live state of the receiver's reserved paddle binding.
    enum Status: String, Codable, Sendable { case available, awaitingPress, ready, needsRestore }

    /// Records both original layers before issuing any write to the selected unit.
    struct Journal: Codable {
        let serial: String
        let live: [UInt8]
        let stored: [UInt8]
        var verified: Bool
        // Older records always used the first onboard profile.
        var profileID: UInt8?
        var storedProfile: UInt8 { profileID ?? 1 }

        func allowsReapplyingLiveMapping(currentLive: [UInt8], currentStored: [UInt8], marker: [UInt8]) -> Bool { verified && live != marker && stored != marker && currentLive == live && currentStored == stored }
    }

    static func supports(_ device: MouseDevice) -> Bool { !mappings(for: device).isEmpty }

    static func readJournal(at journalURL: URL) throws -> Journal? {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return nil }
        return try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
    }

    static func saveJournal(_ journal: Journal, at journalURL: URL) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
    }

    /// Encodes a request to operate on this one receiver.
    struct Request: Codable, Sendable {
        let device: MouseDevice
        let operation: Operation
        var control: HostControl = .thumbPaddle
    }
}

/// Serializes only this button's checked firmware changes through the existing bridge.
extension BridgeClient {
    func updateThumbPaddle(_ request: HostThumbPaddleBinding.Request, reapplyVerifiedV3Mapping: Bool = false) throws -> HostThumbPaddleBinding.Status {
        let device = request.device
        guard let serial = device.serial, let mapping = HostThumbPaddleBinding.mapping(for: request.control, device: device) else { throw BridgeError.commandFailed("This button cannot be set up through the selected connection.") }
        let journalURL = mapping.journalURL(serial: serial)
        // Status and restore are no-ops without a reservation. Avoid USB I/O during background checks.
        if request.operation == .status || request.operation == .restore, !FileManager.default.fileExists(atPath: journalURL.path) { return .available }
        let session = try verifiedButtonSession(for: device)
        let status = try session.withExclusiveDeviceAccess { try updateThumbPaddle(session, request: request, mapping: mapping, journalURL: journalURL, reapplyVerifiedV3Mapping: reapplyVerifiedV3Mapping) }
        if request.operation == .confirm || request.operation == .restore || (request.operation == .prepare && status == .ready) { DistributedNotificationCenter.default().postNotificationName(HostThumbPaddleBinding.reservationsDidChange, object: nil, userInfo: nil, deliverImmediately: true) }
        return status
    }

    private func updateThumbPaddle(_ session: USBHIDControlSession, request: HostThumbPaddleBinding.Request, mapping: HostThumbPaddleBinding.Mapping, journalURL: URL, reapplyVerifiedV3Mapping: Bool) throws -> HostThumbPaddleBinding.Status {
        let device = request.device
        let journal = try HostThumbPaddleBinding.readJournal(at: journalURL)
        if let journal, journal.serial != device.serial { throw BridgeError.commandFailed("Reconnect the original device to manage this button.") }
        if request.operation == .restore, journal == nil { return .available }
        let profile = try reservationProfile(session, device: device)
        if let journal, journal.storedProfile != profile {
            if request.operation == .status, reapplyVerifiedV3Mapping { return .needsRestore }
            throw BridgeError.commandFailed("Activate onboard profile \(journal.storedProfile) to manage this calibration.")
        }
        let current = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)

        switch request.operation {
        case .status:
            if reapplyVerifiedV3Mapping, HostConfiguration.family(for: device) == .basiliskV3Pro, journal?.allowsReapplyingLiveMapping(currentLive: current.live, currentStored: current.stored, marker: mapping.marker) == true {
                return try reapplyLiveThumbPaddle(session, device: device, mapping: mapping, original: current, profile: profile)
            }
            return thumbPaddleStatus(current: current, journal: journal, mapping: mapping)
        case .prepare:
            if thumbPaddleStatus(current: current, journal: journal, mapping: mapping) == .ready { return .ready }
            if let journal { try restoreThumbPaddle(session, device: device, current: current, original: journal, mapping: mapping) }
            return try prepareThumbPaddle(session, device: device, mapping: mapping, profile: profile)
        case .confirm:
            try checkReservationProfile(session, device: device, profile: profile)
            guard var journal, current.live == mapping.marker, current.stored == journal.stored else { throw BridgeError.commandFailed("The reserved \(mapping.control.label) mapping is no longer active.") }
            journal.verified = true
            try HostThumbPaddleBinding.saveJournal(journal, at: journalURL)
            return .ready
        case .restore:
            if let journal { try restoreThumbPaddle(session, device: device, current: current, original: journal, mapping: mapping) }
            return .available
        }
    }

    func verifiedButtonSession(for device: MouseDevice) throws -> USBHIDControlSession {
        guard device.transport == .usb, device.vendor_id == 0x1532, device.location_id != 0, !(device.serial ?? "").isEmpty, let session = sessionsFor(device: device).first else { throw BridgeError.commandFailed("Mouse unavailable. Reconnect it and try again.") }
        let hid = session.device
        guard USBHIDSupport.stringProperty(hid, key: kIOHIDSerialNumberKey as CFString) == device.serial, USBHIDSupport.intProperty(hid, key: kIOHIDLocationIDKey as CFString) == device.location_id, USBHIDSupport.intProperty(hid, key: kIOHIDVendorIDKey as CFString) == 0x1532,
            USBHIDSupport.intProperty(hid, key: kIOHIDProductIDKey as CFString) == device.product_id, USBHIDSupport.registryEntryID(hid) != nil
        else { throw BridgeError.commandFailed("The mouse identity changed. Reconnect it and try again.") }
        return session
    }

    private func reservationProfile(_ session: USBHIDControlSession, device: MouseDevice) throws -> UInt8 {
        guard V3ProfileButton.supports(device) else { return 1 }
        guard let profile = try usbReadActiveOnboardProfileID(session, device), (1...DeviceProfiles.basiliskV3ProUSB.onboardProfileCount).contains(profile) else { throw BridgeError.commandFailed("Could not verify the active onboard profile.") }
        return UInt8(profile)
    }

    private func checkReservationProfile(_ session: USBHIDControlSession, device: MouseDevice, profile: UInt8) throws {
        guard try reservationProfile(session, device: device) == profile else { throw BridgeError.commandFailed("The active profile changed during button setup. Switch back and try again.") }
    }

    private func readThumbPaddle(_ session: USBHIDControlSession, device: MouseDevice, mapping: HostThumbPaddleBinding.Mapping, profile: UInt8) throws -> (live: [UInt8], stored: [UInt8]) {
        let slot = mapping.slot
        guard let live = try getButtonBindingUSBRaw(session, device, profile: 0, slot: slot, hypershift: 0), let stored = try getButtonBindingUSBRaw(session, device, profile: profile, slot: slot, hypershift: 0) else {
            throw BridgeError.commandFailed("Could not read the existing button assignments.")
        }
        return (live, stored)
    }

    private func thumbPaddleStatus(current: (live: [UInt8], stored: [UInt8]), journal: HostThumbPaddleBinding.Journal?, mapping: HostThumbPaddleBinding.Mapping) -> HostThumbPaddleBinding.Status {
        guard let journal else { return .available }
        let marker = mapping.marker
        guard current.live == marker, current.stored == journal.stored else { return .needsRestore }
        return journal.verified ? .ready : .needsRestore
    }

    private func conflictCheckSlots(for device: MouseDevice) -> [UInt8] {
        if HostConfiguration.family(for: device) == .basiliskV3Pro {
            let layout = DeviceProfiles.basiliskV3ProUSB.buttonLayout
            return layout.documentedSlots.map { UInt8($0.slot) }
        }
        return writableUSBButtonSlots(for: device)
    }

    private func reapplyLiveThumbPaddle(_ session: USBHIDControlSession, device: MouseDevice, mapping: HostThumbPaddleBinding.Mapping, original: (live: [UInt8], stored: [UInt8]), profile: UInt8) throws -> HostThumbPaddleBinding.Status {
        for slot in conflictCheckSlots(for: device) where slot != mapping.slot {
            guard let binding = try getButtonBindingUSBRaw(session, device, profile: 0, slot: slot, hypershift: 0) else { throw BridgeError.commandFailed("Could not check the other buttons for a conflicting assignment.") }
            if binding == mapping.marker { return .needsRestore }
        }
        try Task.checkCancellation()
        try checkReservationProfile(session, device: device, profile: profile)
        // The existing verified journal covers this volatile-only write. Confirm its readback even if the command's ACK was missing.
        let write = USBRawButtonBindingWrite(profile: 0, slot: mapping.slot, hypershift: 0, functionBlock: mapping.marker)
        let result = Result { try setButtonBindingUSBRaw(session, device, request: write) }
        let current = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)
        try checkReservationProfile(session, device: device, profile: profile)
        if current.live == mapping.marker, current.stored == original.stored {
            AppLog.info("Input", "restored the verified V3 Pro \(mapping.control.label(for: device)) mapping after a device reset")
            return .ready
        }
        if current.live == mapping.marker {
            try checkReservationProfile(session, device: device, profile: profile)
            _ = try setButtonBindingUSBRaw(session, device, request: USBRawButtonBindingWrite(profile: 0, slot: mapping.slot, hypershift: 0, functionBlock: original.live))
            guard try readThumbPaddle(session, device: device, mapping: mapping, profile: profile).live == original.live else { throw BridgeError.commandFailed("\(mapping.control.label(for: device)) recovery could not be verified. The calibration recovery record has been kept.") }
        }
        _ = try result.get()
        return .needsRestore
    }

    private func prepareThumbPaddle(_ session: USBHIDControlSession, device: MouseDevice, mapping: HostThumbPaddleBinding.Mapping, profile: UInt8) throws -> HostThumbPaddleBinding.Status {
        guard let serial = device.serial else { throw BridgeError.commandFailed("The mouse serial number is unavailable.") }
        let slot = mapping.slot
        let marker = mapping.marker
        for other in conflictCheckSlots(for: device) where other != slot {
            guard let binding = try getButtonBindingUSBRaw(session, device, profile: 0, slot: other, hypershift: 0) else { throw BridgeError.commandFailed("Could not check the other buttons for a conflicting assignment.") }
            guard binding != marker else { throw BridgeError.commandFailed("Another mouse button is already using the reserved \(mapping.keyName) assignment.") }
        }
        try checkReservationProfile(session, device: device, profile: profile)
        let baseline = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)
        guard baseline.live != marker, baseline.stored != marker else { throw BridgeError.commandFailed("The \(mapping.control.label) already has a \(mapping.keyName) assignment. Restore its original button in Buttons before setting up gestures.") }
        let original = HostThumbPaddleBinding.Journal(serial: serial, live: baseline.live, stored: baseline.stored, verified: false, profileID: profile)
        try HostThumbPaddleBinding.saveJournal(original, at: mapping.journalURL(serial: serial))
        do {
            guard try setButtonBindingUSBRaw(session, device, request: USBRawButtonBindingWrite(profile: 0, slot: slot, hypershift: 0, functionBlock: marker)) else { throw BridgeError.commandFailed("The mouse did not accept the \(mapping.control.label) mapping.") }
            let readback = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)
            guard readback.live == marker, readback.stored == original.stored else { throw BridgeError.commandFailed("The \(mapping.control.label) mapping could not be confirmed.") }
            try checkReservationProfile(session, device: device, profile: profile)
            return .awaitingPress
        } catch {
            let readback = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)
            try restoreThumbPaddle(session, device: device, current: readback, original: original, mapping: mapping)
            throw error
        }
    }

    private func restoreThumbPaddle(_ session: USBHIDControlSession, device: MouseDevice, current: (live: [UInt8], stored: [UInt8]), original: HostThumbPaddleBinding.Journal, mapping: HostThumbPaddleBinding.Mapping) throws {
        let slot = mapping.slot
        let profile = original.storedProfile
        try checkReservationProfile(session, device: device, profile: profile)
        let reserved = mapping.restorableMarkers
        guard current.live == original.live || reserved.contains(current.live), current.stored == original.stored || reserved.contains(current.stored) else { throw BridgeError.commandFailed("The \(mapping.control.label) was changed after setup. Its saved original has been kept.") }
        if current.stored != original.stored {
            guard try setButtonBindingUSBRaw(session, device, request: USBRawButtonBindingWrite(profile: profile, slot: slot, hypershift: 0, functionBlock: original.stored)) else { throw BridgeError.commandFailed("Could not restore the stored button assignment.") }
        }
        if current.live != original.live || current.stored != original.stored {
            try checkReservationProfile(session, device: device, profile: profile)
            guard try setButtonBindingUSBRaw(session, device, request: USBRawButtonBindingWrite(profile: 0, slot: slot, hypershift: 0, functionBlock: original.live)) else { throw BridgeError.commandFailed("Could not restore the live button assignment.") }
        }
        let readback = try readThumbPaddle(session, device: device, mapping: mapping, profile: profile)
        guard readback.live == original.live, readback.stored == original.stored else { throw BridgeError.commandFailed("Button restoration could not be verified. The original has been kept.") }
        try checkReservationProfile(session, device: device, profile: profile)
        try FileManager.default.removeItem(at: mapping.journalURL(serial: original.serial))
    }
}
