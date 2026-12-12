// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation
import TWSCore

/// Reads the battery out of a GetTargetInfo answer, which is a list of
/// length, type, value records.
public enum XiaomiBatteryParser {
    /// The attribute that carries one battery byte per unit, in the order
    /// left, right, case.
    private static let batteryAttribute: UInt8 = 7

    /// The byte a unit reports when it has no reading, such as a bud sitting
    /// in a shut case.
    private static let noReading: UInt8 = 0xFF

    public static func parseTargetInfo(_ payload: [UInt8]) -> BudBatteryReading? {
        var units: [UInt8]?
        var index = 0
        while index < payload.count {
            let length = Int(payload[index])
            // A zero length record, or one that runs past the payload, means
            // the list is damaged: stop rather than read past the end.
            guard length > 0, index + 1 + length <= payload.count else { break }
            let type = payload[index + 1]
            if type == batteryAttribute {
                units = Array(payload[(index + 2)..<(index + 1 + length)])
            }
            index += 1 + length
        }
        guard let units, !units.isEmpty else { return nil }
        let levels = units.map(level)
        let present = levels.compactMap { $0 }
        guard !present.isEmpty else { return nil }
        // A lone level in the first slot is the pair's, not the left bud's,
        // which is how the budget models such as the Redmi Buds 6 Lite report.
        // A device that reports per unit sends both buds whenever both are in
        // use, so one present unit means the device has a single level.
        let singleLevel = present.count == 1 && levels.count > 0 && levels[0] != nil
        return BudBatteryReading(
            left: levels.count > 0 ? levels[0] : nil,
            right: levels.count > 1 ? levels[1] : nil,
            caseLevel: levels.count > 2 ? levels[2] : nil,
            isSingleLevel: singleLevel)
    }

    /// The low seven bits are the level, bit 7 is the charging flag, and 0xFF
    /// means the unit has no reading.
    private static func level(_ byte: UInt8) -> BudBatteryLevel? {
        guard byte != noReading else { return nil }
        return BudBatteryLevel(percent: Int(byte & 0x7F), charging: byte & 0x80 != 0)
    }
}
