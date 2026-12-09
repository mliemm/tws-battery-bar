import Darwin
import Foundation
import IOBluetooth
import IOKit.ps
import ObjectiveC
import TWSCore

struct ClassicBatteryReading {
    let name: String
    let values: [BatteryValue]
}

/// Reads the battery percentage that macOS itself received from connected
/// classic Bluetooth devices. Prefers live IOKit accessory power sources
/// (published by bluetoothd for Control Center and the Batteries widget),
/// falling back to private IOBluetoothDevice getters when absent.
enum ClassicBatteryReader {
    private static let audioVideoMajorClass: BluetoothDeviceClassMajor = 0x04
    /// kIOPSSourceTypeAccessories in IOKit Power Sources.
    private static let accessoryPowerSourceType: Int32 = 4

    private typealias CopyPowerSourcesByTypeFn = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    private static let copyPowerSourcesByType: CopyPowerSourcesByTypeFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") else {
            return nil
        }
        return unsafeBitCast(symbol, to: CopyPowerSourcesByTypeFn.self)
    }()

    static func read(preferredName: String?) -> ClassicBatteryReading? {
        if let accessory = readAccessoryPowerSource(preferredName: preferredName) {
            return accessory
        }
        return readIOBluetoothGetters(preferredName: preferredName)
    }

    private static func readAccessoryPowerSource(preferredName: String?) -> ClassicBatteryReading? {
        let blob: CFTypeRef?
        if let fn = copyPowerSourcesByType {
            blob = fn(accessoryPowerSourceType)?.takeRetainedValue()
        } else {
            blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        }
        guard let blob,
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        let descriptions: [[String: Any]] = list.compactMap { source in
            IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any]
        }
        guard let parsed = AccessoryPowerSourceParser.parse(
            descriptions: descriptions,
            preferredName: preferredName
        ) else { return nil }

        return ClassicBatteryReading(
            name: parsed.name,
            values: parsed.values.map { BatteryValue(label: $0.label, percent: $0.percent) }
        )
    }

    private static func readIOBluetoothGetters(preferredName: String?) -> ClassicBatteryReading? {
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
