// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import OpenSnekHardware
import SwiftUI

/// Shares the most recent user-visible reading between the keyboard page and sidebar.
@MainActor @Observable final class LogitechKeyboardStatus {
    private(set) var useFunctionKeys: Bool?
    private(set) var battery: Int?
    private(set) var inFlight = false
    private(set) var errorMessage: String?
    private var lastRead: Date?

    func refreshIfNeeded(maxAge: TimeInterval) async {
        if let lastRead, Date().timeIntervalSince(lastRead) < (errorMessage == nil ? maxAge : min(maxAge, 60)) { return }
        await update(nil)
    }

    func update(_ desired: Bool?) async {
        guard !inFlight else { return }
        inFlight = true
        errorMessage = nil
        defer { inFlight = false }
        do {
            if let desired {
                useFunctionKeys = try await LogitechK780FunctionKeys.set(desired)
            } else {
                let status = try await LogitechK780FunctionKeys.readStatus()
                useFunctionKeys = status.usesStandardKeys
                battery = status.batteryPercent
                lastRead = Date()
            }
        } catch {
            useFunctionKeys = nil
            battery = nil
            lastRead = Date()
            errorMessage = error.localizedDescription
        }
    }
}

/// Displays the K780's function-key settings in its own device workspace.
struct LogitechKeyboardDetailView: View {
    @Environment(\.isDocumentationPreview) private var isDocumentationPreview
    @AppStorage(LogitechFunctionKeyRestorer.preferenceKey) private var keepStandardKeys = false
    var keyboard = LogitechKeyboardStatus()

    private var battery: Int? { isDocumentationPreview ? 90 : keyboard.battery }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                keyboardHeader
                functionKeysCard
            }.frame(maxWidth: 820, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .top)
        }.accessibilityIdentifier("logitech-k780-device-page").background(WindowDragBlocker()).task { if !isDocumentationPreview { await keyboard.refreshIfNeeded(maxAge: 5) } }
    }

    private var keyboardHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Logitech K780", systemImage: "keyboard").font(.system(size: 32, weight: .black, design: .rounded)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Pill(text: "Unifying USB", color: Color(hex: 0xA8F46A))
                if let battery {
                    Label("≈\(battery)%", systemImage: "battery.\(((battery + 12) / 25) * 25)percent").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(battery <= 20 ? BatteryPresentation.lowBatteryColor : Color(hex: 0xB8FF73)).accessibilityLabel(
                        "Battery approximately \(battery) percent"
                    ).help("The K780 reports battery level in broad steps.")
                } else {
                    Text(keyboard.inFlight ? "Reading battery…" : "Battery unavailable").foregroundStyle(.secondary)
                }
                Spacer()
                if keyboard.inFlight { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await keyboard.update(nil) } }.disabled(keyboard.inFlight).help("Read battery and function keys").accessibilityIdentifier("k780-refresh")
            }
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
        }
    }

    private var functionKeysCard: some View {
        Card(title: "Function Keys") {
            LabeledContent("Current function row", value: (isDocumentationPreview ? true : keyboard.useFunctionKeys).map { $0 ? "Standard F1–F12" : "Media keys" } ?? "Not read")
            Toggle(
                "Use F1–F12 as standard function keys by default",
                isOn: Binding(
                    get: { keepStandardKeys },
                    set: { desired in
                        keepStandardKeys = desired
                        UserDefaults.standard.synchronize()
                        DistributedNotificationCenter.default().postNotificationName(LogitechFunctionKeyRestorer.preferenceChanged, object: nil, userInfo: nil, deliverImmediately: true)
                        if desired { Task { await keyboard.update(true) } }
                    })
            ).disabled(keyboard.inFlight).accessibilityIdentifier("logitech-k780-fn-lock")
            if !keepStandardKeys && keyboard.useFunctionKeys == true { Button("Use Media Keys Now") { Task { await keyboard.update(false) } }.disabled(keyboard.inFlight) }
            if let errorMessage = keyboard.errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.secondary) }
        }
    }
}
