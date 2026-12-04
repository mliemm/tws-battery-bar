import Foundation

/// The OPPO buds answer a battery query with one bud at a time, so the level
/// the app reads can be higher than the pair's. macOS keeps its own value for
/// the pair, which is the lower of the two buds.
public enum BatteryMerge {
    /// The level to show for the pair when the buds reported a single bud.
    /// Returns the system value when it is lower than the bud, otherwise nil.
    public static func pairLevel(bud: Int, system: Int?) -> Int? {
        guard let system, system > 0, system < bud else { return nil }
        return system
    }
}
