import Foundation
import IOBluetooth
import ObjectiveC

struct ClassicBatteryReading {
    let name: String
    let values: [BatteryValue]
}

/// Reads the battery percentage that macOS itself received from connected
/// classic Bluetooth devices. Headsets report it over their audio profiles,
/// and macOS stores it in private IOBluetoothDevice getters. The getters
/// are verified for presence and return type before every call; 0 means
/// the device has reported nothing for that battery.
enum ClassicBatteryReader {
    private static let audioVideoMajorClass: BluetoothDeviceClassMajor = 0x04

    static func read(preferredName: String?) -> ClassicBatteryReading? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }

        if let preferredName, !preferredName.isEmpty {
            for device in devices where device.isConnected() {
                let name = bestName(device)
                if BatteryMonitor.normalize(name) == BatteryMonitor.normalize(preferredName),
                   let result = reading(for: device, name: name) {
                    return result
                }
            }
        }
        for device in devices where device.isConnected() {
            guard device.deviceClassMajor == audioVideoMajorClass else { continue }
            let name = bestName(device)
            if let result = reading(for: device, name: name) {
                return result
            }
        }
        return nil
    }

    private static func reading(for device: IOBluetoothDevice, name: String) -> ClassicBatteryReading? {
        let left = percent(device, "batteryPercentLeft")
        let right = percent(device, "batteryPercentRight")
        let caseValue = percent(device, "batteryPercentCase")
        var values: [BatteryValue] = []
        if left > 0 { values.append(BatteryValue(label: "Left", percent: left)) }
        if right > 0 { values.append(BatteryValue(label: "Right", percent: right)) }
        if caseValue > 0 { values.append(BatteryValue(label: "Case", percent: caseValue)) }
        if !values.isEmpty {
            return ClassicBatteryReading(name: name, values: values)
        }
        let single = percent(device, "batteryPercentSingle")
        if single > 0, single <= 100 {
            return ClassicBatteryReading(
                name: name,
                values: [BatteryValue(label: "Battery", percent: single)])
        }
        return nil
    }

    private static func bestName(_ device: IOBluetoothDevice) -> String {
        let name = (device.name as String?) ?? (device.nameOrAddress as String?)
        guard let name, !name.isEmpty else { return "Unnamed device" }
        return name
    }

    /// Calls an unsigned char returning private getter. The selector must
    /// exist and be declared with exactly that return type, otherwise the
    /// value counts as missing instead of being read.
    private static func percent(_ device: IOBluetoothDevice, _ selectorName: String) -> Int {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(IOBluetoothDevice.self, selector) else { return 0 }
        let returnType = method_copyReturnType(method)
        let type = String(cString: returnType)
        free(returnType)
        guard type == "C" else { return 0 }
        let implementation = method_getImplementation(method)
        let function = unsafeBitCast(
            implementation,
            to: (@convention(c) (AnyObject, Selector) -> UInt8).self)
        return Int(function(device, selector))
    }
}
