// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import SwiftUI
import OpenSnekCore

/// The currently visible page in the main window.
enum DesktopPage { case device, keyboard, settings }

/// Renders the device sidebar view UI.
struct DeviceSidebarView: View {
    let deviceStore: DeviceStore
    @Binding var page: DesktopPage
    var keyboardBattery: Int?
    @State private var lastDevicePage = DesktopPage.device

    var body: some View {
        ZStack {
            sidebarBackground

            VStack(alignment: .leading, spacing: 10) {
                header

                Text("Devices").font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.62)).textCase(.uppercase)

                deviceList.frame(maxHeight: .infinity)

                footer
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10)
        }.onChange(of: page) { _, page in if page != .settings { lastDevicePage = page } }
    }

    private var sidebarBackground: some View { AngularGradient(gradient: Gradient(colors: [Color(hex: 0x102532), Color(hex: 0x223319), Color(hex: 0x332114), Color(hex: 0x102532)]), center: .topLeading).ignoresSafeArea() }

    private var header: some View {
        HStack(spacing: 8) {
            Text("OpenSnek").font(.system(size: 19, weight: .black, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)

            Spacer(minLength: 8)

            Button {
                page = page == .settings ? lastDevicePage : .settings
            } label: {
                Image(systemName: page == .settings ? "gearshape.fill" : "gearshape").font(.system(size: 15, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Settings").accessibilityAddTraits(page == .settings ? .isSelected : []).help("Settings")
        }
    }

    private var deviceList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(deviceStore.devices) { device in deviceButton(device) }
                keyboardButton
            }.padding(.vertical, 2)
        }
    }

    private func deviceButton(_ device: MouseDevice) -> some View {
        Button {
            page = .device
            deviceStore.selectDevice(device.id)
        } label: {
            DeviceRow(device: device, isSelected: page == .device && deviceStore.selectedDeviceID == device.id)
        }.buttonStyle(.plain).accessibilityAddTraits(page == .device && deviceStore.selectedDeviceID == device.id ? .isSelected : []).accessibilityIdentifier("device-row-\(device.id)")
    }

    private var keyboardButton: some View {
        let selected = page == .keyboard
        return Button {
            page = .keyboard
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "keyboard").font(.system(size: 16, weight: .semibold)).frame(width: 22, height: 22).accessibilityHidden(true)
                Text("Logitech K780").font(.system(size: 11, weight: .bold, design: .rounded)).frame(maxWidth: .infinity, alignment: .leading)
                if let keyboardBattery {
                    Text("≈\(keyboardBattery)%").font(.system(size: 11, weight: .black, design: .rounded)).foregroundStyle(keyboardBattery <= 20 ? BatteryPresentation.lowBatteryColor : Color(hex: 0xB8FF73)).accessibilityLabel("Battery approximately \(keyboardBattery) percent").help(
                        "Last reported battery level. Open the keyboard page to refresh.")
                }
            }.foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 8).background(
                RoundedRectangle(cornerRadius: 10).fill(.white.opacity(selected ? 0.16 : 0.04)).overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(selected ? 0.30 : 0.10), lineWidth: 1))
            ).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier("device-row-logitech-k780")
    }

    @ViewBuilder private var footer: some View {
        if deviceStore.currentBuildChannel == .dev, deviceStore.availableUpdate == nil { DevBuildSidebarFooter() } else if let availableUpdate = deviceStore.availableUpdate { UpdateAvailableSidebarFooter(availableUpdate: availableUpdate) { deviceStore.installAvailableUpdate() } }
    }
}

/// Renders the dev build sidebar footer UI.
private struct DevBuildSidebarFooter: View {
    var body: some View {
        SidebarFooterShell(strokeColor: Color(hex: 0xF4C65D)) {
            Image(systemName: "hammer.circle.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(Color(hex: 0xF4C65D))

            SidebarFooterText(title: "Dev Build", subtitle: "Local/development build. Update checks are disabled.")

            Spacer(minLength: 8)
        }.help("This build was produced from a local/development configuration.")
    }
}

/// Renders the update available sidebar footer UI.
private struct UpdateAvailableSidebarFooter: View {
    let availableUpdate: ReleaseAvailability
    let openDetails: () -> Void

    var body: some View {
        Button {
            openDetails()
        } label: {
            SidebarFooterShell(strokeColor: Color(hex: 0xA8FF70)) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(Color(hex: 0xA8FF70))

                SidebarFooterText(title: availableUpdate.isDryRun ? "Update Dry Run" : "New Version Available", subtitle: "OpenSnek v\(availableUpdate.latestVersion)")

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .black)).foregroundStyle(.white.opacity(0.72))
            }
        }.buttonStyle(.plain).help("Show update options")
    }
}

/// Renders the sidebar footer shell UI.
private struct SidebarFooterShell<Content: View>: View {
    let strokeColor: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) { content() }.padding(.horizontal, 10).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).background(
            RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)).overlay(RoundedRectangle(cornerRadius: 10).stroke(strokeColor.opacity(0.30), lineWidth: 1)))
    }
}

/// Stores sidebar footer text data.
private struct SidebarFooterText: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .black, design: .rounded)).foregroundStyle(.white)

            Text(subtitle).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.70))
        }
    }
}

/// Renders the device row UI.
struct DeviceRow: View {
    let device: MouseDevice
    let isSelected: Bool
    private let transportPillWidth: CGFloat = 46

    var body: some View {
        let backgroundFill = isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.04)
        let borderStroke = isSelected ? Color.white.opacity(0.30) : Color.white.opacity(0.10)

        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 5) {
                if let mouse = MouseBindingIcon.image(named: "mouse") { Image(nsImage: mouse).resizable().scaledToFit().frame(width: 22, height: 22).foregroundStyle(.white).accessibilityHidden(true) }
                Text(device.product_name).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
                    "device-row-name-\(device.id)"
                ).accessibilityLabel(device.product_name)
            }.frame(maxWidth: .infinity, alignment: .leading)

            transportPill
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 10).fill(backgroundFill).overlay(RoundedRectangle(cornerRadius: 10).stroke(borderStroke, lineWidth: 1)))
    }

    private var transportPill: some View {
        Text(device.transport.shortLabel).font(.system(size: 11, weight: .black, design: .rounded)).foregroundStyle(device.transport == .bluetooth ? Color(hex: 0x7DE4FF) : Color(hex: 0xB8FF73)).frame(width: transportPillWidth).padding(.vertical, 4).background(
            Capsule().fill(Color.black.opacity(0.30)).overlay(Capsule().stroke((device.transport == .bluetooth ? Color(hex: 0x66D9FF) : Color(hex: 0x9BEA5D)).opacity(0.70), lineWidth: 1)))
    }
}
