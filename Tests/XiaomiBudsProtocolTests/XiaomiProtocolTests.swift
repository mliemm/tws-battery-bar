// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import XCTest
import TWSCore
@testable import XiaomiBudsProtocol

final class XiaomiProtocolTests: XCTestCase {
    // MARK: framing

    func testFrameEncoding() {
        let frame = RCSPFrame(flags: 0xC4, opcode: 0x02, body: [0x04, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(
            frame.encoded(),
            [0xFE, 0xDC, 0xBA, 0xC4, 0x02, 0x00, 0x05, 0x04, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF])
    }

    func testFrameAccessors() {
        let command = RCSPFrame(flags: 0xC0, opcode: 0x02, body: [0x04, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertTrue(command.isCommand)
        XCTAssertEqual(command.sequence, 0x04)
        XCTAssertNil(command.status)
        XCTAssertEqual(command.payload, [0xFF, 0xFF, 0xFF, 0xFF])

        let response = RCSPFrame(flags: 0x04, opcode: 0x02, body: [0x00, 0x04, 0x5E])
        XCTAssertFalse(response.isCommand)
        XCTAssertEqual(response.sequence, 0x04)
        XCTAssertEqual(response.status, 0x00)
        XCTAssertEqual(response.payload, [0x5E])

        let empty = RCSPFrame(flags: 0x04, opcode: 0x0E, body: [])
        XCTAssertNil(empty.sequence)
        XCTAssertNil(empty.status)
        XCTAssertEqual(empty.payload, [])
    }

    func testDecoderReassemblesSplitReads() throws {
        var decoder = RCSPFrameDecoder()
        let encoded = RCSPFrame(flags: 0xC0, opcode: 0x02, body: [0x04, 0xFF, 0xFF, 0xFF, 0xFF]).encoded()
        XCTAssertTrue(decoder.append(Array(encoded[0..<5])).isEmpty)
        let frames = decoder.append(Array(encoded[5...]))
        XCTAssertEqual(frames.count, 1)
        let frame = try XCTUnwrap(frames.first)
        XCTAssertEqual(frame.flags, 0xC0)
        XCTAssertEqual(frame.opcode, 0x02)
        XCTAssertEqual(frame.body, [0x04, 0xFF, 0xFF, 0xFF, 0xFF])
    }

    func testDecoderKeepsPartialMagicAcrossReads() throws {
        var decoder = RCSPFrameDecoder()
        // The read ends inside the magic word, so the decoder has to hold the
        // two bytes it has and finish the frame on the next read.
        XCTAssertTrue(decoder.append([0x00, 0x11, 0xFE, 0xDC]).isEmpty)
        let rest = Array(RCSPFrame(flags: 0x04, opcode: 0x0E, body: [0x00, 0x03]).encoded().dropFirst(2))
        let frames = decoder.append(rest)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(try XCTUnwrap(frames.first).opcode, 0x0E)
    }

    func testDecoderAcceptsBodyAtTheLimit() throws {
        var decoder = RCSPFrameDecoder()
        let body = [UInt8](repeating: 0x5A, count: RCSPFrame.maxBody)
        let frames = decoder.append(RCSPFrame(flags: 0x04, opcode: 0x0E, body: body).encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(try XCTUnwrap(frames.first).body.count, RCSPFrame.maxBody)
    }

    func testDecoderSkipsGarbageBeforeMagic() throws {
        var decoder = RCSPFrameDecoder()
        let frames = decoder.append(
            [0x00, 0x11, 0x22] + RCSPFrame(flags: 0x04, opcode: 0x0E, body: [0x00, 0x03]).encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(try XCTUnwrap(frames.first).opcode, 0x0E)
    }

    func testDecoderResyncsAfterWrongTerminator() throws {
        var decoder = RCSPFrameDecoder()
        var broken = RCSPFrame(flags: 0x04, opcode: 0x0E, body: [0x00, 0x03]).encoded()
        broken[broken.count - 1] = 0x00
        let frames = decoder.append(
            broken + RCSPFrame(flags: 0x04, opcode: 0xF4, body: [0x00, 0x04]).encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(try XCTUnwrap(frames.first).opcode, 0xF4)
    }

    func testDecoderRejectsBodyLengthAboveMaxBody() throws {
        var decoder = RCSPFrameDecoder()
        var oversized = RCSPFrame.magic
        // A body length of 0x0401, one byte over the limit.
        oversized.append(contentsOf: [0x04, 0x0E, 0x04, 0x01])
        XCTAssertTrue(decoder.append(oversized).isEmpty)
        let frames = decoder.append(RCSPFrame(flags: 0x04, opcode: 0x0E, body: [0x00, 0x03]).encoded())
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(try XCTUnwrap(frames.first).opcode, 0x0E)
    }

    // MARK: battery

    /// The attribute list a Redmi Buds 3 Pro answered a GetTargetInfo query
    /// with, after the status and sequence bytes.
    private static let capturedTargetInfo: [UInt8] = [
        0x11, 0x00, 0x52, 0x65, 0x64, 0x6D, 0x69, 0x20, 0x42, 0x75, 0x64, 0x73, 0x20, 0x33, 0x20, 0x50, 0x72, 0x6F,
        0x05, 0x01, 0x11, 0x11, 0x11, 0x11,
        0x02, 0x02, 0x5E,
        0x05, 0x03, 0x5A, 0x4D, 0xEA, 0x0B,
        0x02, 0x04, 0x01,
        0x02, 0x05, 0x00,
        0x03, 0x06, 0x11, 0x11,
        0x02, 0x08, 0x01,
        0x04, 0x07, 0x5E, 0x5E, 0x2C,
        0x02, 0x0D, 0x02,
        0x02,
    ]

    func testBatteryParseOfCapturedTargetInfo() {
        let reading = XiaomiBatteryParser.parseTargetInfo(Self.capturedTargetInfo)
        XCTAssertEqual(reading?.left, BudBatteryLevel(percent: 94, charging: false))
        XCTAssertEqual(reading?.right, BudBatteryLevel(percent: 94, charging: false))
        XCTAssertEqual(reading?.caseLevel, BudBatteryLevel(percent: 44, charging: false))
    }

    func testBatteryChargingBit() {
        let reading = XiaomiBatteryParser.parseTargetInfo([0x04, 0x07, 0xDC, 0x5C, 0x2C])
        XCTAssertEqual(reading?.left, BudBatteryLevel(percent: 92, charging: true))
        XCTAssertEqual(reading?.right, BudBatteryLevel(percent: 92, charging: false))
        XCTAssertEqual(reading?.caseLevel, BudBatteryLevel(percent: 44, charging: false))
    }

    /// The Redmi Buds 6 Lite answers with one byte and two absent units, so the
    /// level is the pair's, not the left bud's.
    func testBatterySingleUnitIsThePairLevel() {
        let reading = XiaomiBatteryParser.parseTargetInfo([0x04, 0x07, 0x53, 0xFF, 0xFF])
        XCTAssertEqual(reading?.left, BudBatteryLevel(percent: 83, charging: false))
        XCTAssertNil(reading?.right)
        XCTAssertNil(reading?.caseLevel)
        XCTAssertEqual(reading?.isSingleLevel, true)
    }

    func testBatteryThreeUnitsArePerUnit() {
        let reading = XiaomiBatteryParser.parseTargetInfo([0x04, 0x07, 0x5E, 0x5E, 0x2C])
        XCTAssertEqual(reading?.isSingleLevel, false)
    }

    /// One bud present in the second slot is a per unit report, not a pair
    /// level, so the menu keeps the Right label.
    func testBatteryOneBudInTheSecondSlotIsNotThePairLevel() {
        let reading = XiaomiBatteryParser.parseTargetInfo([0x04, 0x07, 0xFF, 0x53, 0xFF])
        XCTAssertNil(reading?.left)
        XCTAssertEqual(reading?.right, BudBatteryLevel(percent: 83, charging: false))
        XCTAssertEqual(reading?.isSingleLevel, false)
    }

    func testBatteryNoReadingMeansAbsent() {
        XCTAssertNil(XiaomiBatteryParser.parseTargetInfo([0x04, 0x07, 0xFF, 0xFF, 0xFF]))
    }

    func testBatteryMissingAttributeSevenReturnsNil() {
        XCTAssertNil(XiaomiBatteryParser.parseTargetInfo([]))
        XCTAssertNil(XiaomiBatteryParser.parseTargetInfo([0x02, 0x01, 0x11]))
    }

    func testBatteryTruncatedRecordStopsTheWalk() {
        // The first record claims ten value bytes but only two follow, so the
        // walk stops before it reaches attribute 7.
        XCTAssertNil(XiaomiBatteryParser.parseTargetInfo([0x0A, 0x01, 0x11, 0x11, 0x04, 0x07, 0x5E, 0x5E, 0x2C]))
    }

    func testBatteryZeroLengthRecordStopsTheWalk() {
        XCTAssertNil(XiaomiBatteryParser.parseTargetInfo([0x00, 0x07, 0x5E, 0x5E, 0x2C]))
    }

    // MARK: SAFER+

    func testSaferPlusMatchesCapturedResponses() throws {
        let pairs = [
            ("dd3b5c5dfbe669841c2e8184758e6600", "bd045394ac592ff44ebec218fe5563e9"),
            ("785af7fbb2609cc774c27d69d13621b9", "ffdc816635b6d1a4887ae142f6227ccc"),
            ("f72c67873c8a3a67a5ffff5c018f4b0a", "1bf76a9f5b2bce90ba6dc4e311022f16"),
            ("cf8f239c78fb41ea13a8b8932a6e9441", "5497ce0afc1bb3845683eb21a98b99c5"),
        ]
        for (challenge, expected) in pairs {
            XCTAssertEqual(
                SaferPlus.response(challenge: try bytes(from: challenge)),
                try bytes(from: expected),
                "challenge \(challenge)")
        }
    }

    func testSaferPlusRejectsWrongChallengeLength() {
        XCTAssertNil(SaferPlus.response(challenge: []))
        XCTAssertNil(SaferPlus.response(challenge: [UInt8](repeating: 0, count: 15)))
        XCTAssertNil(SaferPlus.response(challenge: [UInt8](repeating: 0, count: 17)))
    }

    // MARK: model

    func testModelAuthentication() {
        XCTAssertTrue(XiaomiModel.requiresAuthentication(name: "Redmi Buds 3 Pro"))
        XCTAssertFalse(XiaomiModel.requiresAuthentication(name: "Redmi Buds 5"))
    }

    // MARK: helpers

    private func bytes(from hex: String) throws -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(try XCTUnwrap(UInt8(hex[index..<next], radix: 16), "bad hex \(hex)"))
            index = next
        }
        return bytes
    }
}
