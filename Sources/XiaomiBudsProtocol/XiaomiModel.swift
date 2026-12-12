// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

/// Which Xiaomi models need the SAFER+ handshake before they answer anything
/// on the RCSP channel.
public enum XiaomiModel {
    /// Only the Redmi Buds 3 Pro needs the handshake. Every other model
    /// answers the battery query directly.
    public static func requiresAuthentication(name: String) -> Bool {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return normalized.contains("buds3pro")
    }
}
