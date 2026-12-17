// MoveSnek, 2026. See NOTICE.
import Foundation
import OpenSnekCore

/// Holds with real button-up events only. Wheel tilt already supplies its own repeats.
@MainActor final class HostActionRepeater {
    private var active: [HostMouseDevice: (control: HostControl, task: Task<Void, Never>)] = [:]

    func start(device: HostMouseDevice, control: HostControl, send: @escaping @MainActor () -> Bool) {
        cancel(device: device)
        let task = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(30)
            try? await Task.sleep(for: .milliseconds(300))
            // Bound a lost release even if macOS never delivers a reset.
            while !Task.isCancelled, ContinuousClock.now < deadline, send() { try? await Task.sleep(for: .milliseconds(60)) }
            if !Task.isCancelled { self?.active.removeValue(forKey: device) }
        }
        active[device] = (control, task)
    }

    func cancel(device: HostMouseDevice, control: HostControl? = nil) {
        guard control == nil || active[device]?.control == control else { return }
        active.removeValue(forKey: device)?.task.cancel()
    }

    func cancelAll() {
        for entry in active.values { entry.task.cancel() }
        active.removeAll()
    }
}
