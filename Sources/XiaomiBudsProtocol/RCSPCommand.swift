// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

/// The RCSP opcodes the battery read uses.
public enum RCSPCommand {
    public static let getTargetInfo: UInt8 = 0x02
    public static let reportStatus: UInt8 = 0x0E
    public static let authChallenge: UInt8 = 0x50
    public static let authConfirm: UInt8 = 0x51
    public static let notifyConfig: UInt8 = 0xF4
}

/// The RCSP flag bits the battery read uses.
public enum RCSPFlag {
    public static let command: UInt8 = 0x80
    public static let wantsResponse: UInt8 = 0x40
    public static let app: UInt8 = 0x04
}
