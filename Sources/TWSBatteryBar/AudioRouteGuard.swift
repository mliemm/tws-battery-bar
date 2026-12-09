import CoreAudio
import Foundation

/// Keeps audio routing sane while the earbuds are connected: the buds stay
/// the default output, and the microphone stays on the built-in device
/// unless the user asks for the buds' mic, so the buds keep the high
/// quality A2DP profile instead of dropping to the call profile.
enum AudioRouteGuard {
    struct AudioDevice {
        let id: AudioDeviceID
        let name: String
        let transport: UInt32
        let hasOutput: Bool
        let hasInput: Bool
    }

    // MARK: output

    /// Switches the default output to the Bluetooth output device whose name
    /// matches the given device name. Returns the device name it switched to,
    /// or nil when nothing needed to change.
    static func restoreOutput(matching deviceName: String) -> String? {
        let target = normalize(deviceName)
        guard !target.isEmpty else { return nil }
        let candidates = devices().filter { $0.hasOutput && isBluetooth($0.transport) }
        guard let match = bestMatch(in: candidates, target: target) else { return nil }
        if defaultOutputDeviceID() == match.id { return nil }
        guard setDefaultOutput(match.id) else { return nil }
        return match.name
    }

    // MARK: input

    /// With preferBuds false the default input moves off the buds whenever
    /// they are the default, which keeps them on the high quality profile.
    /// With preferBuds true the buds become the default input. When moving
    /// off the buds, the fallback device is restored if it still exists.
    static func enforceInput(
        preferBuds: Bool,
        deviceName: String,
        fallbackID: AudioDeviceID?
    ) -> String? {
        let target = normalize(deviceName)
        guard !target.isEmpty else { return nil }
        let all = devices()
        let buds = bestMatch(
            in: all.filter { $0.hasInput && isBluetooth($0.transport) },
            target: target)
        guard let buds else { return nil }
        let current = defaultInputDeviceID()
        if preferBuds {
            guard current != buds.id else { return nil }
            guard setDefaultInput(buds.id) else { return nil }
            return buds.name
        }
        guard current == buds.id else { return nil }
        if let fallbackID,
           let fallback = all.first(where: { $0.id == fallbackID && $0.hasInput }) {
            guard setDefaultInput(fallback.id) else { return nil }
            return fallback.name
        }
        if let builtIn = all.first(where: {
            $0.hasInput && $0.transport == kAudioDeviceTransportTypeBuiltIn
        }) {
            guard setDefaultInput(builtIn.id) else { return nil }
            return builtIn.name
        }
        guard let other = all.first(where: { $0.hasInput && $0.id != buds.id }) else {
            return nil
        }
        guard setDefaultInput(other.id) else { return nil }
        return other.name
    }

    /// The input device id of the Bluetooth device with the given name.
    static func inputDeviceID(matching deviceName: String) -> AudioDeviceID? {
        let target = normalize(deviceName)
        guard !target.isEmpty else { return nil }
        return bestMatch(
            in: devices().filter { $0.hasInput && isBluetooth($0.transport) },
            target: target)?.id
    }

    /// Calls the handler whenever the system default input changes, so a
    /// switch to the buds' mic is corrected right away.
    static func addDefaultInputListener(handler: @escaping () -> Void) {
        var address = propertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(systemObject, &address, DispatchQueue.main) { _, _ in
            handler()
        }
    }

    // MARK: devices

    static func devices() -> [AudioDevice] {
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
            AudioDevice(
                id: id,
                name: deviceName(id) ?? "Unknown device",
                transport: transportType(id),
                hasOutput: hasChannels(id, scope: kAudioObjectPropertyScopeOutput),
                hasInput: hasChannels(id, scope: kAudioObjectPropertyScopeInput))
        }
    }

    static func defaultOutputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice)
    }

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    private static func defaultDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = propertyAddress(selector)
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    private static func bestMatch(in devices: [AudioDevice], target: String) -> AudioDevice? {
        devices.first { normalize($0.name) == target }
            ?? devices.first {
                let name = normalize($0.name)
                return !name.isEmpty && (name.contains(target) || target.contains(name))
            }
    }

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

    private static func hasChannels(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope: scope)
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
        _ = AudioObjectSetPropertyData(
            systemObject,
            &systemAddress,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &value)
        return outputStatus == noErr
    }

    private static func setDefaultInput(_ id: AudioDeviceID) -> Bool {
        var value = id
        var address = propertyAddress(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectSetPropertyData(
            systemObject,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &value)
        return status == noErr
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
