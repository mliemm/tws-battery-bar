import Foundation

/// One battery level a pair of earbuds reports for a single unit: a
/// percentage and whether that unit is charging.
public struct BudBatteryLevel: Equatable {
    public let percent: Int
    public let charging: Bool

    public init(percent: Int, charging: Bool) {
        self.percent = percent
        self.charging = charging
    }
}

/// Per unit battery for a pair of earbuds. A unit is nil when the buds did not
/// report it, which happens when a bud is out of the case or the case is shut.
public struct BudBatteryReading: Equatable {
    public let left: BudBatteryLevel?
    public let right: BudBatteryLevel?
    public let caseLevel: BudBatteryLevel?
    /// True when the device reported one level for the pair rather than one
    /// per unit, so the menu labels it Battery instead of Left.
    public let isSingleLevel: Bool

    public init(
        left: BudBatteryLevel?,
        right: BudBatteryLevel?,
        caseLevel: BudBatteryLevel?,
        isSingleLevel: Bool = false
    ) {
        self.left = left
        self.right = right
        self.caseLevel = caseLevel
        self.isSingleLevel = isSingleLevel
    }
}
