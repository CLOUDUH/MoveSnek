// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import OpenSnekCore

/// Shared popup preferences and per-mouse discharge history. Driven by the existing bridge reads only.
struct MouseBatteryAlerts {
    static let enabledKey = "openSnek.mouseBatteryAlerts.enabled"
    static let levelsKey = "openSnek.mouseBatteryAlerts.levels"
    static let defaultLevels = "20,10"

    /// A new read can complete behind another one. Never let older data rearm an alert.
    private struct Sample {
        let date: Date
        let percent: Int
        let charging: Bool
        let levels: String
    }

    private let defaults: UserDefaults
    private var latest: [String: Sample] = [:]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func levels(from value: String) -> [Int] {
        let levels = Set(value.split(separator: ",").compactMap { Int($0) }.filter { (1...99).contains($0) })
        return levels.isEmpty ? [20, 10] : levels.sorted(by: >)
    }

    mutating func forget(deviceID: String) { latest.removeValue(forKey: deviceID) }

    mutating func observe(_ device: MouseDevice, percent: Int?, charging: Bool?, at date: Date) -> Int? {
        guard let percent, (0...100).contains(percent), latest[device.id].map({ $0.date < date }) ?? true else { return nil }
        let enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let raw = enabled ? defaults.string(forKey: Self.levelsKey) ?? Self.defaultLevels : ""
        let previous = latest[device.id]
        let charging = charging == true
        latest[device.id] = Sample(date: date, percent: percent, charging: charging, levels: raw)
        if let previous, previous.percent == percent, previous.charging == charging, previous.levels == raw { return nil }
        guard DeviceProfiles.resolve(vendorID: device.vendor_id, productID: device.product_id, transport: device.transport)?.formFactor == .mouse else { return nil }

        let id = DevicePersistenceKeys.normalizedStableSerial(device.serial) ?? device.id
        let key = "openSnek.mouseBatteryAlerts.delivered." + id
        let delivered = (defaults.array(forKey: key) as? [Int] ?? []).filter { (1...99).contains($0) }
        // A small rebound near the boundary is common. Only rearm after a clear recovery.
        var active = delivered.filter { percent < min($0 + 3, 100) }
        var alert: Int?
        if enabled && !charging {
            let reached = Self.levels(from: raw).filter { percent <= $0 }
            if let lowest = reached.last, !active.contains(lowest) { alert = lowest }
            // A wake-up can cross several thresholds. Mark them all in the same transaction.
            for level in reached where !active.contains(level) { active.append(level) }
        }
        if delivered != active { if active.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(active, forKey: key) } }
        return alert
    }
}
