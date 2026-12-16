// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import OpenSnekCore
import XCTest
@testable import OpenSnek
@testable import OpenSnekHardware

/// Exercises discharge cycles using isolated preferences and no connected device.
final class MouseBatteryAlertTests: XCTestCase {
    private func mouse(_ id: String = "v3-pro", product: Int = 0x00AB) -> MouseDevice { MouseDevice(id: id, vendor_id: 0x1532, product_id: product, product_name: "Mouse", transport: .usb, path_b64: "", serial: id, firmware: nil) }

    private func withAlerts(_ body: (inout MouseBatteryAlerts, UserDefaults) -> Void) {
        let suite = "io.opensnek.battery-tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("Missing test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        var alerts = MouseBatteryAlerts(defaults: defaults)
        body(&alerts, defaults)
    }

    func testNormalizesGlobalLevels() {
        XCTAssertEqual(MouseBatteryAlerts.levels(from: "10,20,10,100,0,1,99,-4,invalid"), [99, 20, 10, 1])
        XCTAssertEqual(MouseBatteryAlerts.levels(from: ""), [20, 10])
    }

    func testEachLevelWarnsOnceIncludingSkippedLevelsAndRestarts() {
        withAlerts { alerts, defaults in
            let device = mouse()
            XCTAssertNil(alerts.observe(device, percent: 55, charging: false, at: Date(timeIntervalSince1970: 1)))
            XCTAssertEqual(alerts.observe(device, percent: 20, charging: false, at: Date(timeIntervalSince1970: 2)), 20)
            XCTAssertNil(alerts.observe(device, percent: 21, charging: false, at: Date(timeIntervalSince1970: 3)))
            alerts.forget(deviceID: device.id)
            XCTAssertNil(alerts.observe(device, percent: 19, charging: nil, at: Date(timeIntervalSince1970: 4)))
            XCTAssertEqual(alerts.observe(device, percent: 9, charging: false, at: Date(timeIntervalSince1970: 5)), 10)
            var relaunched = MouseBatteryAlerts(defaults: defaults)
            XCTAssertNil(relaunched.observe(device, percent: 7, charging: false, at: Date(timeIntervalSince1970: 6)))
            XCTAssertEqual(relaunched.observe(mouse("second"), percent: 4, charging: false, at: Date(timeIntervalSince1970: 7)), 10)
            XCTAssertNil(relaunched.observe(mouse("second"), percent: 3, charging: false, at: Date(timeIntervalSince1970: 8)))
        }
    }

    func testChargingAndRecoveryWithPartialRefill() {
        withAlerts { alerts, _ in
            let device = mouse()
            XCTAssertNil(alerts.observe(device, percent: 8, charging: true, at: Date(timeIntervalSince1970: 1)))
            XCTAssertEqual(alerts.observe(device, percent: 8, charging: false, at: Date(timeIntervalSince1970: 2)), 10)
            XCTAssertNil(alerts.observe(device, percent: 16, charging: true, at: Date(timeIntervalSince1970: 3)))
            XCTAssertNil(alerts.observe(device, percent: 15, charging: false, at: Date(timeIntervalSince1970: 4)))
            XCTAssertEqual(alerts.observe(device, percent: 10, charging: false, at: Date(timeIntervalSince1970: 5)), 10)
            XCTAssertNil(alerts.observe(device, percent: 80, charging: true, at: Date(timeIntervalSince1970: 6)))
            XCTAssertEqual(alerts.observe(device, percent: 19, charging: false, at: Date(timeIntervalSince1970: 7)), 20)
        }
    }

    func testLiveSettingsAndOutOfOrderSamples() {
        withAlerts { alerts, defaults in
            let device = mouse()
            defaults.set(false, forKey: MouseBatteryAlerts.enabledKey)
            XCTAssertNil(alerts.observe(device, percent: 7, charging: false, at: Date(timeIntervalSince1970: 2)))
            defaults.set("7,5", forKey: MouseBatteryAlerts.levelsKey)
            defaults.set(true, forKey: MouseBatteryAlerts.enabledKey)
            XCTAssertEqual(alerts.observe(device, percent: 7, charging: false, at: Date(timeIntervalSince1970: 3)), 7)
            XCTAssertNil(alerts.observe(device, percent: 90, charging: true, at: Date(timeIntervalSince1970: 1)))
            XCTAssertNil(alerts.observe(device, percent: 6, charging: false, at: Date(timeIntervalSince1970: 4)))
            XCTAssertEqual(alerts.observe(device, percent: 5, charging: false, at: Date(timeIntervalSince1970: 5)), 5)
            defaults.set("99", forKey: MouseBatteryAlerts.levelsKey)
            XCTAssertNil(alerts.observe(device, percent: 100, charging: false, at: Date(timeIntervalSince1970: 6)))
            XCTAssertEqual(alerts.observe(device, percent: 99, charging: false, at: Date(timeIntervalSince1970: 7)), 99)
        }
    }

    func testMissingBatteryUnknownDeviceAndStableReadings() {
        withAlerts { alerts, _ in
            let device = mouse()
            XCTAssertNil(alerts.observe(device, percent: nil, charging: nil, at: Date()))
            XCTAssertNil(alerts.observe(device, percent: -1, charging: false, at: Date()))
            XCTAssertNil(alerts.observe(device, percent: 101, charging: false, at: Date()))
            XCTAssertNil(alerts.observe(mouse("unknown", product: 0), percent: 1, charging: nil, at: Date()))
            var count = 0
            for second in 1...10000 where alerts.observe(device, percent: 0, charging: false, at: Date(timeIntervalSince1970: Double(second))) != nil { count += 1 }
            XCTAssertEqual(count, 1)
        }
    }

    func testK780ReadsReportedLevelAndRejectsUnknownOrMalformedData() {
        XCTAssertEqual(LogitechK780FunctionKeys.batteryPercent(from: [90, 50, 0, 0]), 90)
        XCTAssertEqual(LogitechK780FunctionKeys.batteryPercent(from: [10, 0, 0]), 10)
        for data: [UInt8] in [[], [90], [90, 50], [0, 0, 0], [255, 0, 0], [90, 50, 255]] { XCTAssertNil(LogitechK780FunctionKeys.batteryPercent(from: data)) }
    }
}
