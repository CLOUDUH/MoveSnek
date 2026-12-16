// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import OpenSnekCore
import XCTest
@testable import OpenSnek

/// Simulates only the two button layers. No hardware or user settings are accessed.
final class V3ProfileButtonTests: XCTestCase {
    private let device = MouseDevice(id: "fixture", vendor_id: 0x1532, product_id: 0x00AB, product_name: "Basilisk V3 Pro", transport: .usb, path_b64: "", serial: "sample", firmware: nil, location_id: 1, profile_id: .basiliskV3Pro)
    private var journal: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testNativeCycleAndRestoreOnlyActiveProfile() throws {
        let path = journal
        defer { try? FileManager.default.removeItem(at: path) }
        var layers = [0: V3ProfileButton.cycleProfiles.block, 4: V3ProfileButton.cycleProfiles.block]
        var writes: [Int] = []
        for mode in [V3ProfileButton.cycleDPI, .cycleProfiles] {
            let initial: V3ProfileButton = mode == .cycleDPI ? .cycleProfiles : .cycleDPI
            let request = V3ProfileButton.Request(device: device, profileID: 4, selection: mode, expected: initial)
            let result = try V3ProfileButton.transact(
                request, journal: path, read: { layers[$0] },
                write: { layer, data in
                    XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
                    writes.append(layer)
                    layers[layer] = data
                })
            XCTAssertEqual(result, mode)
            XCTAssertEqual(layers[0], mode.block)
            XCTAssertEqual(layers[4], mode.block)
            XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        }
        XCTAssertEqual(writes, [0, 4, 0, 4])
    }

    func testReadOnlyAndStaleModesNeverWrite() throws {
        let path = journal
        defer { try? FileManager.default.removeItem(at: path) }
        var count = 0
        let read = V3ProfileButton.Request(device: device, profileID: 1)
        let initial = try V3ProfileButton.transact(read, journal: path, read: { _ in V3ProfileButton.cycleProfiles.block }, write: { _, _ in count += 1 })
        XCTAssertEqual(initial, .cycleProfiles)
        let request = V3ProfileButton.Request(device: device, profileID: 1, selection: .cycleDPI, expected: .cycleProfiles)
        for data in [[V3ProfileButton.cycleDPI.block, V3ProfileButton.cycleDPI.block], [V3ProfileButton.cycleProfiles.block, V3ProfileButton.cycleDPI.block], [[18, 1, 1, 0, 0, 0, 0], V3ProfileButton.cycleProfiles.block]] {
            XCTAssertThrowsError(try V3ProfileButton.transact(request, journal: path, read: { data[$0] }, write: { _, _ in count += 1 }))
        }
        XCTAssertEqual(count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    func testRollbackOnMissingStoredReadbackAndSurviveDisconnect() throws {
        let path = journal
        defer { try? FileManager.default.removeItem(at: path) }
        let original = V3ProfileButton.cycleProfiles.block
        let request = V3ProfileButton.Request(device: device, profileID: 2, selection: .cycleDPI, expected: .cycleProfiles)
        var layers = [0: original, 2: original]
        XCTAssertThrowsError(try V3ProfileButton.transact(request, journal: path, read: { layers[$0] }, write: { layer, data in if layer == 0 { layers[layer] = data } }))
        XCTAssertEqual(layers, [0: original, 2: original])
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        var connected = true
        XCTAssertThrowsError(
            try V3ProfileButton.transact(
                request, journal: path, read: { connected ? layers[$0] : nil },
                write: { layer, data in
                    layers[layer] = data
                    connected = false
                }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        let restore = V3ProfileButton.Request(device: device, profileID: 2, selection: .cycleProfiles, expected: .cycleDPI)
        let result = try V3ProfileButton.transact(restore, journal: path, read: { layers[$0] }, write: { layers[$0] = $1 })
        XCTAssertEqual(result, .cycleProfiles)
        XCTAssertEqual(layers, [0: original, 2: original])
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    func testDeviceAndProfileGuards() {
        let other = MouseDevice(id: "other", vendor_id: 0x1532, product_id: 0x00EA, product_name: "Basilisk V4 HyperSpeed", transport: .usb, path_b64: "", serial: "sample", firmware: nil, location_id: 1)
        let path = journal
        for request in [V3ProfileButton.Request(device: device, profileID: 0), .init(device: device, profileID: 6), .init(device: other, profileID: 1)] {
            var accesses = 0
            XCTAssertThrowsError(
                try V3ProfileButton.transact(
                    request, journal: path,
                    read: { _ in
                        accesses += 1
                        return nil
                    }, write: { _, _ in accesses += 1 }))
            XCTAssertEqual(accesses, 0)
        }
    }
}
