// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Darwin
import XCTest
@testable import OpenSnekHardware

/// Exercises USB HID control session behavior.
final class USBHIDControlSessionTests: XCTestCase {
    func testInterprocessLockFileNameSanitizesDeviceID() {
        XCTAssertEqual(USBHIDControlSession.interprocessLockFileName(for: "1532:00ab:00130000:usb"), "1532_00ab_00130000_usb.lock")
        XCTAssertEqual(USBHIDControlSession.interprocessLockFileName(for: ""), "unknown-usb-device.lock")
    }

    func testContendedLockTimesOutAndRecoversWhenOwnerCloses() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("open-snek-usb-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: url) }

        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        guard descriptor >= 0 else { return }
        do {
            defer { _ = close(descriptor) }
            XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
            let attempt = Task.detached { try USBHIDControlSession.withDeviceLock(at: url, wait: .milliseconds(30)) { XCTFail("Contended HID operation ran") } }
            do {
                try await attempt.value
                XCTFail("Contended HID lock succeeded")
            } catch BridgeError.usbControlBusy {
                // An independent open in the same process competes for the same lock.
            }
        }

        XCTAssertEqual(try USBHIDControlSession.withDeviceLock(at: url, wait: .zero) { 7 }, 7)
    }

    func testNestedLockRemainsExclusiveUntilOuterBodyThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("open-snek-usb-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(
            try USBHIDControlSession.withDeviceLock(at: url, wait: .zero) {
                XCTAssertEqual(try USBHIDControlSession.withDeviceLock(at: url, wait: .zero) { 7 }, 7)
                let descriptor = open(url.path, O_RDWR | O_CLOEXEC)
                XCTAssertGreaterThanOrEqual(descriptor, 0)
                guard descriptor >= 0 else { throw BridgeError.commandFailed("Could not open test lock") }
                defer { _ = close(descriptor) }
                XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), -1)
                XCTAssertEqual(errno, EWOULDBLOCK)
                throw BridgeError.commandFailed("Test body failed")
            })

        XCTAssertEqual(try USBHIDControlSession.withDeviceLock(at: url, wait: .zero) { 8 }, 8)
    }

    func testPreferredTransactionIDBypassesCachedCandidateAndRescan() {
        XCTAssertEqual(USBHIDControlSession.transactionCandidates(preferredTransactionID: 0x1F, cachedTransactionID: 0x3F), [0x1F])
        XCTAssertEqual(USBHIDControlSession.transactionCandidates(preferredTransactionID: 0x1F, cachedTransactionID: nil), [0x1F])
    }

    func testFallbackTransactionCandidateUsesSingleValue() {
        XCTAssertEqual(USBHIDControlSession.transactionCandidates(preferredTransactionID: nil, cachedTransactionID: 0x3F), [0x3F])
        XCTAssertEqual(USBHIDControlSession.transactionCandidates(preferredTransactionID: nil, cachedTransactionID: nil), [0x1F])
    }
}
