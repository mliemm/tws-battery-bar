// Ported from OppoPodsManager (https://github.com/Zhaoyi-ya/OppoPodsManager),
// Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import XCTest
import TWSCore
@testable import OppoBudsProtocol

final class OppoProtocolTests: XCTestCase {
    func testFrameEncoding() {
        let frame = OppoFrame(command: 0x0106)
        XCTAssertEqual(frame.encoded(), [0xAA, 0x07, 0x00, 0x00, 0x06, 0x01, 0xF0, 0x00, 0x00])
    }

    func testFrameEncodingWithPayload() {
        let frame = OppoFrame(command: 0x0201, payload: [0x01])
        XCTAssertEqual(frame.encoded(), [0xAA, 0x08, 0x00, 0x00, 0x01, 0x02, 0xF0, 0x01, 0x00, 0x01])
    }

    func testDecoderHandlesSplitReads() {
        var decoder = OppoFrameDecoder()
        let encoded = OppoFrame(
            command: 0x8106,
            payload: [0x00, 0x04, 0x50, 0x00, 0x50, 0x00, 0x3C, 0x00]).encoded()
        XCTAssertTrue(decoder.append(Array(encoded[0..<4])).isEmpty)
        let frames = decoder.append(Array(encoded[4...]))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].command, 0x8106)
        XCTAssertEqual(frames[0].payload, [0x00, 0x04, 0x50, 0x00, 0x50, 0x00, 0x3C, 0x00])
    }

    func testDecoderSkipsGarbageBeforeHeader() {
        var decoder = OppoFrameDecoder()
        let frames = decoder.append(
            [0x00, 0x11] + OppoFrame(command: 0x8106, payload: [0x01, 0x01, 0x50]).encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].command, 0x8106)
    }

    func testBatteryCountFourLayout() {
        let reading = OppoBatteryParser.parse([0x00, 0x04, 0x50, 0x00, 0x4B, 0x80, 0x3C, 0x00])
        XCTAssertEqual(reading?.left, BudBatteryLevel(percent: 80, charging: false))
        XCTAssertEqual(reading?.right, BudBatteryLevel(percent: 75, charging: true))
        XCTAssertEqual(reading?.caseLevel, BudBatteryLevel(percent: 60, charging: false))
    }

    func testBatteryComponentPairs() {
        let reading = OppoBatteryParser.parse([0x03, 0x01, 0x50, 0x02, 0x4B, 0x03, 0x3C])
        XCTAssertEqual(reading?.left?.percent, 80)
        XCTAssertEqual(reading?.right?.percent, 75)
        XCTAssertEqual(reading?.caseLevel?.percent, 60)
    }

    func testBatteryZeroMeansAbsent() {
        let reading = OppoBatteryParser.parse([0x03, 0x01, 0x00, 0x02, 0x4B, 0x03, 0x00])
        XCTAssertNil(reading?.left)
        XCTAssertEqual(reading?.right?.percent, 75)
        XCTAssertNil(reading?.caseLevel)
    }

    func testBatteryChargingBit() {
        let reading = OppoBatteryParser.parse([0x01, 0x01, 0xD0])
        XCTAssertEqual(reading?.left, BudBatteryLevel(percent: 80, charging: true))
    }

    func testBatteryRejectsEmptyPayload() {
        XCTAssertNil(OppoBatteryParser.parse([]))
        XCTAssertNil(OppoBatteryParser.parse([0x00]))
    }
}
