// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import AppKit
import CoreGraphics
import XCTest
import OpenSnekCore
@testable import OpenSnek

/// Exercises keyboard binding support behavior.
final class KeyboardBindingSupportTests: XCTestCase {
    @MainActor func testDeliveredCommandShiftNumberRowEventsPreserveDigitsAndModifiers() throws {
        let numberRow: [(keyCode: UInt16, character: String)] = [(18, "!"), (19, "@"), (20, "#"), (21, "$"), (23, "%"), (22, "^"), (26, "&"), (28, "*"), (25, "("), (29, ")")]
        for (offset, key) in numberRow.enumerated() {
            let view = KeyboardBindingCaptureView()
            var captured: KeyboardBindingSelection?
            view.mode = .device(supportsModifierChords: true) { captured = $0 }
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil, characters: key.character, charactersIgnoringModifiers: key.character, isARepeat: false, keyCode: key.keyCode))
            view.keyDown(with: event)
            XCTAssertEqual(captured, KeyboardBindingSelection(hidKey: 30 + offset, hidModifiers: 0x0A), "Shifted \(key.character)")
        }
    }

    @MainActor func testHostShortcutUsesVirtualKeyRegardlessOfShiftedCharacters() throws {
        let view = KeyboardBindingCaptureView()
        var captured: HostShortcut?
        view.mode = .shortcut { captured = $0 }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil, characters: "$", charactersIgnoringModifiers: "$", isARepeat: false, keyCode: 21))

        view.keyDown(with: event)

        XCTAssertEqual(captured, HostShortcut("Shift+Cmd+4"))
    }

    @MainActor func testHoldingModifierWaitsForChordAndQuickStandaloneModifierIsRecognized() throws {
        let view = KeyboardBindingCaptureView()
        var captured: [KeyboardBindingSelection] = []
        view.mode = .device(supportsModifierChords: true) { captured.append($0) }
        let commandDown = try modifierEvent(flags: .maskCommand)
        let commandUp = try modifierEvent(flags: [])
        let chord = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 1, windowNumber: 0, context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))

        view.flagsChanged(with: commandDown)
        XCTAssertTrue(captured.isEmpty)
        view.keyDown(with: chord)
        view.flagsChanged(with: commandUp)
        XCTAssertEqual(captured, [KeyboardBindingSelection(hidKey: 9, hidModifiers: 0x08)])

        let modifierView = KeyboardBindingCaptureView()
        modifierView.mode = .device(supportsModifierChords: true) { captured.append($0) }
        modifierView.flagsChanged(with: commandDown)
        modifierView.flagsChanged(with: commandUp)
        XCTAssertEqual(captured.last, KeyboardBindingSelection(hidKey: 227, hidModifiers: 0))
    }

    private func modifierEvent(flags: CGEventFlags) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: true))
        event.type = .flagsChanged
        event.flags = flags
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    func testCatalogIncludesModifiersNavigationAndFunctionKeys() {
        let labelsByHidKey = Dictionary(uniqueKeysWithValues: AppStateKeyboardSupport.keyOptions.map { ($0.hidKey, $0.label) })

        XCTAssertEqual(labelsByHidKey[224], "Left Control")
        XCTAssertEqual(labelsByHidKey[79], "Right Arrow")
        XCTAssertEqual(labelsByHidKey[104], "F13")
        XCTAssertEqual(labelsByHidKey[88], "Keypad Enter")
    }

    func testParsesNamedNonTextBindings() {
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "ctrl"), 224)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "right control"), 228)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "left arrow"), 80)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "page down"), 78)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "command"), 227)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "f13"), 104)
        XCTAssertEqual(AppStateKeyboardSupport.hidKey(fromKeyboardText: "numpad enter"), 88)
    }

    func testDisplayLabelFallsBackForUnknownHidKey() { XCTAssertEqual(AppStateKeyboardSupport.keyboardDisplayLabel(forHidKey: 200), "HID 0xC8") }

    func testDisplayLabelIncludesKeyboardModifiers() { XCTAssertEqual(AppStateKeyboardSupport.keyboardDisplayLabel(forHidKey: 47, hidModifiers: 0x08), "Command + [") }

    func testFuzzySearchMatchesAliasesAndSubsequences() {
        XCTAssertEqual(AppStateKeyboardSupport.filteredKeyOptions(matching: "pgdn").first?.label, "Page Down")
        XCTAssertEqual(AppStateKeyboardSupport.filteredKeyOptions(matching: "cmd").first?.label, "Left Command")
    }

    func testManualPickerBuildsScreenshotShortcutAndCanRemoveAModifier() throws {
        let command = try XCTUnwrap(AppStateKeyboardSupport.filteredKeyOptions(matching: "cmd").first)
        let shift = try XCTUnwrap(AppStateKeyboardSupport.filteredKeyOptions(matching: "shift").first)
        let four = try XCTUnwrap(AppStateKeyboardSupport.filteredKeyOptions(matching: "4").first)
        var chord = KeyboardBindingPickerChord()

        XCTAssertNil(chord.select(command, supportsModifierChords: true))
        XCTAssertNil(chord.select(shift, supportsModifierChords: true))
        XCTAssertEqual(chord.select(four, supportsModifierChords: true), KeyboardBindingSelection(hidKey: 33, hidModifiers: 0x0A))
        XCTAssertNil(chord.select(shift, supportsModifierChords: true))
        XCTAssertEqual(chord.select(four, supportsModifierChords: true), KeyboardBindingSelection(hidKey: 33, hidModifiers: 0x08))
    }

    func testManualPickerCommitsStandaloneModifierWhenChordsAreUnsupported() throws {
        let shift = try XCTUnwrap(AppStateKeyboardSupport.filteredKeyOptions(matching: "shift").first)
        var chord = KeyboardBindingPickerChord()
        XCTAssertEqual(chord.select(shift, supportsModifierChords: false), KeyboardBindingSelection(hidKey: 225, hidModifiers: 0))
    }

    func testModifierKeysResolveToHIDModifierBits() {
        XCTAssertEqual(AppStateKeyboardSupport.hidModifierBit(forHidKey: 227), 0x08)
        XCTAssertEqual(AppStateKeyboardSupport.hidModifierBit(forHidKey: 231), 0x80)
        XCTAssertNil(AppStateKeyboardSupport.hidModifierBit(forHidKey: 43))
    }
}
