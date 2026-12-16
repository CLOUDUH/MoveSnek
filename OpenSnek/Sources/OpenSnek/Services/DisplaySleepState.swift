// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import CoreGraphics
import Foundation

/// Shares the runtime's display state with lighting actors without another power observer.
final class DisplaySleepState: @unchecked Sendable {
    /// A monotonic effect clock that excludes time spent with the displays asleep.
    struct Snapshot: Sendable {
        let isAsleep: Bool
        let hardwareAccessPaused: Bool
        let awakeTime: TimeInterval
    }

    private let lock = NSLock()
    private let uptime: @Sendable () -> TimeInterval
    private var permissionCheckBlocksHardware = false
    private var asleepSince: TimeInterval?
    private var elapsedSleep: TimeInterval = 0
    private var hardwareResumeWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.uptime = uptime }

    static func allOnlineDisplaysAreAsleep() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success, count > 0 else { return false }
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }

    func setAsleep(_ asleep: Bool) {
        updateHardwarePause {
            let now = uptime()
            if asleep {
                if asleepSince == nil { asleepSince = now }
            } else if let since = asleepSince {
                elapsedSleep += now - since
                asleepSince = nil
            }
        }
    }

    func setPermissionCheckBlocksHardware(_ blocked: Bool) { updateHardwarePause { permissionCheckBlocksHardware = blocked } }

    func waitUntilHardwareAccessResumes() async {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(0))
        continuation.onTermination = { [weak self] _ in self?.removeHardwareResumeWaiter(id) }
        let registered = lock.withLock {
            guard hardwareAccessPaused else { return false }
            hardwareResumeWaiters[id] = continuation
            return true
        }
        guard registered else { return }
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    private var hardwareAccessPaused: Bool { asleepSince != nil || permissionCheckBlocksHardware }

    private func updateHardwarePause(_ update: () -> Void) {
        let resumed = lock.withLock {
            update()
            guard !hardwareAccessPaused else { return [UUID: AsyncStream<Void>.Continuation]() }
            let resumed = hardwareResumeWaiters
            hardwareResumeWaiters.removeAll()
            return resumed
        }
        for waiter in resumed.values { waiter.finish() }
    }

    private func removeHardwareResumeWaiter(_ id: UUID) { _ = lock.withLock { hardwareResumeWaiters.removeValue(forKey: id) } }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(isAsleep: asleepSince != nil, hardwareAccessPaused: hardwareAccessPaused, awakeTime: (asleepSince ?? uptime()) - elapsedSleep)
    }
}

/// Local lighting consumes the runtime's state; remote clients do not forward power events.
protocol DisplaySleepStateReceivingBackend: DeviceBackend { func setDisplaySleepState(_ state: DisplaySleepState) async }
