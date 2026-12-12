import TWSCore

/// What a vendor RFCOMM battery read ended with.
enum VendorReadOutcome {
    case reading(BudBatteryReading)
    case rfcommOpenTimedOut
    case failed
}
