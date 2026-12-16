// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Darwin
import Foundation
import IOKit.hid
import OpenSnekCore

/// Cadence of motion-bearing HID reports delivered by macOS for one mouse.
public struct HIDMotionReportMeasurement: Sendable {
    public let reportCount: Int
    public let averageHz: Double
    public let medianIntervalMilliseconds: Double
    public let p90IntervalMilliseconds: Double
}

/// Measures motion from a single USB mouse without seizing it or sending commands.
public enum HIDMotionReportSampler {
    public static let durationSeconds = 4
    private static let queue = DispatchQueue(label: "open.snek.hid-motion-cadence", qos: .userInitiated)
    private static let cancellationCheckInterval: TimeInterval = 0.05

    public static func measure(device: MouseDevice) async throws -> HIDMotionReportMeasurement {
        guard device.transport == .usb, device.location_id != 0 else { throw MeasurementError.unscopedDevice }
        let cancellation = MeasurementCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in queue.async { continuation.resume(with: Result { try measureUSB(device, cancellation: cancellation) }) } }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func measureUSB(_ device: MouseDevice, cancellation: MeasurementCancellation) throws -> HIDMotionReportMeasurement {
        try cancellation.check()
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else { throw MeasurementError.permissionDenied }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: device.vendor_id, kIOHIDProductIDKey: device.product_id, kIOHIDLocationIDKey: device.location_id] as CFDictionary)
        let managerResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        // A composite device can deny manager access on an unrelated interface.
        guard managerResult == kIOReturnSuccess || managerResult == kIOReturnNotPermitted else { throw MeasurementError.openFailed }
        let matches = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter { candidate in
            USBHIDSupport.intProperty(candidate, key: kIOHIDVendorIDKey as CFString) == device.vendor_id && USBHIDSupport.intProperty(candidate, key: kIOHIDProductIDKey as CFString) == device.product_id
                && USBHIDSupport.intProperty(candidate, key: kIOHIDLocationIDKey as CFString) == device.location_id && IOHIDDeviceConformsTo(candidate, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse))
                && (IOHIDDeviceCopyMatchingElements(candidate, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] ?? []).contains(where: isMotionAxis)
        }
        // Some composite interfaces advertise Mouse as a secondary usage too.
        // Prefer the primary mouse collection, and only fall back when exactly one collection qualifies.
        let primary = matches.filter(isPrimaryMouse)
        let eligible = primary.isEmpty ? matches : primary
        guard let mouse = eligible.first else { throw MeasurementError.motionInterfaceUnavailable }
        guard eligible.count == 1 else { throw MeasurementError.ambiguousMotionInterface }
        return try collect(from: mouse, cancellation: cancellation)
    }

    private static func isPrimaryMouse(_ device: IOHIDDevice) -> Bool { USBHIDSupport.intProperty(device, key: kIOHIDPrimaryUsagePageKey as CFString) == kHIDPage_GenericDesktop && USBHIDSupport.intProperty(device, key: kIOHIDPrimaryUsageKey as CFString) == kHIDUsage_GD_Mouse }

    private static func collect(from mouse: IOHIDDevice, cancellation: MeasurementCancellation) throws -> HIDMotionReportMeasurement {
        try cancellation.check()
        guard let runLoop = CFRunLoopGetCurrent() else { throw MeasurementError.openFailed }
        let options = IOOptionBits(kIOHIDOptionsTypeNone)
        let result = IOHIDDeviceOpen(mouse, options)
        if result == kIOReturnNotPermitted { throw MeasurementError.permissionDenied }
        guard result == kIOReturnSuccess else { throw MeasurementError.openFailed }
        let capture = Capture()
        let context = Unmanaged.passRetained(capture)
        IOHIDDeviceSetInputValueMatchingMultiple(mouse, [axisMatching(kHIDUsage_GD_X), axisMatching(kHIDUsage_GD_Y)] as CFArray)
        IOHIDDeviceRegisterInputValueCallback(mouse, motionCallback, context.toOpaque())
        IOHIDDeviceRegisterRemovalCallback(mouse, removalCallback, context.toOpaque())
        IOHIDDeviceScheduleWithRunLoop(mouse, runLoop, CFRunLoopMode.defaultMode.rawValue)
        defer {
            IOHIDDeviceUnscheduleFromRunLoop(mouse, runLoop, CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceRegisterInputValueCallback(mouse, nil, nil)
            IOHIDDeviceRegisterRemovalCallback(mouse, nil, nil)
            IOHIDDeviceClose(mouse, options)
            context.release()
        }
        let deadline = ContinuousClock.now + .seconds(durationSeconds)
        while !capture.disconnected {
            try cancellation.check()
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let remainingSeconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard remainingSeconds > 0 else { break }
            if CFRunLoopRunInMode(.defaultMode, min(cancellationCheckInterval, remainingSeconds), false) == .finished { break }
        }
        try cancellation.check()
        if capture.disconnected { throw MeasurementError.disconnected }
        return try capture.summarize()
    }

    private static func axisMatching(_ usage: Int) -> [String: Int] { [kIOHIDElementUsagePageKey: kHIDPage_GenericDesktop, kIOHIDElementUsageKey: usage] }

    private static func isMotionAxis(_ element: IOHIDElement) -> Bool {
        guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_GenericDesktop), IOHIDElementIsRelative(element) else { return false }
        let usage = IOHIDElementGetUsage(element)
        return usage == UInt32(kHIDUsage_GD_X) || usage == UInt32(kHIDUsage_GD_Y)
    }

    private static let motionCallback: IOHIDValueCallback = { context, result, _, value in
        guard result == kIOReturnSuccess, let context, IOHIDValueGetIntegerValue(value) != 0 else { return }
        let element = IOHIDValueGetElement(value)
        guard isMotionAxis(element) else { return }
        Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue().record(IOHIDValueGetTimeStamp(value))
    }

    private static let removalCallback: IOHIDCallback = { context, _, _ in
        guard let context else { return }
        Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue().disconnected = true
        CFRunLoopStop(CFRunLoopGetCurrent())
    }

    /// Carries Swift task cancellation onto the dispatch queue that owns the HID run loop.
    private final class MeasurementCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var isCancelled = false

        func cancel() { lock.withLock { isCancelled = true } }

        func check() throws { if lock.withLock({ isCancelled }) { throw CancellationError() } }
    }

    /// The two axes parsed from one report share its IOKit timestamp.
    private final class Capture {
        private var timestamps: Set<UInt64> = []
        var disconnected = false

        func record(_ timestamp: UInt64) { if timestamp != 0 { timestamps.insert(timestamp) } }

        func summarize() throws -> HIDMotionReportMeasurement {
            let sorted = timestamps.sorted()
            guard sorted.count >= 20, let first = sorted.first, let last = sorted.last else { throw MeasurementError.insufficientMotion }
            var timebase = mach_timebase_info_data_t()
            guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { throw MeasurementError.clockUnavailable }
            let millisecondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000
            let elapsed = Double(last - first) * millisecondsPerTick
            guard elapsed >= 1_000 else { throw MeasurementError.insufficientMotion }
            let intervals = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.sorted()
            func percentile(_ fraction: Double) -> Double { Double(intervals[Int((Double(intervals.count - 1) * fraction).rounded())]) * millisecondsPerTick }
            return HIDMotionReportMeasurement(reportCount: sorted.count, averageHz: Double(intervals.count) * 1_000 / elapsed, medianIntervalMilliseconds: percentile(0.5), p90IntervalMilliseconds: percentile(0.9))
        }
    }

    /// Explains why a scoped measurement could not produce a result.
    private enum MeasurementError: LocalizedError {
        case unscopedDevice, permissionDenied, openFailed, motionInterfaceUnavailable, ambiguousMotionInterface, disconnected, insufficientMotion, clockUnavailable

        var errorDescription: String? {
            switch self {
            case .unscopedDevice: "Connect the selected mouse by USB cable or receiver."
            case .permissionDenied: "Allow Input Monitoring for OpenSnek in System Settings and relaunch."
            case .openFailed: "Could not open the mouse for measurement."
            case .motionInterfaceUnavailable: "The selected mouse’s motion interface is unavailable. Wake or reconnect the mouse, then try again."
            case .ambiguousMotionInterface: "The selected mouse exposes multiple motion interfaces. OpenSnek cannot measure it unambiguously."
            case .disconnected: "The selected mouse disconnected during the measurement."
            case .insufficientMotion: "Too little movement to measure. Move the mouse quickly in circles throughout the measurement."
            case .clockUnavailable: "The HID report clock is unavailable."
            }
        }
    }
}
