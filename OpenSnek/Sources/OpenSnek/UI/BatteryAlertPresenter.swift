// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import SwiftUI

/// A single nonactivating window, created only for an alert and released on dismissal.
@MainActor final class BatteryAlertPresenter {
    static let shared = BatteryAlertPresenter()
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?
    private var entries: [BatteryAlertEntry] = []

    func show(id: String, name: String, percent: Int, threshold: Int, preview: Bool = false) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        entries.removeAll { $0.id == id }
        entries.append(BatteryAlertEntry(id: id, name: name, percent: percent, threshold: threshold, preview: preview))
        let content = NSHostingView(rootView: BatteryAlertBanner(entries: entries) { [weak self] in self?.dismiss() })
        let window = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.contentView = content
        let size = content.fittingSize
        let area = screen.visibleFrame
        window.setFrame(NSRect(x: area.maxX - size.width - 16, y: area.maxY - size.height - 16, width: size.width, height: size.height), display: true)
        panel = window
        window.orderFrontRegardless()
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.dismiss()
        }
    }

    private func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
        entries.removeAll()
    }
}

/// Latest warning for each mouse when several mice cross a threshold together.
struct BatteryAlertEntry: Identifiable {
    let id: String
    let name: String
    let percent: Int
    let threshold: Int
    let preview: Bool
}

/// A short, silent alert that leaves the current application focused.
struct BatteryAlertBanner: View {
    let entries: [BatteryAlertEntry]
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(entries) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: "battery.25percent").font(.system(size: 24, weight: .semibold)).foregroundStyle(entry.percent <= 10 ? Color(hex: 0xFF777A) : Color(hex: 0xF4C65D)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.preview ? "OpenSnek · Test alert" : "OpenSnek · Low battery").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.74))
                            Text(entry.name).font(.system(size: 15, weight: .bold, design: .rounded)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Text("\(entry.percent)% remaining · \(entry.threshold)% alert").font(.system(size: 13)).foregroundStyle(.white.opacity(0.86))
                        }
                    }.accessibilityElement(children: .combine)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.white.opacity(0.7)) }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }.padding(16).frame(width: 350).fixedSize(horizontal: false, vertical: true).foregroundStyle(.white).background(RoundedRectangle(cornerRadius: 16).fill(Color(hex: 0x18221E)).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.18))))
    }
}
