// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import OpenSnekCore
import XCTest
@testable import OpenSnek

/// Exercises live stage resolution and guards against replaying outdated menu actions.
final class MenuDPIStagesTests: XCTestCase {
    private let values = [1600, 2000, 2400, 2800]
    private func pair(_ dpi: Int) -> DpiPair { DpiPair(x: dpi, y: dpi) }

    private func menu(_ rows: [Int], active: Int? = 1, live: Int? = 2000, id: String = "mouse", profile: Int? = 1, logical: [Int]? = nil) -> MenuDPIStages? {
        MenuDPIStages(deviceID: id, profile: profile, stages: DpiStages(active_stage: active, values: rows), live: live.map(pair), logical: logical?.map(pair))
    }

    func testFourLiveStagesOverrideOldThreeStageDraft() throws {
        let view = try XCTUnwrap(menu(values, logical: [800, 1600, 3200]))
        XCTAssertEqual(view.pairs.map(\.x), values)
        XCTAssertEqual(view.active, 1)
        XCTAssertEqual(view.activePair, pair(2000))
        for index in values.indices { XCTAssertEqual(view.selection(index, current: view), DevicePatch(activeStage: index)) }
        XCTAssertNil(view.selection(-1, current: view))
        XCTAssertNil(view.selection(values.count, current: view))
    }

    func testUniqueLiveMatchCorrectsStaleIndex() {
        XCTAssertEqual(menu(values, active: 0, live: 2800)?.active, 3)
        XCTAssertEqual(menu(values, active: nil, live: 1600)?.active, 0)
        XCTAssertEqual(menu(values, active: 3, live: nil)?.activePair, pair(2800))
        XCTAssertNil(menu(values, active: 4, live: nil)?.active)
        XCTAssertNil(menu(values, active: 1, live: 1200)?.active)
    }

    func testAmbiguousDuplicatesNeedMatchingIndex() {
        XCTAssertEqual(menu([2000, 1600, 2000], active: 2)?.active, 2)
        XCTAssertNil(menu([2000, 1600, 2000], active: 1)?.active)
        XCTAssertNil(menu([2000, 1600, 2000], active: nil)?.active)
    }

    func testMissingAndMalformedTablesNeverShowSampleStages() {
        XCTAssertNil(menu([]))
        XCTAssertNil(menu([0, 2000]))
        XCTAssertNil(menu(values + [3000, 4000]))
        XCTAssertNil(MenuDPIStages(deviceID: "mouse", profile: nil, stages: DpiStages(active_stage: 1, values: nil), live: pair(2000)))
        XCTAssertEqual(menu([2000], active: 0)?.activePair, pair(2000))
    }

    func testConfirmedPaddingDoesNotHideRealFifthStage() {
        XCTAssertEqual(menu(values + [2800], logical: values)?.pairs.count, 4)
        XCTAssertEqual(menu(values + [2800])?.pairs.count, 5)
        XCTAssertEqual(menu(values + [2800], active: 4, live: 2800, logical: values)?.active, 4)
        XCTAssertEqual(menu(values + [3200], logical: values)?.pairs.count, 5)
    }

    func testOldActionsCannotWriteToAnotherMouseSlotOrTable() throws {
        let old = try XCTUnwrap(menu(values))
        for other in [menu(values, id: "second"), menu(values, profile: 2), menu([800, 1600, 3200]), nil] {
            XCTAssertNil(old.selection(2, current: other))
            XCTAssertNil(old.editing(pair(2100), current: other))
        }
        let changed = menu(values, active: 3, live: 2800)
        XCTAssertNil(old.editing(pair(2100), current: changed))
        XCTAssertEqual(old.selection(2, current: changed), DevicePatch(activeStage: 2))
    }

    func testSplitAxesAndSliderEditPreserveOtherStages() throws {
        let rows = [pair(1600), DpiPair(x: 1600, y: 2000), pair(2800)]
        let view = try XCTUnwrap(MenuDPIStages(deviceID: "mouse", profile: nil, stages: DpiStages(active_stage: 0, values: nil, pairs: rows), live: rows[1]))
        XCTAssertEqual(view.active, 1)
        let replacement = DpiPair(x: 1600, y: 2100)
        let edit = try XCTUnwrap(view.editing(replacement, current: view))
        XCTAssertEqual(edit.pairs, [rows[0], replacement, rows[2]])
        XCTAssertEqual(edit.activeStage, 1)
        XCTAssertEqual(edit.scalar, replacement)
        XCTAssertNil(view.editing(rows[1], current: view))
    }
}
