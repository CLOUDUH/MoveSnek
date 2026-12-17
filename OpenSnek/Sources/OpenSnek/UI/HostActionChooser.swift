// MoveSnek, 2026. See NOTICE.
import OpenSnekCore
import SwiftUI

/// A single level of actions for buttons and gesture directions.
struct HostActionChooser: View {
    let selection: HostActionSelection
    let global: HostActionSelection?
    let nativeTitle: String
    let supportsGesture: Bool
    let choose: (HostActionSelection) -> Void
    let record: () -> Void

    @State private var query = ""
    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find an action", text: $query, prompt: Text("Find an action or shortcut")).textFieldStyle(.plain).accessibilityLabel("Find an action or shortcut")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            if query.isEmpty {
                if let global {
                    let value = global.presentation(nativeTitle: nativeTitle)
                    HostActionOption(title: value.title, symbol: "globe", detail: "Global", selected: selection == .global) { choose(.global) }
                }
                if nativePreset == nil && !isTilt { HostActionOption(title: nativeTitle, symbol: "arrow.counterclockwise", detail: "Default", selected: selection == .action(.passthrough)) { choose(.action(.passthrough)) } }
            }
            HStack(spacing: 6) {
                if supportsGesture && (global != .gesture || selection == .gesture) { HostActionOption(title: "Gesture", symbol: "hand.draw", selected: selection == .gesture) { choose(.gesture) } }
                HostActionOption(title: "Keyboard Shortcut…", symbol: "keyboard", selected: hasCustomShortcut, perform: record)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let sections = filteredSections
                    if sections.isEmpty { Text("No matching actions").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding() }
                    ForEach(sections) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.title).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 6)
                            LazyVGrid(columns: columns, spacing: 3) {
                                ForEach(group.items) { item in
                                    HostActionOption(title: item.title, symbol: item.symbol, detail: hint(for: item), selected: isSelected(item)) {
                                        let useDefault = item.id == nativePreset?.id && (item.action != .disabled || global == nil)
                                        choose(.action(useDefault ? .passthrough : item.action))
                                    }
                                }
                            }
                        }
                    }
                }.padding(.trailing, 8).padding(.vertical, 2)
            }
        }.padding(12).frame(width: 484, height: 508).accessibilityIdentifier("host-action-chooser")
    }

    private var nativePreset: HostActionPreset? { HostActionPreset.defaultPreset(for: nativeTitle) }

    private var isTilt: Bool { nativeTitle == "Pan Left" || nativeTitle == "Pan Right" }

    private func hint(for item: HostActionPreset) -> String? {
        if item.id == nativePreset?.id { return "Default" }
        if isTilt && item.title == nativeTitle { return "Default" }
        return item.keys
    }

    private var filteredSections: [HostActionPreset.Group] {
        HostActionPreset.groups.compactMap { group in
            let items = group.items.filter { item in
                if query.isEmpty || group.title.localizedCaseInsensitiveContains(query) || item.title.localizedCaseInsensitiveContains(query) { return true }
                if case .shortcut(let shortcut) = item.action { return shortcut.display.localizedCaseInsensitiveContains(query) || item.keys?.contains(query) == true }
                return false
            }
            return items.isEmpty ? nil : .init(title: group.title, items: items)
        }
    }

    private var hasCustomShortcut: Bool {
        guard case .action(.shortcut) = selection else { return false }
        return !HostActionPreset.all.contains(where: isSelected)
    }

    private func isSelected(_ item: HostActionPreset) -> Bool {
        guard case .action(let value) = selection else { return false }
        if value == .passthrough { return isTilt ? item.title == nativeTitle : item.id == nativePreset?.id }
        return item.matches(value)
    }
}

/// One direct assignment, with a separate key hint and a persistent selection mark.
private struct HostActionOption: View {
    let title: String
    let symbol: String
    var detail: String?
    let selected: Bool
    let perform: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize() }
                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
            }.padding(.horizontal, 7).frame(height: 29).background(Color.primary.opacity(hovered ? 0.13 : selected ? 0.09 : 0.025), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
