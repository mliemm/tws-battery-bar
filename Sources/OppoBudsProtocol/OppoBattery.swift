// Ported from OppoPodsManager (https://github.com/Zhaoyi-ya/OppoPodsManager),
// Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation
import TWSCore

public enum OppoBatteryParser {
    /// Parses a 0x8106 query response or a 0x0204 notification payload.
    public static func parse(_ payload: [UInt8]) -> BudBatteryReading? {
        var data = payload
        // The 0x8106 query response starts with a status byte, the 0x0204
        // notification starts with the count directly.
        if data.count >= 2, data[0] == 0 {
            data.removeFirst()
        }
        guard !data.isEmpty else { return nil }
        let count = Int(data[0])
        if count == 4, data.count >= 7 {
            return BudBatteryReading(
                left: level(data[1], data[2] != 0),
                right: level(data[3], data[4] != 0),
                caseLevel: level(data[5], data[6] != 0))
        }
        if count > 0, count <= 8, data.count >= 1 + count * 2 {
            var left: BudBatteryLevel?
            var right: BudBatteryLevel?
            var caseLevel: BudBatteryLevel?
            for index in 0..<count {
                apply(data[1 + index * 2], data[2 + index * 2], &left, &right, &caseLevel)
            }
            guard left != nil || right != nil || caseLevel != nil else { return nil }
            return BudBatteryReading(left: left, right: right, caseLevel: caseLevel)
        }
        // Some devices omit the count and send component/raw pairs directly.
        var left: BudBatteryLevel?
        var right: BudBatteryLevel?
        var caseLevel: BudBatteryLevel?
        var index = 0
        while index + 1 < data.count {
            apply(data[index], data[index + 1], &left, &right, &caseLevel)
            index += 2
        }
        guard left != nil || right != nil || caseLevel != nil else { return nil }
        return BudBatteryReading(left: left, right: right, caseLevel: caseLevel)
    }

    private static func level(_ percent: UInt8, _ charging: Bool) -> BudBatteryLevel? {
        percent == 0 ? nil : BudBatteryLevel(percent: Int(percent), charging: charging)
    }

    private static func apply(
        _ component: UInt8,
        _ raw: UInt8,
        _ left: inout BudBatteryLevel?,
        _ right: inout BudBatteryLevel?,
        _ caseLevel: inout BudBatteryLevel?
    ) {
        let percent = raw & 0x7F
        // 0 means the bud or case is not present, not a real empty battery.
        if percent == 0 { return }
        let level = BudBatteryLevel(percent: Int(percent), charging: (raw & 0x80) != 0)
        switch component {
        case 1: left = level
        case 2: right = level
        case 3: caseLevel = level
        default: break
        }
    }
}
