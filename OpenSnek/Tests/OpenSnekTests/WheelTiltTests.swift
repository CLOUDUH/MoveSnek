import AppKit
import OpenSnekCore
import XCTest
@testable import OpenSnek

/// Tests use local events only, with no system event posting or device access.
final class WheelTiltTests: XCTestCase {
    private func event(_ x: Int32, y: Int32 = 0) throws -> CGEvent { try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)) }

    func testReverseNativePanOnceWithoutChangingStepOrFlags() throws {
        let fields: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventRawDeltaAxis2, .scrollWheelEventAcceleratedDeltaAxis2]
        for direction: Int32 in [-1, 1] {
            let input = try event(direction)
            input.flags = [.maskAlternate]
            input.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 27 * Int64(direction))
            input.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 85000 * Int64(direction))
            let original = fields.map { input.getIntegerValueField($0) }
            XCTAssertTrue(WheelTilt.isDiscreteHorizontal(input))
            for reversed in [false, true] {
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: Int(direction), family: reversed ? .basiliskV3Pro : .basiliskV4Hyperspeed, rules: .init(), application: nil), .passthrough)
                XCTAssertEqual(fields.map { input.getIntegerValueField($0) }, reversed ? original.map { -$0 } : original)
                XCTAssertEqual(input.flags, [.maskAlternate])
            }
        }
    }

    func testBothSidesOfShortcutPairsReverseWithoutChangingStoredRules() throws {
        let excel = "com.microsoft.Excel"
        let lightroom = "com.adobe.LightroomClassicCC7"
        var rules = HostDeviceRules(enabled: true)
        for (app, prefix) in [(excel, ""), (lightroom, "Cmd+")] {
            let left = HostAction.shortcut(try XCTUnwrap(HostShortcut(prefix + "Left")))
            let right = HostAction.shortcut(try XCTUnwrap(HostShortcut(prefix + "Right")))
            rules.applications[app] = HostApplicationProfile(name: app, buttons: [.tiltLeft: .action(left), .tiltRight: .action(right)])
            for sign: Int32 in [-1, 1] {
                let input = try event(sign)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: 1, family: .basiliskV4Hyperspeed, rules: rules, application: app), right)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: 1, family: .basiliskV3Pro, rules: rules, application: app), left)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: -1, family: .basiliskV3Pro, rules: rules, application: app), right)
                XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis2), Int64(sign))
            }
        }
    }

    func testExplicitPanDirectionIsAbsoluteAndApplicationOverridesWin() throws {
        let global = HostButtonBinding.action(.mouseButton(.tiltRight))
        let custom = HostButtonBinding.action(.mouseButton(.tiltLeft))
        var rules = HostDeviceRules(enabled: true, global: [.tiltLeft: global, .tiltRight: global])
        rules.applications["custom"] = HostApplicationProfile(name: "Custom", buttons: [.tiltLeft: custom, .tiltRight: custom])
        for reversed in [false, true] {
            for direction: Int32 in [-1, 1] {
                let input = try event(direction)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: Int(direction), family: reversed ? .basiliskV3Pro : .basiliskV4Hyperspeed, rules: rules, application: "other"), .passthrough)
                XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis2), -1)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: Int(direction), family: reversed ? .basiliskV3Pro : .basiliskV4Hyperspeed, rules: rules, application: "custom"), .passthrough)
                XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis2), 1)
            }
        }
        XCTAssertEqual(try JSONDecoder().decode(HostDeviceRules.self, from: JSONEncoder().encode(rules)), rules)
    }

    func testIgnoreVerticalMixedContinuousAndMomentumInput() throws {
        XCTAssertFalse(WheelTilt.isDiscreteHorizontal(try event(0, y: -1)))
        XCTAssertFalse(WheelTilt.isDiscreteHorizontal(try event(1, y: 1)))
        for field: CGEventField in [.scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1] {
            let input = try event(1)
            input.setIntegerValueField(field, value: 1)
            XCTAssertFalse(WheelTilt.isDiscreteHorizontal(input))
        }
    }

    func testGeneratedPanEventsAreTaggedAndHorizontalOnly() throws {
        for control: HostControl in [.tiltLeft, .tiltRight] {
            let input = try XCTUnwrap(WheelTilt.panEvent(for: control))
            XCTAssertEqual(input.getIntegerValueField(.eventSourceUserData), HostMouseOutput.eventMarker)
            XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis1), 0)
            XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis2), control == .tiltLeft ? 1 : -1)
            XCTAssertEqual(WheelTilt.control(hidDelta: nil, event: input, correctPolarity: false), control)
        }
        XCTAssertNil(WheelTilt.panEvent(for: .back))
    }

    func testOldRulesRemainReadableWithoutRewritingPreferences() throws {
        let suite = "io.opensnek.tests.oldPan." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = Data(#"{"devices":["basiliskV3Pro",{"enabled":true,"global":["tiltLeft",{"action":{"_0":{"mouseButton":{"_0":"tiltRight"}}}},"frontSide",{"action":{"_0":{"mouseButton":{"_0":"back"}}}}],"applications":{}}]}"#.utf8)
        defaults.set(saved, forKey: "opensnek.hostActions.v6")
        defaults.set(0.5, forKey: "opensnek.wheelTiltSpeed.basiliskV3Pro")
        let rules = HostConfiguration.load(defaults: defaults)[.basiliskV3Pro]
        XCTAssertEqual(rules.global[.frontSide], .action(.mouseButton(.back)))
        XCTAssertEqual(rules.global[.tiltLeft], .action(.mouseButton(.tiltRight)))
        XCTAssertEqual(WheelTilt.legacySpeed(for: .basiliskV4Hyperspeed, defaults: defaults), 1)
        let speed = WheelTilt.legacySpeed(for: .basiliskV3Pro, defaults: defaults)
        XCTAssertEqual(speed, 0.5)
        let input = try event(1)
        let original = input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        XCTAssertEqual(WheelTilt.resolve(input, hidDelta: 1, family: .basiliskV3Pro, legacySpeed: speed, rules: rules, application: nil), .passthrough)
        XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -original / 2)
        XCTAssertEqual(defaults.data(forKey: "opensnek.hostActions.v6"), saved)
    }

    func testTiltSpeedScalesEachDirectionAndRetainsFlags() throws {
        for x: Int32 in [-1, 1] {
            for reversed in [true, false] {
                for tick in 1...10 {
                    let input = try event(x)
                    input.flags = [.maskControl]
                    let sign = Int64(reversed ? -x : x)
                    let speed = Double(tick) / 10
                    let points = input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                    let fixed = input.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2)
                    let output = WheelTilt.resolve(input, hidDelta: Int(x), family: reversed ? .basiliskV3Pro : .basiliskV4Hyperspeed, legacySpeed: speed, rules: .init(), application: nil)
                    XCTAssertEqual(output, .passthrough)
                    XCTAssertEqual(input.flags, [.maskControl])
                    XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis1), 0)
                    XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventDeltaAxis2), sign * Int64(speed.rounded()))
                    XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), sign * Int64((Double(abs(points)) * speed).rounded()))
                    XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis2), sign * Int64((Double(abs(fixed)) * speed).rounded()))
                }
            }
        }
    }

    func testPanSpeedAppliesOnceToFixedAndGeneratedPan() throws {
        for control: HostControl in [.tiltLeft, .tiltRight] {
            let fixed = HostButtonBinding.action(.mouseButton(control))
            let rules = HostDeviceRules(enabled: true, global: [.tiltLeft: fixed, .tiltRight: fixed])
            let normal = try XCTUnwrap(WheelTilt.panEvent(for: control))
            let slowed = try XCTUnwrap(WheelTilt.panEvent(for: control, speed: 0.2))
            let expected = normal.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) / 5
            XCTAssertEqual(slowed.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), expected)
            XCTAssertEqual(slowed.getIntegerValueField(.eventSourceUserData), HostMouseOutput.eventMarker)
            for x: Int32 in [-1, 1] {
                let input = try event(x)
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: Int(x), family: .basiliskV3Pro, legacySpeed: 0.2, rules: rules, application: nil), .passthrough)
                XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), expected)
            }
        }
    }

    func testSpeedDoesNotChangeAppShortcutsOrDisabledActions() throws {
        let shortcut = HostAction.shortcut(try XCTUnwrap(HostShortcut("Cmd+Right")))
        let rules = HostDeviceRules(enabled: true, global: [.tiltRight: .action(.disabled)], applications: ["test": .init(name: "Test", buttons: [.tiltRight: .action(shortcut)])])
        for speed in [0.0, 0.1, 0.5, 1.0] {
            let input = try event(-1)
            let original = input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
            XCTAssertEqual(WheelTilt.resolve(input, hidDelta: -1, family: .basiliskV3Pro, legacySpeed: speed, rules: rules, application: "test"), shortcut)
            XCTAssertEqual(WheelTilt.resolve(input, hidDelta: -1, family: .basiliskV3Pro, legacySpeed: speed, rules: rules, application: nil), .disabled)
            XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), original)
        }
    }

    func testIndependentPanSpeedSurvivesSaveAndApplicationInheritance() throws {
        let suite = "io.opensnek.tests.pan." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var config = HostConfiguration.initial
        let global: [HostControl: HostButtonBinding] = [.tiltLeft: .action(.mouseButton(.tiltLeft, speed: 0.5)), .tiltRight: .action(.mouseButton(.tiltRight, speed: 0.2))]
        let local = HostApplicationProfile(name: "Test", buttons: [.tiltLeft: .action(.mouseButton(.tiltRight, speed: 0.7))])
        config[.basiliskV3Pro] = .init(enabled: true, global: global, applications: ["app": local])
        try config.save(defaults: defaults)
        let saved = HostConfiguration.load(defaults: defaults)
        XCTAssertEqual(saved, config)
        let rules = saved[.basiliskV3Pro]
        for (app, hid, expected) in [("other", 1, 0.5), ("other", -1, -0.2), ("app", 1, -0.7), ("app", -1, -0.2)] {
            for x: Int32 in [-1, 1] {
                let input = try event(x)
                let step = abs(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
                XCTAssertEqual(WheelTilt.resolve(input, hidDelta: hid, family: .basiliskV3Pro, legacySpeed: 1, rules: rules, application: app), .passthrough)
                XCTAssertEqual(input.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), Int64((Double(step) * expected).rounded()))
            }
        }
        XCTAssertFalse(saved[.basiliskV4Hyperspeed].enabled)
    }

    func testPanSpeedSliderVisibilityAndPresetMatching() throws {
        XCTAssertNil(HostActionSelection.gesture.pan(nativePan: .tiltLeft, legacySpeed: 1))
        XCTAssertNil(HostActionSelection.action(.disabled).pan(nativePan: .tiltLeft, legacySpeed: 1))
        let arrow = HostAction.shortcut(try XCTUnwrap(HostShortcut("Left")))
        XCTAssertNil(HostActionSelection.action(arrow).pan(nativePan: .tiltLeft, legacySpeed: 1))
        XCTAssertNil(HostActionSelection.action(.passthrough).pan(nativePan: nil, legacySpeed: 1))
        XCTAssertEqual(HostActionSelection.action(.passthrough).pan(nativePan: .tiltLeft, legacySpeed: 0.5)?.speed, 0.5)
        let custom = HostAction.mouseButton(.tiltRight, speed: 0.8)
        XCTAssertEqual(HostActionSelection.action(custom).pan(nativePan: .tiltLeft, legacySpeed: 1)?.speed, 0.8)
        XCTAssertEqual(HostActionPreset.named(custom, fallback: "").title, "Pan Right")
        XCTAssertEqual(HostActionPreset.all.filter { $0.matches(custom) }.count, 1)
        XCTAssertEqual(HostActionPreset.nativePan(for: .tiltLeft, binding: nil), .tiltLeft)
        XCTAssertNil(HostActionPreset.nativePan(for: .back, binding: nil))
        XCTAssertEqual(WheelTilt.normalizedSpeed(.nan), 1.0)
        XCTAssertEqual(WheelTilt.normalizedSpeed(-1), 0)
        XCTAssertEqual(WheelTilt.normalizedSpeed(0.73), 0.7)
        XCTAssertEqual(WheelTilt.normalizedSpeed(9), 1)
    }

    func testGesturePanOverridesOnlyEditedDirection() throws {
        let left = HostAction.mouseButton(.tiltLeft, speed: 0.7)
        let right = HostAction.mouseButton(.tiltRight, speed: 0.3)
        let global = HostButtonBinding.gesture([.left: left, .right: right])
        let custom = HostAction.mouseButton(.tiltLeft, speed: 0.2, trigger: .continuous)
        let local = try XCTUnwrap(HostActionSelection.updatingDirection(.left, action: custom, local: nil, global: global))
        let rules = HostDeviceRules(enabled: true, global: [.back: global], applications: ["app": .init(name: "Test", buttons: [.back: local])])
        XCTAssertEqual(rules.binding(for: .back, application: "app"), .gesture([.left: custom, .right: right]))
        XCTAssertEqual(rules.binding(for: .back, application: nil), global)
        XCTAssertEqual(try JSONDecoder().decode(HostDeviceRules.self, from: JSONEncoder().encode(rules)), rules)
    }

    func testZeroPanIsConsumedAndOldHighSpeedsAreClamped() throws {
        for side: HostControl in [.tiltLeft, .tiltRight] {
            XCTAssertNil(WheelTilt.panEvent(for: side, speed: 0))
            let input = try event(1)
            let rules = HostDeviceRules(enabled: true, global: [side: .action(.mouseButton(side, speed: 0))])
            XCTAssertEqual(WheelTilt.resolve(input, hidDelta: side == .tiltLeft ? 1 : -1, family: .basiliskV3Pro, rules: rules, application: nil), .disabled)
            let old = HostAction.mouseButton(side, speed: 2.5)
            XCTAssertEqual(WheelTilt.pan(for: old, legacySpeed: 0.5)?.speed, 1)
        }
    }

    func testTriggerModesRoundTripAndDoNotChangePresetOrSpeed() throws {
        let actions: [HostAction] = [
            .mouseButton(.tiltLeft, speed: 0.1), .mouseButton(.tiltRight, speed: 0.8), .shortcut(try XCTUnwrap(HostShortcut("Left"))), .shortcut(try XCTUnwrap(HostShortcut("Right"))), .shortcut(try XCTUnwrap(HostShortcut("Cmd+Left"))), .shortcut(try XCTUnwrap(HostShortcut("Cmd+Right")))
        ]
        for action in actions {
            XCTAssertEqual(action.triggerMode(default: .continuous), .continuous)
            XCTAssertEqual(action.triggerMode(default: .single), .single)
            for mode: HostTriggerMode in [.single, .continuous] {
                let edited = action.withTrigger(mode)
                let saved = try JSONDecoder().decode(HostAction.self, from: JSONEncoder().encode(edited))
                XCTAssertEqual(saved.triggerMode(default: .single), mode)
                XCTAssertEqual(saved.triggerMode(default: .continuous), mode)
                XCTAssertEqual(WheelTilt.pan(for: saved, legacySpeed: 1)?.speed, WheelTilt.pan(for: action, legacySpeed: 1)?.speed)
                XCTAssertEqual(HostActionPreset.all.filter { $0.matches(saved) }.count, 1)
            }
        }
        for other: HostAction in [.missionControl, .mouseButton(.middle), .shortcut(try XCTUnwrap(HostShortcut("Up")))] {
            XCTAssertNil(other.triggerMode(default: .continuous))
            XCTAssertEqual(other.withTrigger(.continuous), other)
        }
    }

    func testSingleTiltSuppressesRepeatsAndRearmsOnReverseApplicationOrQuiet() throws {
        let singleArrow = HostAction.shortcut(try XCTUnwrap(HostShortcut("Left"))).withTrigger(.single)
        let right = HostAction.mouseButton(.tiltRight, speed: 0.2, trigger: .single)
        var rules = HostDeviceRules(enabled: true, global: [.tiltLeft: .action(singleArrow), .tiltRight: .action(right)])
        rules.applications["repeat"] = .init(name: "Repeat", buttons: [.tiltLeft: .action(singleArrow.withTrigger(.continuous)), .tiltRight: .action(right.withTrigger(.continuous))])
        var gate = WheelTilt.PulseGate()
        let input = try event(1)
        func pulse(_ time: UInt64, _ delta: Int, _ app: String? = nil) -> HostAction { WheelTilt.resolve(input, hidDelta: delta, family: .basiliskV3Pro, rules: rules, application: app) { control, mode in gate.accepts(control, mode: mode, application: app, timestamp: time * 1_000_000) } }
        XCTAssertEqual(pulse(0, 1), singleArrow)
        for time in stride(from: UInt64(50), through: 1200, by: 50) { XCTAssertEqual(pulse(time, 1), .disabled) }
        XCTAssertEqual(pulse(1220, -1), .passthrough)
        XCTAssertEqual(pulse(1240, -1), .disabled)
        XCTAssertEqual(pulse(1260, 1), singleArrow)
        XCTAssertEqual(pulse(1280, 1, "other"), singleArrow)
        XCTAssertEqual(pulse(1439, 1, "other"), .disabled)
        XCTAssertEqual(pulse(1599, 1, "other"), singleArrow)
        for time in [UInt64(1600), 1620, 1640] { XCTAssertEqual(pulse(time, 1, "repeat"), singleArrow.withTrigger(.continuous)) }
        for time in [UInt64(1660), 1680, 1700] { XCTAssertEqual(pulse(time, -1, "repeat"), .passthrough) }
        XCTAssertEqual(pulse(1710, -1), .passthrough)
    }

    @MainActor func testHeldActionStopsOnReleaseReplacementAndReset() async throws {
        let device = HostMouseDevice(productID: 0x00AB, locationID: 1, registryID: 1, transport: .usb)
        let repeater = HostActionRepeater()
        defer { repeater.cancelAll() }
        var count = 0
        repeater.start(device: device, control: .back) {
            count += 100
            return true
        }
        repeater.start(device: device, control: .middle) {
            count += 1
            return true
        }
        repeater.cancel(device: device, control: .back)
        let deadline = ContinuousClock.now + .seconds(3)
        while count < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        repeater.cancel(device: device, control: .middle)
        let released = count
        XCTAssertTrue(released >= 2 && released < 100)
        repeater.start(device: device, control: .back) {
            count += 100
            return true
        }
        repeater.cancelAll()
        try await Task.sleep(for: .milliseconds(380))
        XCTAssertEqual(count, released)
    }
}
