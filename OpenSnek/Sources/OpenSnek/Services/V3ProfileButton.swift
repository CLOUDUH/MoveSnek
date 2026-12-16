// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import CryptoKit
import Foundation
import OpenSnekCore
import OpenSnekHardware

/// Only the two native actions observed on the V3 Pro are allowed on the underside.
enum V3ProfileButton: String, Codable, Sendable, CaseIterable {
    case cycleProfiles, cycleDPI

    static let slot = 14
    var label: String { self == .cycleDPI ? "Cycle DPI" : "Cycle Profiles" }
    var block: [UInt8] { self == .cycleDPI ? [6, 1, 6, 0, 0, 0, 0] : [7, 1, 4, 0, 0, 0, 0] }

    static func supports(_ device: MouseDevice) -> Bool { device.transport == .usb && device.vendor_id == HostMouseDevice.vendorID && DeviceProfiles.basiliskV3ProUSB.supportedProducts.contains(device.product_id) }

    /// A write must carry the mode displayed when the user made the selection.
    struct Request: Codable, Sendable {
        let device: MouseDevice
        let profileID: Int
        var selection: V3ProfileButton?
        var expected: V3ProfileButton?
    }

    /// A matching pair is required before starting a transaction. The saved value covers both layers.
    struct Recovery: Codable, Equatable {
        let serial: String
        let profileID: Int
        let original: V3ProfileButton

        static func url(serial: String, profileID: Int) -> URL {
            let key = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OpenSnek/V3ProfileButton-\(key)-\(profileID).json")
        }
    }

    /// Each operation checks the actual profile before accessing the volatile layer.
    static func transact(_ request: Request, journal: URL, read: (Int) throws -> [UInt8]?, write: (Int, [UInt8]) throws -> Void) throws -> Self {
        let profile = request.profileID
        guard let serial = request.device.serial, !serial.isEmpty, supports(request.device), (1...DeviceProfiles.basiliskV3ProUSB.onboardProfileCount).contains(profile) else { throw BridgeError.commandFailed("Select a connected Basilisk V3 Pro and its active profile.") }
        func mode(_ layer: Int) throws -> Self {
            guard let data = try read(layer), let value = allCases.first(where: { $0.block == data }) else { throw BridgeError.commandFailed("The Profile Button has an unknown assignment or cannot be read. Nothing will be overwritten.") }
            return value
        }
        func apply(_ value: Self, to layer: Int) throws {
            guard try mode(layer) != value else { return }
            // Some receivers lose the ACK. Only fresh readback can establish success.
            let result = Result { try write(layer, value.block) }
            guard try mode(layer) != value else { return }
            try result.get()
            throw BridgeError.commandFailed("The mouse did not accept this Profile Button setting.")
        }
        func verify(_ value: Self) throws { guard try mode(0) == value, try mode(profile) == value else { throw BridgeError.commandFailed("The two Profile Button assignments do not match.") } }
        let files = FileManager.default
        let live = try mode(0)
        let stored = try mode(profile)
        let pending = files.fileExists(atPath: journal.path) ? try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: journal)) : nil
        if let pending, pending.serial != serial || pending.profileID != profile { throw BridgeError.commandFailed("The recovery record belongs to another mouse or profile.") }
        guard live == stored || pending != nil else { throw BridgeError.commandFailed("The live and saved Profile Button settings differ. Reconnect the mouse and try again.") }
        guard let selection = request.selection else {
            // Reads never repair a partially completed change. The user explicitly selects which mode to keep.
            return live
        }
        guard request.expected == live else { throw BridgeError.commandFailed("The Profile Button changed. Refresh its setting and try again.") }
        if live == stored, selection == live {
            if pending != nil { try files.removeItem(at: journal) }
            return live
        }
        try Task.checkCancellation()
        let recovery = live == stored ? Recovery(serial: serial, profileID: profile, original: live) : pending
        guard let recovery else { throw BridgeError.commandFailed("Missing Profile Button recovery record.") }
        try files.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(recovery).write(to: journal, options: .atomic)
        do {
            try apply(selection, to: 0)
            try apply(selection, to: profile)
            try verify(selection)
        } catch {
            let failure = error
            do {
                try apply(recovery.original, to: profile)
                try apply(recovery.original, to: 0)
                try verify(recovery.original)
                try files.removeItem(at: journal)
            } catch { throw BridgeError.commandFailed("The Profile Button could not be restored. Reconnect the same mouse, activate profile \(profile) and select \(recovery.original.label) again.") }
            throw failure
        }
        try files.removeItem(at: journal)
        return selection
    }
}

/// Restricts the dedicated profile switch to slot 14, base layer, on this specific physical mouse.
extension BridgeClient {
    func v3ProfileButton(_ request: V3ProfileButton.Request) throws -> V3ProfileButton {
        let device = request.device
        guard V3ProfileButton.supports(device), let serial = device.serial else { throw BridgeError.commandFailed("Connect a Basilisk V3 Pro by USB or its receiver.") }
        let session = try verifiedButtonSession(for: device)
        let slot = UInt8(V3ProfileButton.slot)
        let journal = V3ProfileButton.Recovery.url(serial: serial, profileID: request.profileID)
        return try session.withExclusiveDeviceAccess {
            func checkActive() throws { guard try self.usbReadActiveOnboardProfileID(session, device) == request.profileID else { throw BridgeError.commandFailed("Activate the selected onboard profile and try again.") } }
            return try V3ProfileButton.transact(
                request, journal: journal,
                read: { layer in
                    if layer == 0 { try checkActive() }
                    return try self.getButtonBindingUSBRaw(session, device, profile: UInt8(layer), slot: slot, hypershift: 0)
                },
                write: { layer, block in
                    try checkActive()
                    guard try self.setButtonBindingUSBRaw(session, device, request: USBRawButtonBindingWrite(profile: UInt8(layer), slot: slot, hypershift: 0, functionBlock: block)) else { throw BridgeError.commandFailed("Profile Button write was not acknowledged.") }
                })
        }
    }
}
