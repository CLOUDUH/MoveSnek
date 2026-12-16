// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import OpenSnekCore
import OpenSnekHardware
import SwiftUI

/// Measures mouse motion directly from the device overview.
struct HIDReportMeasurementView: View {
    let device: MouseDevice
    let reportedPollRate: Int?
    @State private var status = MeasurementStatus.idle

    /// Keeps a measured result paired with the device setting at the time of the test.
    private enum MeasurementStatus {
        case idle
        case measuring
        case completed(HIDMotionReportMeasurement, configuredRate: Int?)
        case failed(String)

        var isMeasuring: Bool { if case .measuring = self { true } else { false } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                status = .measuring
            } label: {
                Label("Measure HID Reports", systemImage: "waveform.path.ecg")
            }.buttonStyle(.bordered).controlSize(.small).disabled(status.isMeasuring).help("Move the mouse in circles for \(HIDMotionReportSampler.durationSeconds) seconds after starting.").accessibilityIdentifier("poll-rate-measure-button")

            switch status {
            case .idle: EmptyView()
            case .measuring: ProgressView("Move the mouse in circles for \(HIDMotionReportSampler.durationSeconds) seconds.").controlSize(.small).accessibilityIdentifier("hid-cadence-progress")
            case .completed(let result, let configuredRate): measurement(result, configuredRate: configuredRate)
            case .failed(let message): Text(message).font(.caption).foregroundStyle(.red).accessibilityIdentifier("hid-cadence-error")
            }
        }.task(id: status.isMeasuring) {
            guard status.isMeasuring else { return }
            await measure()
        }.onDisappear { if status.isMeasuring { status = .idle } }
    }

    private func measurement(_ value: HIDMotionReportMeasurement, configuredRate: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Observed: \(value.averageHz, format: .number.precision(.fractionLength(0))) Hz average").font(.callout.weight(.semibold))
            if let configuredRate { Text("Configured at measurement: \(configuredRate) Hz").font(.caption).foregroundStyle(.secondary) }
            Text("\(value.reportCount) motion reports. Intervals: \(value.medianIntervalMilliseconds, format: .number.precision(.fractionLength(2))) ms median, \(value.p90IntervalMilliseconds, format: .number.precision(.fractionLength(2))) ms at the 90th percentile.").font(.caption).foregroundStyle(
                .secondary)
        }.accessibilityElement(children: .combine).accessibilityIdentifier("hid-cadence-result")
    }

    private func measure() async {
        let configuredRate = reportedPollRate
        do {
            let result = try await HIDMotionReportSampler.measure(device: device)
            if !Task.isCancelled { status = .completed(result, configuredRate: configuredRate) }
        } catch { if !Task.isCancelled { status = .failed(error.localizedDescription) } }
    }
}
