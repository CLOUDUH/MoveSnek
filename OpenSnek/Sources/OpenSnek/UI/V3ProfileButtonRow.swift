// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import OpenSnekCore
import SwiftUI

/// The underside switch is a native action on the active profile, independent of app rules.
struct V3ProfileButtonRow: View {
    let device: MouseDevice
    let profile: Int
    let isActive: Bool
    let isPreview: Bool
    let update: (V3ProfileButton.Request) async throws -> V3ProfileButton

    @State private var mode: V3ProfileButton?
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                MouseBindingLabel(text: "Profile Button", icon: "base-button").fontWeight(.medium)
                Spacer(minLength: 8)
                if !isActive {
                    Text("Activate profile first").font(.caption).foregroundStyle(.secondary)
                } else if isWorking {
                    ProgressView().controlSize(.small)
                } else if let mode = isPreview ? V3ProfileButton.cycleProfiles : mode {
                    Menu(mode.label) {
                        ForEach(V3ProfileButton.allCases, id: \.self) { value in
                            Button {
                                Task { await perform(value) }
                            } label: {
                                if value == mode { Label(value.label, systemImage: "checkmark") } else { Text(value.label) }
                            }
                        }
                    }.fixedSize().accessibilityLabel("Profile Button").accessibilityValue(mode.label).accessibilityIdentifier("v3-profile-button")
                } else if failure != nil {
                    Button("Retry") { Task { await perform(nil) } }
                } else {
                    Text("Reading…").foregroundStyle(.secondary)
                }
            }
            if let failure, isActive { Text(failure).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }.padding(.horizontal, 12).padding(.vertical, 7).task(id: isActive) { if isActive { await perform(nil) } }.help("Choose what the bottom button cycles through on the active onboard profile. Cycle DPI uses your saved DPI stages.")
    }

    private func perform(_ selection: V3ProfileButton?) async {
        guard !isPreview, isActive, !isWorking else { return }
        isWorking = true
        failure = nil
        defer { isWorking = false }
        do {
            let result = try await update(.init(device: device, profileID: profile, selection: selection, expected: mode))
            mode = result
        } catch {
            mode = nil
            failure = error.localizedDescription
        }
    }
}
