// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import OpenSnekCore
import XCTest

/// Verifies model-scoped button rules, legacy configurations, and gesture recognition.
final class HostConfigurationTests: XCTestCase {
    func testIndependentButtonsAndApplicationModeOverrides() throws {
        let browser = "com.example.browser"
        let editor = "com.example.editor"
        let nextTab = HostAction.shortcut(try XCTUnwrap(HostShortcut("Ctrl+Tab")))
        var rules = HostDeviceRules(enabled: true, global: [.middle: .gesture([.right: .nextDesktop]), .back: .gesture([.up: .missionControl]), .forward: .action(nextTab)])
        rules.applications[browser] = HostApplicationProfile(name: "Browser", buttons: [.middle: .gesture([.click: nextTab]), .back: .action(.passthrough), .forward: .gesture([.left: .showDesktop])])

        XCTAssertEqual(rules.binding(for: .middle, application: nil), .gesture([.right: .nextDesktop]))
        XCTAssertEqual(rules.binding(for: .back, application: editor), .gesture([.up: .missionControl]))
        XCTAssertEqual(rules.binding(for: .forward, application: editor), .action(nextTab))
        XCTAssertEqual(rules.binding(for: .middle, application: browser), .gesture([.right: .nextDesktop, .click: nextTab]))
        XCTAssertEqual(rules.binding(for: .back, application: browser), .action(.passthrough))
        XCTAssertEqual(rules.binding(for: .forward, application: browser), .gesture([.left: .showDesktop]))
        rules.applications[browser]?.buttons[.back] = nil
        XCTAssertEqual(rules.binding(for: .back, application: browser), .gesture([.up: .missionControl]))
    }

    func testFreshDefaultsAndModelIsolationSurviveStorageRoundTrip() throws {
        let suite = "io.opensnek.tests.hostConfiguration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var configuration = HostConfiguration.load(defaults: defaults)
        XCTAssertFalse(configuration.hasEnabledRules)
        XCTAssertEqual(configuration[.basiliskV4Hyperspeed].binding(for: .middle, application: nil), .action(.passthrough))
        configuration[.basiliskV4Hyperspeed] = HostDeviceRules(enabled: true, global: [.middle: .gesture([.down: .showDesktop]), .left: .action(.disabled)])
        configuration[.basiliskV3Pro] = HostDeviceRules(enabled: false, global: [.right: .gesture([.left: .previousDesktop])])
        XCTAssertTrue(configuration.hasEnabledRules)
        XCTAssertFalse(configuration[.basiliskV4Hyperspeed].manages(.left))
        XCTAssertFalse(configuration[.basiliskV3Pro].manages(.right))
        XCTAssertEqual(configuration[.basiliskV3Pro].binding(for: .middle, application: nil), .action(.passthrough))
        try configuration.save(defaults: defaults)

        XCTAssertEqual(HostConfiguration.load(defaults: defaults), configuration)
        let saved = try XCTUnwrap(defaults.data(forKey: "opensnek.hostActions.v6"))
        let json = try XCTUnwrap(String(bytes: saved, encoding: .utf8))
        XCTAssertFalse(json.contains("\"trigger\""))
        XCTAssertFalse(json.contains("functionKeys"))
        XCTAssertFalse(json.contains("placements"))
    }

    func testPrimaryClicksAreNativeAndSavedTiltRulesStillApply() {
        let browser = "org.example.browser"
        let inheritedTilt: HostButtonBinding = .action(.previousDesktop)
        let applicationTilt: HostButtonBinding = .action(.nextDesktop)
        let oldPrimaryBindings: [HostControl: HostButtonBinding] = [.left: .action(.disabled), .right: .gesture([.up: .missionControl])]
        let browserBindings: [HostControl: HostButtonBinding] = [.left: .gesture([.click: .showDesktop]), .right: .action(.disabled), .tiltLeft: applicationTilt]
        let rules = HostDeviceRules(enabled: true, global: oldPrimaryBindings.merging([.tiltLeft: inheritedTilt, .tiltRight: inheritedTilt]) { current, _ in current }, applications: [browser: HostApplicationProfile(name: "Browser", buttons: browserBindings)])

        for control in [HostControl.left, .right] {
            XCTAssertEqual(rules.global[control], oldPrimaryBindings[control])
            XCTAssertEqual(rules.applications[browser]?.buttons[control], browserBindings[control])
            XCTAssertEqual(rules.binding(for: control, application: nil), .action(.passthrough))
            XCTAssertEqual(rules.binding(for: control, application: browser), .action(.passthrough))
            XCTAssertFalse(rules.manages(control))
        }
        XCTAssertTrue(rules.manages(.tiltLeft))
        XCTAssertTrue(rules.manages(.tiltRight))
        XCTAssertFalse(HostControl.tiltLeft.canTriggerGesture)
        XCTAssertFalse(HostControl.tiltRight.canTriggerGesture)
        XCTAssertEqual(rules.binding(for: .tiltLeft, application: nil), inheritedTilt)
        XCTAssertEqual(rules.binding(for: .tiltLeft, application: browser), applicationTilt)
        XCTAssertEqual(rules.binding(for: .tiltRight, application: browser), inheritedTilt)
    }

    func testV5MigrationRetainsButtonModeDirectionReferencesAndApplicationClickFallbacks() throws {
        let legacy = """
            {
              "enabled": true, "trigger": "middle", "layoutVersion": 5,
              "global": {
                "buttons": ["frontSide", {"performGesture":{"_0":"up"}}, "thumbPaddle", {"performGesture":{"_0":"down"}}, "middle", {"showDesktop":{}}],
                "gestures": ["up", {"missionControl":{}}, "left", {"previousDesktop":{}}, "right", {"performGesture":{"_0":"left"}}]
              },
              "applications": {
                "com.example.browser": { "name": "Browser", "bindings": { "buttons": ["middle", {"disabled":{}}], "gestures": ["up", {"nextDesktop":{}}] } },
                "com.example.editor": { "name": "Editor", "bindings": { "buttons": ["thumbPaddle", {"passthrough":{}}], "gestures": [] } }
              }
            }
            """
        let config = try migrate(legacy, version: 5)
        let browser = "com.example.browser"
        for family in HostDeviceFamily.allCases {
            let rules = config[family]
            XCTAssertTrue(rules.enabled)
            XCTAssertEqual(rules.binding(for: .middle, application: nil), .gesture([.click: .showDesktop, .up: .missionControl, .left: .previousDesktop, .right: .performGesture(.left)]))
            XCTAssertEqual(rules.binding(for: .middle, application: browser), .gesture([.click: .disabled, .up: .nextDesktop, .left: .previousDesktop, .right: .performGesture(.left)]))
            XCTAssertEqual(rules.binding(for: .frontSide, application: nil), .action(.performGesture(.up)))
            XCTAssertEqual(rules.binding(for: .thumbPaddle, application: "com.example.editor"), .action(.passthrough))
            XCTAssertEqual(rules.action(for: .performGesture(.up), application: nil), .missionControl)
            XCTAssertEqual(rules.action(for: .performGesture(.up), application: browser), .nextDesktop)
            XCTAssertEqual(rules.action(for: .performGesture(.down), application: nil), .passthrough)
            XCTAssertEqual(rules.action(for: .performGesture(.right), application: nil), .passthrough)
        }
        XCTAssertEqual(try JSONDecoder().decode(HostConfiguration.self, from: JSONEncoder().encode(config)), config)
    }

    func testV5WithoutTriggerStillResolvesDirectDirectionActions() throws {
        let legacy = """
            {
              "enabled": true, "layoutVersion": 5,
              "global": {"buttons": ["frontSide", {"performGesture":{"_0":"up"}}], "gestures": ["up", {"missionControl":{}}]},
              "applications": {}
            }
            """
        let rules = try migrate(legacy, version: 5)[.basiliskV4Hyperspeed]
        XCTAssertEqual(rules.binding(for: .middle, application: nil), .action(.passthrough))
        XCTAssertEqual(rules.binding(for: .frontSide, application: nil), .action(.performGesture(.up)))
        XCTAssertEqual(rules.action(for: .performGesture(.up), application: nil), .missionControl)
    }

    func testV5ForwardGestureRemainsOnV4AndDoesNotDisplaceTheV3FrontRule() throws {
        let legacy = """
            {
              "enabled": true, "trigger": "forward", "layoutVersion": 5,
              "global": {
                "buttons": ["frontSide", {"performGesture":{"_0":"up"}}],
                "gestures": ["up", {"missionControl":{}}]
              },
              "applications": {}
            }
            """
        let config = try migrate(legacy, version: 5)
        XCTAssertEqual(config[.basiliskV4Hyperspeed].binding(for: .forward, application: nil), .gesture([.up: .missionControl]))
        XCTAssertEqual(config[.basiliskV4Hyperspeed].binding(for: .middle, application: nil), .action(.passthrough))
        XCTAssertEqual(config[.basiliskV3Pro].binding(for: .middle, application: nil), .gesture([.up: .missionControl]))
        XCTAssertEqual(config[.basiliskV3Pro].binding(for: .frontSide, application: nil), .action(.performGesture(.up)))
        XCTAssertEqual(config[.basiliskV3Pro].action(for: .performGesture(.up), application: nil), .missionControl)
    }

    func testEarlierPhysicalAndLogicalProfilesMigrateWithoutWritingLegacyPreferences() throws {
        let v1 = """
            {
              "enabled": true, "trigger": "back",
              "global": { "buttons": ["back", {"passthrough":{}}, "forward", {"passthrough":{}}], "gestures": ["right", {"nextDesktop":{}}] },
              "applications": { "com.example.browser": { "name": "Browser", "bindings": { "buttons": ["back", {"nextDesktop":{}}], "gestures": [] } } }
            }
            """
        let physical = try migrate(v1, version: 1)[.basiliskV4Hyperspeed]
        XCTAssertEqual(physical.binding(for: .middle, application: nil), .gesture([.up: .missionControl, .down: .showDesktop, .right: .nextDesktop]))
        XCTAssertEqual(physical.binding(for: .back, application: "com.example.browser"), .action(.nextDesktop))

        let v2 = """
            {
              "enabled": true, "trigger": "thumbPaddle",
              "placements": ["A", "back", "B", "middle", "C", "frontSide", "D", "forward"],
              "global": {"buttons": [], "gestures": ["click", {"missionControl":{}}], "functionKeys": ["A", {"mouseButton":{"_0":"back"}}, "B", {"showDesktop":{}}]},
              "applications": {"com.example.browser": {"name": "Browser", "bindings": {"buttons": [], "gestures": [], "functionKeys": ["B", {"disabled":{}}, "D", {"nextDesktop":{}}]}}}
            }
            """
        let assigned = try migrate(v2, version: 2)[.basiliskV4Hyperspeed]
        XCTAssertEqual(assigned.binding(for: .middle, application: "com.example.browser"), .gesture([.click: .disabled, .up: .missionControl, .down: .showDesktop]))
        XCTAssertEqual(assigned.binding(for: .back, application: nil), .action(.mouseButton(.back)))
        XCTAssertEqual(assigned.binding(for: .forward, application: "com.example.browser"), .action(.nextDesktop))
    }

    func testV3AndV4KeepSwappedRulesOnTheirPhysicalControls() throws {
        for version in [3, 4] {
            let previousGestureKey = version == 3 ? "A" : "D"
            let formerBack = version == 3 ? "D" : "A"
            let legacy = """
                {
                  "enabled": true, "trigger": "forward", "gestureKey": "\(previousGestureKey)", "layoutVersion": \(version),
                  "placements": ["C", "thumbPaddle", "\(previousGestureKey)", "forward", "B", "frontSide", "\(formerBack)", "back"],
                  "global": {"buttons": ["middle", {"disabled":{}}], "gestures": ["click", {"missionControl":{}}, "left", {"previousDesktop":{}}], "functionKeys": ["\(previousGestureKey)", {"mouseButton":{"_0":"forward"}}]},
                  "applications": {"com.example.browser": {"name": "Browser", "bindings": {
                    "buttons": ["tiltLeft", {"showDesktop":{}}], "gestures": ["click", {"disabled":{}}],
                    "functionKeys": ["\(previousGestureKey)", {"shortcut":{"_0":{"display":"Ctrl+Tab","keyCode":48,"modifiers":1}}}, "B", {"previousDesktop":{}}, "C", {"missionControl":{}}, "\(formerBack)", {"nextDesktop":{}}]
                  }}}
                }
                """
            let browser = "com.example.browser"
            let nextTab = HostAction.shortcut(try XCTUnwrap(HostShortcut("Ctrl+Tab")))
            let rules = try migrate(legacy, version: version)[.basiliskV4Hyperspeed]
            XCTAssertEqual(rules.binding(for: .forward, application: browser), .action(nextTab))
            XCTAssertEqual(rules.binding(for: .back, application: browser), .action(.nextDesktop))
            XCTAssertEqual(rules.binding(for: .frontSide, application: browser), .action(.performGesture(.up)))
            XCTAssertEqual(rules.binding(for: .thumbPaddle, application: browser), .action(.performGesture(.down)))
            XCTAssertEqual(rules.binding(for: .middle, application: browser), .gesture([.click: .disabled, .left: .previousDesktop, .up: .missionControl, .down: .showDesktop]))
            XCTAssertEqual(rules.binding(for: .tiltLeft, application: browser), .action(.showDesktop))
        }
    }

    private func migrate(_ legacy: String, version: Int) throws -> HostConfiguration {
        let suite = "io.opensnek.tests.hostConfiguration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "opensnek.hostActions.v\(version)"
        let data = Data(legacy.utf8)
        defaults.set(data, forKey: key)

        let configuration = HostConfiguration.load(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: "opensnek.hostActions.v6"))
        try configuration.save(defaults: defaults)
        XCTAssertEqual(defaults.data(forKey: key), data)
        XCTAssertEqual(HostConfiguration.load(defaults: defaults), configuration)
        return configuration
    }

    func testDPIButtonIndependentGesturesAndReset() throws {
        var config = HostConfiguration.initial
        var rules = HostDeviceRules()
        rules.enabled = true
        rules.global[.back] = .gesture([.up: .fullScreen])
        rules.global[.dpiButton] = .gesture([:])
        XCTAssertFalse(rules.manages(.dpiButton))
        XCTAssertTrue(HostControl.dpiButton.canTriggerGesture)
        rules.global[.dpiButton] = .gesture([.up: .missionControl, .down: .showDesktop])
        rules.applications["app"] = HostApplicationProfile(name: "App", buttons: [.dpiButton: .gesture([.down: .nextDesktop]), .middle: .action(.fullScreen)])
        config[.basiliskV3Pro] = rules
        let copy = try JSONDecoder().decode(HostConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(copy[.basiliskV3Pro].manages(.dpiButton))
        XCTAssertFalse(copy[.basiliskV4Hyperspeed].manages(.dpiButton))
        XCTAssertEqual(copy[.basiliskV3Pro].binding(for: .dpiButton, application: "app"), .gesture([.up: .missionControl, .down: .nextDesktop]))
        rules.removeBindings(for: .dpiButton)
        XCTAssertFalse(rules.manages(.dpiButton))
        XCTAssertEqual(rules.binding(for: .middle, application: "app"), .action(.fullScreen))
        XCTAssertEqual(rules.binding(for: .back, application: nil), .gesture([.up: .fullScreen]))
    }

    func testV3ProPhysicalSlotsOnCableAndReceiver() throws {
        for product in [0x00AA, 0x00AB] {
            let profile = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x1532, productID: product, transport: .usb))
            let device = MouseDevice(id: "basilisk-v3-pro-\(product)", vendor_id: 0x1532, product_id: product, product_name: profile.productName, transport: .usb, path_b64: "", serial: nil, firmware: nil, profile_id: profile.id)
            XCTAssertTrue(HostConfiguration.supports(device))
            for (control, slot): (HostControl, Int) in [(.left, 1), (.right, 2), (.middle, 3), (.back, 4), (.frontSide, 5), (.thumbPaddle, 15), (.dpiButton, 96)] {
                XCTAssertTrue(HostControl.supportedControls(for: device).contains(control))
                XCTAssertEqual(control.buttonSlot(for: device), slot)
                XCTAssertEqual(HostControl(buttonSlot: slot, device: device), control)
            }
            XCTAssertFalse(HostControl.supportedControls(for: device).contains(.forward))
            XCTAssertNil(HostControl(buttonSlot: 14, device: device))
            XCTAssertNil(HostControl(buttonSlot: 106, device: device))
            XCTAssertNil(HostControl(buttonSlot: 128, device: device))
        }
    }

    func testV3ProBluetoothExposesNativeControlsWithoutUSBClutchCalibration() throws {
        let profile = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x068E, productID: 0x00AC, transport: .bluetooth))
        XCTAssertEqual(profile.id, .basiliskV3Pro)
        let device = MouseDevice(id: "basilisk-v3-pro-ble", vendor_id: 0x068E, product_id: 0x00AC, product_name: profile.productName, transport: .bluetooth, path_b64: "", serial: nil, firmware: nil, profile_id: profile.id)
        XCTAssertTrue(HostConfiguration.supports(device))
        for (control, slot): (HostControl, Int) in [(.left, 1), (.right, 2), (.middle, 3), (.back, 4), (.frontSide, 5)] {
            XCTAssertTrue(HostControl.supportedControls(for: device).contains(control))
            XCTAssertEqual(control.buttonSlot(for: device), slot)
            XCTAssertEqual(HostControl(buttonSlot: slot, device: device), control)
        }
        XCTAssertFalse(HostControl.supportedControls(for: device).contains(.thumbPaddle))
        XCTAssertNil(HostControl(buttonSlot: 15, device: device))
        XCTAssertNil(HostControl(buttonSlot: 96, device: device))
    }

    func testV4WiredRetainsNativeControlsWithoutReceiverOnlyButtons() throws {
        let profile = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x1532, productID: 0x00EB, transport: .usb))
        XCTAssertEqual(profile.id, .basiliskV4HyperspeedWired)
        let device = MouseDevice(id: "basilisk-v4-wired", vendor_id: 0x1532, product_id: 0x00EB, product_name: profile.productName, transport: .usb, path_b64: "", serial: nil, firmware: nil, profile_id: profile.id)
        XCTAssertTrue(HostConfiguration.supports(device))
        XCTAssertEqual(HostControl.supportedControls(for: device), [.left, .right, .middle, .back, .forward, .tiltLeft, .tiltRight])
        for (control, slot): (HostControl, Int) in [(.left, 1), (.right, 2), (.middle, 3), (.back, 4), (.forward, 5), (.tiltLeft, 52), (.tiltRight, 53)] {
            XCTAssertEqual(control.buttonSlot(for: device), slot)
            XCTAssertEqual(HostControl(buttonSlot: slot, device: device), control)
        }
        XCTAssertNil(HostControl(buttonSlot: 57, device: device))
        XCTAssertNil(HostControl(buttonSlot: 128, device: device))
    }

    func testImmediateGestureAndReleaseDisambiguation() {
        var small = HostGestureTracker()
        XCTAssertNil(small.move(dx: 5, dy: 4))
        XCTAssertEqual(small.release(), .click)

        var swipe = HostGestureTracker()
        XCTAssertNil(swipe.move(dx: 20, dy: 8))
        XCTAssertEqual(swipe.move(dx: 12, dy: 12), .right)
        XCTAssertNil(swipe.move(dx: -160, dy: 0))
        XCTAssertNil(swipe.release())

        var diagonal = HostGestureTracker()
        XCTAssertNil(diagonal.move(dx: 65, dy: 64))
        XCTAssertNil(diagonal.move(dx: -65, dy: -64))
        XCTAssertNil(diagonal.release())
    }

    func testV4USBAndBluetoothShareRulesWithoutExposingCalibrationOverBLE() throws {
        let receiver = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x1532, productID: 0x00EA, transport: .usb))
        let wired = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x1532, productID: 0x00EB, transport: .usb))
        let bluetooth = try XCTUnwrap(DeviceProfiles.resolve(vendorID: 0x068E, productID: 0x00EC, transport: .bluetooth))
        for (index, fixture) in [(receiver, 0x1532, 0x00EA), (wired, 0x1532, 0x00EB), (bluetooth, 0x068E, 0x00EC)].enumerated() {
            let (profile, vendor, product) = fixture
            let device = MouseDevice(id: "basilisk-v4-\(index)", vendor_id: vendor, product_id: product, product_name: profile.productName, transport: profile.transport, path_b64: "", serial: nil, firmware: nil, profile_id: profile.id)
            XCTAssertEqual(HostConfiguration.family(for: device), .basiliskV4Hyperspeed)
            XCTAssertEqual(HostControl.supportedControls(for: device).contains(.thumbPaddle), index == 0)
            XCTAssertTrue(HostControl.supportedControls(for: device).contains(.left))
            XCTAssertTrue(HostControl.left.canTriggerGesture)
            XCTAssertTrue(HostControl.right.canTriggerGesture)
            XCTAssertFalse(HostControl.tiltLeft.canTriggerGesture)
        }
    }

    func testImportPreservesQuotedBundleIDsAndSeparatesGesturePlacement() throws {
        let source = """
            [devices."one".bindings]
            Back = "MouseBack"
            [devices."one".bindings.GestureButton]
            Click = "MissionControl" # comment
            [devices."one".bindings.GestureButton.Up ]
            CustomShortcut = "Cmd+Ctrl+F"
            [devices."one".per_app_bindings."com.example.browser".Back ]
            CustomShortcut = "Ctrl+Shift+Tab"
            [devices."one".per_app_bindings."com.example.browser".Forward]
            CustomShortcut = "Cmd+="
            [devices."one".per_app_bindings."com.example.browser".MiddleClick]
            CustomShortcut = "Cmd+M"
            [devices."one".per_app_bindings."com.example.browser".GestureButton.Left]
            CustomShortcut = "Cmd+L"
            [devices."one".per_app_bindings."com.example.other".UnavailableControl]
            CustomShortcut = "A"
            """
        let preview = HostOpenLogiImport.preview(source)
        XCTAssertEqual(preview.ruleCount, 7)
        XCTAssertEqual(preview.warnings.count, 1)
        let browser = "com.example.browser"
        var rules = HostDeviceRules()
        rules.merge(preview, family: .basiliskV3Pro, gestureButton: .thumbPaddle)
        XCTAssertFalse(rules.enabled)
        XCTAssertEqual(rules.binding(for: .thumbPaddle, application: browser), .gesture([.click: .missionControl, .up: .shortcut(HostShortcut("Cmd+Ctrl+F")!), .left: .shortcut(HostShortcut("Cmd+L")!)]))
        let profile = try XCTUnwrap(rules.applications[browser])
        XCTAssertEqual(profile.buttons[.back], .action(.shortcut(HostShortcut("Ctrl+Shift+Tab")!)))
        XCTAssertEqual(profile.buttons[.frontSide], .action(.shortcut(HostShortcut("Cmd+=")!)))
        XCTAssertEqual(profile.buttons[.middle], .action(.shortcut(HostShortcut("Cmd+M")!)))

        var middle = HostDeviceRules()
        middle.merge(preview, family: .basiliskV4Hyperspeed)
        XCTAssertEqual(middle.binding(for: .middle, application: browser), .gesture([.click: .shortcut(HostShortcut("Cmd+M")!), .up: .shortcut(HostShortcut("Cmd+Ctrl+F")!), .left: .shortcut(HostShortcut("Cmd+L")!)]))
    }

    func testConfigurationRoundTrips() throws {
        var config = HostConfiguration.initial
        config[.basiliskV4Hyperspeed].enabled = true
        config[.basiliskV4Hyperspeed].global[.middle] = .gesture([.up: .shortcut(HostShortcut("Cmd+Option+Up")!)])
        let decoded = try JSONDecoder().decode(HostConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded, config)
        XCTAssertNil(HostShortcut("Ctrl+Ctrl+A"))
        XCTAssertNil(HostShortcut("Cmd+"))
    }

    func testFullScreenGestureRoundTripsAndAllowsApplicationOverride() throws {
        var configuration = HostConfiguration.initial
        configuration[.basiliskV3Pro] = HostDeviceRules(enabled: true, global: [.back: .gesture([.up: .fullScreen, .down: .showDesktop])], applications: ["com.example.editor": .init(name: "Editor", buttons: [.back: .gesture([.up: .disabled])])])
        let restored = try JSONDecoder().decode(HostConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(restored[.basiliskV3Pro].binding(for: .back, application: nil), .gesture([.up: .fullScreen, .down: .showDesktop]))
        XCTAssertEqual(restored[.basiliskV3Pro].binding(for: .back, application: "com.example.editor"), .gesture([.up: .disabled, .down: .showDesktop]))
    }
}
