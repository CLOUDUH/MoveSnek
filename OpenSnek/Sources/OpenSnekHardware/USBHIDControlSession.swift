// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import Darwin
import IOKit
import IOKit.hid
import OpenSnekProtocols

/// Groups USB HID support helpers.
public enum USBHIDSupport {
    public static func intProperty(_ device: IOHIDDevice, key: CFString) -> Int? {
        guard let value = IOHIDDeviceGetProperty(device, key) else { return nil }
        if CFGetTypeID(value) == CFNumberGetTypeID() { return (value as? NSNumber)?.intValue }
        return nil
    }

    public static func stringProperty(_ device: IOHIDDevice, key: CFString) -> String? {
        guard let value = IOHIDDeviceGetProperty(device, key) else { return nil }
        if CFGetTypeID(value) == CFStringGetTypeID() { return value as? String }
        return nil
    }

    public static func handlePreferenceScore(device: IOHIDDevice) -> Int {
        let maxFeatureReport = intProperty(device, key: kIOHIDMaxFeatureReportSizeKey as CFString) ?? 0
        let usagePage = intProperty(device, key: kIOHIDPrimaryUsagePageKey as CFString) ?? 0
        let usage = intProperty(device, key: kIOHIDPrimaryUsageKey as CFString) ?? 0

        var score = 0
        if maxFeatureReport >= 90 { score += 100 } else if maxFeatureReport > 0 { score += maxFeatureReport }
        if usagePage == 0x01 && usage == 0x02 { score += 25 }
        return score
    }

    public static func registryEntryID(_ device: IOHIDDevice) -> UInt64? {
        let service = IOHIDDeviceGetService(device)
        guard service != 0 else { return nil }

        var entryID: UInt64 = 0
        let result = IORegistryEntryGetRegistryEntryID(service, &entryID)
        guard result == KERN_SUCCESS else { return nil }
        return entryID
    }

    public static func deviceIdentityToken(_ device: IOHIDDevice) -> String {
        if let entryID = registryEntryID(device) { return "registry:\(entryID)" }
        return "pointer:\(UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()))"
    }

    // The Razer vendor control channel is a 90-byte feature report; an interface
    // that cannot carry one (e.g. a headset's consumer-control endpoint) can never
    // answer configuration commands.
    public static func supportsControlReports(maxFeatureReportSize: Int) -> Bool { maxFeatureReportSize >= 90 }

    public static func isDeviceUnavailableOpenResult(_ result: IOReturn) -> Bool {
        switch result {
        case kIOReturnNoDevice, kIOReturnOffline, kIOReturnNotOpen: return true
        default: return false
        }
    }
}

/// Coordinates USB HID control session behavior.
public final class USBHIDControlSession: @unchecked Sendable {
    public let device: IOHIDDevice
    public let deviceID: String

    public var supportsControlReports: Bool { USBHIDSupport.supportsControlReports(maxFeatureReportSize: USBHIDSupport.intProperty(device, key: kIOHIDMaxFeatureReportSizeKey as CFString) ?? 0) }

    private static let lockDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/OpenSnek/HIDLocks", isDirectory: true)
    private static let lockFileNameCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
    private static let lockPollInterval: TimeInterval = 0.01
    private let lockURL: URL
    private var cachedTxn: UInt8?

    public init(device: IOHIDDevice, deviceID: String) {
        self.device = device
        self.deviceID = deviceID
        lockURL = Self.lockDirectory.appendingPathComponent(Self.interprocessLockFileName(for: deviceID))
    }

    public func withExclusiveDeviceAccess<T>(_ body: () throws -> T) throws -> T { try Self.withDeviceLock(at: lockURL, body) }

    public func invalidateCachedTransaction() { try? withExclusiveDeviceAccess { cachedTxn = nil } }

    public func perform(classID: UInt8, cmdID: UInt8, size: UInt8, args: [UInt8], transactionID: UInt8? = nil, responseAttempts: Int = 6, responseDelayUs: useconds_t = 35_000) throws -> [UInt8]? {
        try withExclusiveDeviceAccess {
            for txn in Self.transactionCandidates(preferredTransactionID: transactionID, cachedTransactionID: cachedTxn) {
                let report = USBHIDProtocol.createReport(txn: txn, classID: classID, cmdID: cmdID, size: size, args: args)
                guard let response = try exchange(report: report, expectedClassID: classID, expectedCmdID: cmdID, responseAttempts: responseAttempts, responseDelayUs: responseDelayUs) else { continue }
                if response.count < 90 { continue }
                if response[0] == 0x01 { continue }
                cachedTxn = transactionID ?? txn
                return response
            }

            if transactionID == nil { cachedTxn = nil }
            return nil
        }
    }

    static func transactionCandidates(preferredTransactionID: UInt8?, cachedTransactionID: UInt8?) -> [UInt8] {
        if let preferredTransactionID { return [preferredTransactionID] }
        if let cachedTransactionID { return [cachedTransactionID] }
        return [0x1F]
    }

    static func interprocessLockFileName(for deviceID: String) -> String {
        let sanitized = String(deviceID.map { lockFileNameCharacters.contains($0) ? $0 : "_" })
        return sanitized.isEmpty ? "unknown-usb-device.lock" : "\(sanitized).lock"
    }

    static func withDeviceLock<T>(at url: URL, wait: Duration = .milliseconds(250), _ body: () throws -> T) throws -> T {
        // The synchronous call stack can share its outer lock. Each independent open
        // competes for the same inode, including opens from other threads in this process.
        let key = "open.snek.usb.device.lock.\(url.path)"
        let heldLocks = Thread.current.threadDictionary
        if heldLocks[key] != nil { return try body() }

        let fd = try openDeviceLock(at: url)
        // Keep the inode in place. Other processes may already have opened it.
        defer { _ = close(fd) }
        try acquireDeviceLock(fd, at: url, wait: Thread.isMainThread ? .zero : wait)
        heldLocks[key] = true
        defer { heldLocks.removeObject(forKey: key) }
        return try body()
    }

    private static func openDeviceLock(at url: URL) throws -> Int32 {
        let flags = O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW
        var fd = open(url.path, flags, S_IRUSR | S_IWUSR)
        if fd < 0, errno == ENOENT {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fd = open(url.path, flags, S_IRUSR | S_IWUSR)
        }
        if fd < 0 {
            let openErrno = errno
            throw BridgeError.commandFailed("USB HID lock open failed for \(url.lastPathComponent): errno \(openErrno)")
        }
        return fd
    }

    private static func acquireDeviceLock(_ fd: Int32, at url: URL, wait: Duration) throws {
        let deadline = ContinuousClock.now + wait
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return }
            let lockErrno = errno
            guard lockErrno == EWOULDBLOCK || lockErrno == EINTR else { throw BridgeError.commandFailed("USB HID lock failed for \(url.lastPathComponent): errno \(lockErrno)") }
            guard ContinuousClock.now < deadline else { throw BridgeError.usbControlBusy }
            try Task.checkCancellation()
            Thread.sleep(forTimeInterval: lockPollInterval)
        }
    }

    private func exchange(report: [UInt8], expectedClassID: UInt8, expectedCmdID: UInt8, responseAttempts: Int, responseDelayUs: useconds_t) throws -> [UInt8]? {
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            if openResult == kIOReturnNotPermitted { throw BridgeError.commandFailed("USB HID access denied. Grant Input Monitoring and relaunch.") }
            if USBHIDSupport.isDeviceUnavailableOpenResult(openResult) { throw BridgeError.commandFailed("Device not available") }
            return nil
        }
        defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }

        let setResult = report.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnError }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(0), base, ptr.count)
        }
        guard setResult == kIOReturnSuccess else {
            if setResult == kIOReturnNotPermitted { throw BridgeError.commandFailed("USB HID access denied. Grant Input Monitoring and relaunch.") }
            return nil
        }

        for _ in 0..<max(1, responseAttempts) {
            usleep(responseDelayUs)
            var out = [UInt8](repeating: 0, count: 90)
            var length = out.count
            let getResult = out.withUnsafeMutableBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(0), base, &length)
            }
            guard getResult == kIOReturnSuccess, length > 0 else { continue }

            let raw = Array(out.prefix(length))
            let candidate: [UInt8]
            if raw.count == 91 { candidate = Array(raw.dropFirst()) } else if raw.count == 90 { candidate = raw } else if raw.count > 90 { candidate = Array(raw.suffix(90)) } else { continue }

            if candidate[0] == 0x00 { continue }
            if !USBHIDProtocol.isValidResponse(candidate, txn: report[1], classID: expectedClassID, cmdID: expectedCmdID) { continue }
            return candidate
        }
        return nil
    }
}
