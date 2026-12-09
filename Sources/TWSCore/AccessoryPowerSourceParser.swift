import Foundation

public struct AccessoryBatteryEntry: Equatable {
    public let label: String
    public let percent: Int

    public init(label: String, percent: Int) {
        self.label = label
        self.percent = percent
    }
}

public struct AccessoryPowerReading: Equatable {
    public let name: String
    public let values: [AccessoryBatteryEntry]

    public init(name: String, values: [AccessoryBatteryEntry]) {
        self.name = name
        self.values = values
    }
}

/// Parses IOKit accessory power source dictionaries (such as the Bluetooth
/// headset entries published by bluetoothd via CBPowerSource) into device
/// battery readings.
public enum AccessoryPowerSourceParser {
    private struct DeviceGroup {
        let normalizedName: String
        let displayName: String
        var isAudio: Bool
        var entriesByLabel: [String: Int]
    }

    private static let labelOrder = ["Left", "Right", "Case", "Battery"]

    public static func parse(
        descriptions: [[String: Any]],
        preferredName: String?
    ) -> AccessoryPowerReading? {
        var groups: [DeviceGroup] = []
        var indexByName: [String: Int] = [:]

        for desc in descriptions {
            guard isBluetoothTransport(desc["Transport Type"] as? String) else { continue }
            guard isPresent(desc["Is Present"]) else { continue }
            guard let rawName = desc["Name"] as? String else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalize(name)
            guard !normalized.isEmpty else { continue }
            guard let percent = batteryPercent(
                current: intValue(desc["Current Capacity"]),
                max: intValue(desc["Max Capacity"]) ?? 100
            ) else { continue }

            let label = partLabel(desc["Part Identifier"] as? String)
            let audio = isAudioCategory(desc["Accessory Category"] as? String)

            if let idx = indexByName[normalized] {
                groups[idx].isAudio = groups[idx].isAudio || audio
                groups[idx].entriesByLabel[label] = percent
            } else {
                indexByName[normalized] = groups.count
                groups.append(
                    DeviceGroup(
                        normalizedName: normalized,
                        displayName: name,
                        isAudio: audio,
                        entriesByLabel: [label: percent]
                    )
                )
            }
        }

        if let preferredName, !preferredName.isEmpty,
           let matched = groups.first(where: { nameMatches($0.displayName, preferredName) }) {
            return makeReading(from: matched)
        }
        if let audioGroup = groups.first(where: { $0.isAudio }) {
            return makeReading(from: audioGroup)
        }
        return nil
    }

    private static func makeReading(from group: DeviceGroup) -> AccessoryPowerReading? {
        let orderedLabels = labelOrder.filter { group.entriesByLabel[$0] != nil }
        let entries = orderedLabels.compactMap { label in
            group.entriesByLabel[label].map { AccessoryBatteryEntry(label: label, percent: $0) }
        }
        guard !entries.isEmpty else { return nil }
        return AccessoryPowerReading(name: group.displayName, values: entries)
    }

    private static func isBluetoothTransport(_ transport: String?) -> Bool {
        guard let transport else { return false }
        return transport.lowercased().contains("bluetooth")
    }

    private static func isPresent(_ raw: Any?) -> Bool {
        if let bool = raw as? Bool { return bool }
        if let int = raw as? Int { return int != 0 }
        return true
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let int = raw as? Int { return int }
        if let number = raw as? NSNumber { return number.intValue }
        return nil
    }

    private static func batteryPercent(current: Int?, max: Int) -> Int? {
        guard let current, current > 0, max > 0 else { return nil }
        let percent = max == 100
            ? current
            : Int((Double(current) * 100.0 / Double(max)).rounded())
        guard percent > 0, percent <= 100 else { return nil }
        return percent
    }

    private static func partLabel(_ part: String?) -> String {
        switch (part ?? "").lowercased() {
        case "left": return "Left"
        case "right": return "Right"
        case "case": return "Case"
        default: return "Battery"
        }
    }

    private static func isAudioCategory(_ category: String?) -> Bool {
        guard let lower = category?.lowercased(), !lower.isEmpty else { return false }
        return lower.contains("headset")
            || lower.contains("headphone")
            || lower.contains("audio")
            || lower.contains("speaker")
            || lower.contains("earbud")
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func nameMatches(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalize(lhs)
        let b = normalize(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }
}
