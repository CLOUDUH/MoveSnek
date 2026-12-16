// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import IOKit.hid
import OpenSnekHardware

/// Restores the K780 setting when the receiver or keyboard reconnects.
@MainActor final class LogitechFunctionKeyRestorer {
    nonisolated static let preferenceKey = "openSnek.keepK780StandardFunctionKeys"
    nonisolated static let preferenceChanged = Notification.Name("io.opensnek.OpenSnek.keepK780StandardFunctionKeysChanged")

    private var manager: IOHIDManager?
    private var receiver: IOHIDDevice?
    private var reportBuffer: UnsafeMutablePointer<UInt8>?
    private var source: LogitechK780FunctionKeys.WakeSource?
    private var applyTask: Task<Void, Never>?
    private var preferenceObserver: NSObjectProtocol?
    private var nextVerification = Date.distantFuture
    private static let verificationInterval: TimeInterval = 4
    var verificationDeadline: Date? { receiver == nil || applyTask != nil ? nil : nextVerification }

    /// Only the vendor report header is needed for reconnect detection.
    private struct WakeReport {
        let length: Int
        let reportID: UInt8
        let slot: UInt8
        let feature: UInt8
        let function: UInt8
        let status: UInt8
    }

    func refresh(ownsHardware: Bool, now: Date = Date()) {
        if ownsHardware {
            if preferenceObserver == nil { observePreference() }
            syncPreference()
            if now >= nextVerification { scheduleApply() }
        } else {
            stop()
        }
    }

    func stop() {
        if let preferenceObserver { DistributedNotificationCenter.default().removeObserver(preferenceObserver) }
        preferenceObserver = nil
        stopReceiverMonitor()
    }

    private func observePreference() {
        preferenceObserver = DistributedNotificationCenter.default().addObserver(forName: Self.preferenceChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                UserDefaults.standard.synchronize()
                self?.syncPreference()
            }
        }
    }

    private func syncPreference() { if UserDefaults.standard.bool(forKey: Self.preferenceKey) { if manager == nil { startReceiverMonitor() } } else { stopReceiverMonitor() } }

    private func startReceiverMonitor() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, LogitechK780FunctionKeys.receiverMatch as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.receiverChanged, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.receiverRemoved, context)
        self.manager = manager
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        updateReceiver()
    }

    private func stopReceiverMonitor() {
        closeReceiver()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        }
        manager = nil
    }

    private func updateReceiver(excluding removedID: UInt64? = nil) {
        guard let manager else { return }
        let present = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter { removedID == nil || USBHIDSupport.registryEntryID($0) != removedID }
        guard present.count == 1, let device = present.first else {
            closeReceiver()
            return
        }
        guard receiver != device else { return }
        closeReceiver()
        let options = IOOptionBits(kIOHIDOptionsTypeNone)
        guard IOHIDDeviceOpen(device, options) == kIOReturnSuccess else { return }

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        receiver = device
        reportBuffer = buffer
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 32, Self.receiverReport, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        scheduleApply()
    }

    private func closeReceiver() {
        applyTask?.cancel()
        applyTask = nil
        source = nil
        nextVerification = .distantFuture
        if let receiver {
            IOHIDDeviceUnscheduleFromRunLoop(receiver, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(receiver, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        receiver = nil
        reportBuffer?.deallocate()
        reportBuffer = nil
    }

    private func scheduleApply() {
        guard applyTask == nil, let receiver, let receiverID = USBHIDSupport.registryEntryID(receiver) else { return }
        applyTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    applyTask = nil
                    nextVerification = Date().addingTimeInterval(Self.verificationInterval)
                }
            }
            do {
                let refreshed = try await LogitechK780FunctionKeys.applyStandardKeysWhileEnabled(knownSource: source) {
                    UserDefaults.standard.synchronize()
                    return UserDefaults.standard.bool(forKey: Self.preferenceKey)
                }
                guard !Task.isCancelled, refreshed?.receiverID == receiverID else { return }
                source = refreshed
            } catch { if !Task.isCancelled { AppLog.debug("Keyboard", "K780 Fn Lock recovery: \(error.localizedDescription)") } }
        }
    }

    private func handleReport(_ report: WakeReport) {
        guard let source, report.slot == source.slot else { return }
        // HID++ 1.0 receiver connection notice, or the K780's HID++ 2.0 wake broadcast.
        let receiverWake = report.length == 7 && report.reportID == 0x10 && report.feature == 0x41 && report.status & 0x40 == 0
        let keyboardWake = report.length == 20 && report.reportID == 0x11 && report.feature == source.featureIndex && report.function == 0
        if receiverWake || keyboardWake { scheduleApply() }
    }

    private static let receiverChanged: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        let owner = Unmanaged<LogitechFunctionKeyRestorer>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.updateReceiver() }
    }

    private static let receiverRemoved: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        let removedID = USBHIDSupport.registryEntryID(device)
        let owner = Unmanaged<LogitechFunctionKeyRestorer>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.updateReceiver(excluding: removedID) }
    }

    private static let receiverReport: IOHIDReportCallback = { context, result, _, type, _, report, length in
        guard let context, result == kIOReturnSuccess, type == kIOHIDReportTypeInput, length == 7 || length == 20 else { return }
        let notice = WakeReport(length: length, reportID: report[0], slot: report[1], feature: report[2], function: report[3], status: report[4])
        let owner = Unmanaged<LogitechFunctionKeyRestorer>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.handleReport(notice) }
    }
}
