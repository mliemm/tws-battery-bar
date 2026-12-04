import XCTest
@testable import TWSCore

final class BatteryMergeTests: XCTestCase {
    func testUsesSystemValueWhenLower() {
        XCTAssertEqual(BatteryMerge.pairLevel(bud: 100, system: 90), 90)
    }

    func testIgnoresSystemValueWhenNotLower() {
        XCTAssertNil(BatteryMerge.pairLevel(bud: 90, system: 90))
        XCTAssertNil(BatteryMerge.pairLevel(bud: 80, system: 90))
    }

    func testIgnoresMissingSystemValue() {
        XCTAssertNil(BatteryMerge.pairLevel(bud: 100, system: nil))
        XCTAssertNil(BatteryMerge.pairLevel(bud: 100, system: 0))
    }
}
