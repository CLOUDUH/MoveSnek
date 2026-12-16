// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import SwiftUI

/// One list of popup levels for all mice. The device's own power threshold stays independent.
struct BatteryAlertSettings: View {
    @AppStorage(MouseBatteryAlerts.enabledKey) private var enabled = true
    @AppStorage(MouseBatteryAlerts.levelsKey) private var raw = MouseBatteryAlerts.defaultLevels
    @State private var draft = ""
    private var levels: [Int] { MouseBatteryAlerts.levels(from: raw) }
    private var newLevel: Int? {
        guard let value = Int(draft), (1...99).contains(value), !levels.contains(value) else { return nil }
        return value
    }

    var body: some View {
        Section("Battery Alerts") {
            Toggle("Show low battery pop-ups for all mice", isOn: $enabled).accessibilityIdentifier("mouse-battery-alerts")
            if enabled {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76, maximum: 98), spacing: 6)], alignment: .leading, spacing: 6) { ForEach(levels, id: \.self) { level in levelButton(level) } }
                    HStack(spacing: 6) {
                        TextField("New battery percentage", text: $draft, prompt: Text("1–99")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 64).onSubmit(add)
                        Text("%").foregroundStyle(.secondary)
                        Button("Add", systemImage: "plus", action: add).disabled(newLevel == nil)
                        Spacer()
                        Button("Test Pop-up") {
                            let percent = levels.first ?? 20
                            BatteryAlertPresenter.shared.show(id: "preview", name: "Example mouse", percent: percent, threshold: percent, preview: true)
                        }
                    }
                    if !draft.isEmpty && newLevel == nil { Text(Int(draft).map(levels.contains) == true ? "This level is already selected." : "Enter a whole number from 1 to 99.").font(.callout).foregroundStyle(.orange) }
                    Text("Each level triggers once as the battery runs down. Charging pauses alerts.").font(.callout).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            }
        }
    }

    private func levelButton(_ level: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(level)%").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
            if levels.count > 1 {
                Button {
                    save(levels.filter { $0 != level })
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("Remove \(level) percent").help("Remove \(level)%")
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 6).background(Color(hex: 0xB8FF73).opacity(0.13), in: Capsule())
    }

    private func add() {
        guard let newLevel else { return }
        save(levels + [newLevel])
        draft = ""
    }

    private func save(_ values: [Int]) { raw = values.sorted(by: >).map(String.init).joined(separator: ",") }
}
