import XCTest
@testable import TWSCore

final class LowBatteryTrackerTests: XCTestCase {
    func testDescendingSequenceFiresLowThenCriticalOnce() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        XCTAssertNil(tracker.evaluate(25))
        XCTAssertEqual(tracker.evaluate(20), .low)
        XCTAssertNil(tracker.evaluate(15))
        XCTAssertEqual(tracker.evaluate(10), .critical)
        XCTAssertNil(tracker.evaluate(5))
        XCTAssertNil(tracker.evaluate(10))
    }

    func testRechargeResetsWarnings() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        _ = tracker.evaluate(20)
        _ = tracker.evaluate(10)
        XCTAssertNil(tracker.evaluate(30))
        XCTAssertEqual(tracker.evaluate(20), .low)
        XCTAssertEqual(tracker.evaluate(10), .critical)
    }

    func testHysteresisPreventsFlapping() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        XCTAssertEqual(tracker.evaluate(20), .low)
        // Above threshold plus hysteresis clears the flag again.
        XCTAssertNil(tracker.evaluate(26))
        XCTAssertEqual(tracker.evaluate(20), .low)
        // Inside the hysteresis band nothing clears, so no repeat warning.
        XCTAssertNil(tracker.evaluate(25))
        XCTAssertNil(tracker.evaluate(20))
    }

    func testCriticalAboveLowIsClamped() {
        var tracker = LowBatteryTracker(lowThreshold: 15, criticalThreshold: 30)
        XCTAssertEqual(tracker.criticalThreshold, 15)
        XCTAssertEqual(tracker.evaluate(14), .critical)
    }

    func testResetClearsFlags() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        _ = tracker.evaluate(20)
        tracker.reset()
        XCTAssertEqual(tracker.evaluate(20), .low)
    }

    func testZeroLevelReportsCriticalOnlyOnce() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        XCTAssertEqual(tracker.evaluate(0), .critical)
        XCTAssertNil(tracker.evaluate(0))
    }

    func testHealthyLevelsNeverFire() {
        var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
        XCTAssertNil(tracker.evaluate(100))
        XCTAssertNil(tracker.evaluate(21))
    }
}
