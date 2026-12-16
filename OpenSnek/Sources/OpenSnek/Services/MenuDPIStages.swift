// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import OpenSnekCore

/// A menu action is valid only for the device, hardware profile and table that produced it.
/// All indices here are zero based, just like DevicePatch and the bridge.
struct MenuDPIStages: Equatable {
    let deviceID: String
    let profile: Int?
    let pairs: [DpiPair]
    let active: Int?

    init?(deviceID: String, profile: Int?, stages: DpiStages, live: DpiPair?, logical: [DpiPair]? = nil) {
        var rows = stages.pairs ?? []
        if rows.isEmpty { rows = (stages.values ?? []).map { DpiPair(x: $0, y: $0) } }
        guard (1...DeviceProfiles.maximumDpiStageCount).contains(rows.count), rows.allSatisfy({ $0.x > 0 && $0.y > 0 }) else { return nil }

        // A few USB banks pad unused rows with copies of the final pair. A real
        // duplicate stage is valid. Only trim padding confirmed by this profile.
        if rows.count == DeviceProfiles.maximumDpiStageCount, let logical, let last = logical.last, logical.count < rows.count, rows.starts(with: logical), rows.dropFirst(logical.count).allSatisfy({ $0 == last }), stages.active_stage.map({ logical.indices.contains($0) }) != false { rows = logical }

        self.deviceID = deviceID
        self.profile = profile
        pairs = rows
        let reported = stages.active_stage.flatMap { rows.indices.contains($0) ? $0 : nil }
        if let live, live.x > 0, live.y > 0 {
            let matches = rows.indices.filter { rows[$0] == live }
            active = matches.count == 1 ? matches.first : reported.flatMap { matches.contains($0) ? $0 : nil }
        } else {
            active = reported
        }
    }

    var activePair: DpiPair? { active.map { pairs[$0] } }

    func selection(_ index: Int, current: Self?) -> DevicePatch? {
        guard let current, deviceID == current.deviceID, profile == current.profile, pairs == current.pairs, pairs.indices.contains(index) else { return nil }
        return DevicePatch(activeStage: index)
    }

    func editing(_ pair: DpiPair, current: Self?) -> OnboardDPIProfileSnapshot? {
        guard self == current, let active, pair.x > 0, pair.y > 0, pairs[active] != pair else { return nil }
        var updated = pairs
        updated[active] = pair
        return OnboardDPIProfileSnapshot(scalar: pair, activeStage: active, pairs: updated)
    }
}
