import XCTest
@testable import TWSCore

final class AccessoryPowerSourceParserTests: XCTestCase {
    func testParsesSingleBluetoothHeadset() {
        let descriptions: [[String: Any]] = [
            [
                "Name": "InternalBattery-0",
                "Transport Type": "Internal",
                "Current Capacity": 80,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
            [
                "Name": "OPPO Enco Buds2 Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headset",
                "Part Identifier": "Single",
                "Current Capacity": 90,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
        ]

        let reading = AccessoryPowerSourceParser.parse(
            descriptions: descriptions,
            preferredName: "OPPO Enco Buds2 Pro"
        )
        XCTAssertEqual(
            reading,
            AccessoryPowerReading(
                name: "OPPO Enco Buds2 Pro",
                values: [AccessoryBatteryEntry(label: "Battery", percent: 90)]
            )
        )
    }

    func testGroupsMultiPartEarbudsInOrder() {
        let descriptions: [[String: Any]] = [
            [
                "Name": "AirPods Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headphones",
                "Part Identifier": "Case",
                "Current Capacity": 60,
                "Max Capacity": 100,
                "Is Present": true,
            ],
            [
                "Name": "AirPods Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headphones",
                "Part Identifier": "Right",
                "Current Capacity": 85,
                "Max Capacity": 100,
                "Is Present": true,
            ],
            [
                "Name": "AirPods Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headphones",
                "Part Identifier": "Left",
                "Current Capacity": 80,
                "Max Capacity": 100,
                "Is Present": true,
            ],
        ]

        let reading = AccessoryPowerSourceParser.parse(
            descriptions: descriptions,
            preferredName: nil
        )
        XCTAssertEqual(
            reading,
            AccessoryPowerReading(
                name: "AirPods Pro",
                values: [
                    AccessoryBatteryEntry(label: "Left", percent: 80),
                    AccessoryBatteryEntry(label: "Right", percent: 85),
                    AccessoryBatteryEntry(label: "Case", percent: 60),
                ]
            )
        )
    }

    func testIgnoresNonAudioAccessoryWhenNoPreferredNameMatches() {
        let descriptions: [[String: Any]] = [
            [
                "Name": "VXE R1SE+",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Mouse",
                "Current Capacity": 75,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
        ]

        XCTAssertNil(
            AccessoryPowerSourceParser.parse(
                descriptions: descriptions,
                preferredName: "OPPO Enco Buds2 Pro"
            )
        )
    }

    func testIgnoresNotPresentOrZeroCapacity() {
        let descriptions: [[String: Any]] = [
            [
                "Name": "OPPO Enco Buds2 Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headset",
                "Current Capacity": 100,
                "Max Capacity": 100,
                "Is Present": 0,
            ],
            [
                "Name": "Other Buds",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headset",
                "Current Capacity": 0,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
        ]

        XCTAssertNil(
            AccessoryPowerSourceParser.parse(
                descriptions: descriptions,
                preferredName: nil
            )
        )
    }

    func testMatchesPartialPreferredName() {
        let descriptions: [[String: Any]] = [
            [
                "Name": "OPPO Enco Buds2 Pro",
                "Transport Type": "Bluetooth",
                "Accessory Category": "Headset",
                "Current Capacity": 70,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
        ]

        let reading = AccessoryPowerSourceParser.parse(
            descriptions: descriptions,
            preferredName: "Enco Buds2 Pro"
        )
        XCTAssertEqual(reading?.values, [AccessoryBatteryEntry(label: "Battery", percent: 70)])
    }
}
