// Ported from OppoPodsManager (https://github.com/Zhaoyi-ya/OppoPodsManager),
// Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

public enum OppoCommand {
    public static let battery: UInt16 = 0x0106
    public static let batteryResponse: UInt16 = 0x8106
}
