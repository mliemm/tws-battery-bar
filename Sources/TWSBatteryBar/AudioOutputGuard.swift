import CoreAudio
import Foundation

/// Keeps the earbuds as the default audio output while they are connected.
/// macOS often leaves the default on the built-in speakers after a headset
/// reconnects, which makes the buds silent even though they are connected.
enum AudioOutputGuard {
    struct OutputDevice {
        let id: AudioDeviceID
        let name: String
        let transport: UInt32
        let hasOutput: Bool
    }

    /// Switches the default output to the Bluetooth output device whose name
    /// matches the given device name. Returns the device name it switched to,
    /// or nil when nothing needed to change.
    static func restoreOutput(matching deviceName: String) -> String? {
        let target = normalize(deviceName)
        guard !target.isEmpty else { return nil }
        let candidates = outputDevices().filter { $0.hasOutput && isBluetooth($0.transport) }
        guard !candidates.isEmpty else { return nil }
        let match = candidates.first { normalize($0.name) == target }
            ?? candidates.first {
                let name = normalize($0.name)
                return !name.isEmpty && (name.contains(target) || target.contains(name))
            }
        guard let match else { return nil }
        if defaultOutputDeviceID() == match.id { return nil }
        guard setDefaultOutput(match.id) else { return nil }
        return match.name
    }

    static func outputDevices() -> [OutputDevice] {
        var address = propertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.map { id in
            OutputDevice(
                id: id,
                name: deviceName(id) ?? "Unknown device",
                transport: transportType(id),
                hasOutput: hasOutputChannels(id))
        }
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var address = propertyAddress(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name)
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func transportType(_ id: AudioDeviceID) -> UInt32 {
        var address = propertyAddress(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport)
        return status == noErr ? transport : 0
    }

    private static func hasOutputChannels(_ id: AudioDeviceID) -> Bool {
        var address = propertyAddress(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return false
        }
        let bufferList = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { bufferList.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, bufferList) == noErr else {
            return false
        }
        let list = UnsafeMutableAudioBufferListPointer(
            bufferList.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func isBluetooth(_ transport: UInt32) -> Bool {
        transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func setDefaultOutput(_ id: AudioDeviceID) -> Bool {
        var value = id
        var outputAddress = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        let outputStatus = AudioObjectSetPropertyData(
            systemObject,
            &outputAddress,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &value)
        var systemAddress = propertyAddress(kAudioHardwarePropertyDefaultSystemOutputDevice)
        let systemStatus = AudioObjectSetPropertyData(
            systemObject,
            &systemAddress,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &value)
        return outputStatus == noErr && systemStatus == noErr
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
