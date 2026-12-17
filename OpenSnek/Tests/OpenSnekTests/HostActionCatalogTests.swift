// MoveSnek, 2026. See NOTICE.
import AppKit
import OpenSnekCore
import XCTest
@testable import OpenSnek

/// These tests never write to the live application preferences or send input.
final class HostActionCatalogTests: XCTestCase {
    func testDefaultLabelsReflectPhysicalAssignmentsAndReservations() {
        let defaults: [HostControl: String] = [.middle: "Middle Click", .back: "Mouse Back", .frontSide: "Mouse Forward", .thumbPaddle: "DPI Clutch", .dpiButton: "DPI Cycle", .tiltLeft: "Pan Left", .tiltRight: "Pan Right"]
        for (control, name) in defaults { XCTAssertEqual(HostActionPreset.nativeTitle(control, family: .basiliskV3Pro, binding: nil, reserved: false), name) }
        XCTAssertEqual(HostActionPreset.nativeTitle(.frontSide, family: .basiliskV4Hyperspeed, binding: nil, reserved: false), "No Action")
        XCTAssertEqual(HostActionPreset.nativeTitle(.thumbPaddle, family: .basiliskV4Hyperspeed, binding: nil, reserved: false), "HyperShift")
        let mapped = ButtonBindingDraft(kind: .keyboardSimple, hidKey: 4, hidModifiers: 8, turboEnabled: false, turboRate: 0)
        XCTAssertEqual(HostActionPreset.nativeTitle(.middle, family: .basiliskV3Pro, binding: mapped, reserved: false), "Command + A")
        XCTAssertEqual(HostActionPreset.nativeTitle(.thumbPaddle, family: .basiliskV3Pro, binding: mapped, reserved: true), "No Action")
    }

    func testPresetLabelsAndActionsRoundTrip() throws {
        let items = HostActionPreset.all
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        for item in items {
            let saved = try JSONEncoder().encode(item.action)
            let restored = try JSONDecoder().decode(HostAction.self, from: saved)
            XCTAssertEqual(HostActionSelection.action(restored).presentation(nativeTitle: "Middle Click").title, item.title)
            XCTAssertEqual(items.filter { $0.matches(restored) }.count, 1)
        }
        let recorded = try XCTUnwrap(HostShortcut("Shift+Cmd+Z"))
        XCTAssertEqual(HostActionPreset.named(.shortcut(recorded), fallback: "").title, "Redo")
        let custom = try XCTUnwrap(HostShortcut("Cmd+Ctrl+Option+Tab"))
        XCTAssertEqual(HostActionPreset.named(.shortcut(custom), fallback: "").title, custom.display)
    }

    func testNativeDefaultsMergeWithoutCollapsingAbsolutePan() {
        XCTAssertEqual(HostActionPreset.defaultPreset(for: "Mouse Forward")?.action, .mouseButton(.forward))
        XCTAssertEqual(HostActionPreset.defaultPreset(for: "Middle Click")?.action, .mouseButton(.middle))
        XCTAssertEqual(HostActionPreset.defaultPreset(for: "No Action")?.action, .disabled)
        XCTAssertNil(HostActionPreset.defaultPreset(for: "Pan Left"))
        XCTAssertNil(HostActionPreset.defaultPreset(for: "Pan Right"))
        XCTAssertNil(HostActionPreset.defaultPreset(for: "DPI Cycle"))
    }

    func testNavigationKeysAndPanningAreDistinct() throws {
        for (direction, control) in [("Left", HostControl.tiltLeft), ("Right", .tiltRight)] {
            let plain = try XCTUnwrap(HostShortcut(direction))
            let command = try XCTUnwrap(HostShortcut("Cmd+" + direction))
            XCTAssertEqual(HostActionPreset.named(.shortcut(plain), fallback: "").title, direction + " Arrow")
            XCTAssertEqual(HostActionPreset.named(.shortcut(command), fallback: "").title, "Command + " + direction)
            XCTAssertEqual(HostActionPreset.named(.mouseButton(control), fallback: "").title, "Pan " + direction)
        }
    }

    func testChangingInheritedGestureEditsOnlyOneDirectionAndSupportsReset() {
        let global = HostButtonBinding.gesture([.click: .missionControl, .up: .fullScreen, .left: .previousDesktop])
        var rules = HostDeviceRules(enabled: true, global: [.back: global], applications: ["app": HostApplicationProfile(name: "Test")])
        let change = HostActionSelection.updatingDirection(.up, action: .showDesktop, local: nil, global: global)
        XCTAssertEqual(change, .gesture([.up: .showDesktop]))
        rules.applications["app"]?.buttons[.back] = change
        XCTAssertEqual(rules.binding(for: .back, application: "app"), .gesture([.click: .missionControl, .up: .showDesktop, .left: .previousDesktop]))
        XCTAssertEqual(rules.binding(for: .back, application: nil), global)
        let reset = HostActionSelection.updatingDirection(.up, action: nil, local: change, global: global)
        XCTAssertNil(reset)
        XCTAssertEqual(HostActionSelection.selection(for: reset, canInherit: true), .global)
        XCTAssertEqual(HostActionSelection.selection(for: .action(.passthrough), canInherit: true), .action(.passthrough))
    }

    @MainActor func testSymbolsAreAvailable() { for item in HostActionPreset.all { XCTAssertTrue(NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) != nil) } }
}
