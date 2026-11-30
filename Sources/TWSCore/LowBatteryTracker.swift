public enum BatteryEvent: Equatable {
    case low
    case critical
}

/// Decides when a battery level deserves a notification, so each warning
/// fires once per charge cycle instead of on every poll. A level above a
/// threshold plus the hysteresis margin clears that threshold again.
public struct LowBatteryTracker {
    public let lowThreshold: Int
    public let criticalThreshold: Int

    private var lowNotified: Bool
    private var criticalNotified: Bool
    private let hysteresis = 5

    public init(lowThreshold: Int, criticalThreshold: Int) {
        let low = min(100, max(0, lowThreshold))
        self.lowThreshold = low
        self.criticalThreshold = min(low, max(0, criticalThreshold))
        lowNotified = false
        criticalNotified = false
    }

    public mutating func evaluate(_ level: Int) -> BatteryEvent? {
        if level > lowThreshold + hysteresis {
            lowNotified = false
        }
        if level > criticalThreshold + hysteresis {
            criticalNotified = false
        }
        if level <= criticalThreshold, !criticalNotified {
            criticalNotified = true
            lowNotified = true
            return .critical
        }
        if level <= lowThreshold, !lowNotified {
            lowNotified = true
            return .low
        }
        return nil
    }

    public mutating func reset() {
        lowNotified = false
        criticalNotified = false
    }
}
