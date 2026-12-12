import CoreBluetooth
import Foundation
import IOBluetooth
import TWSCore

struct BatteryValue: Equatable {
    let label: String
    let percent: Int
}

struct CandidateInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let rssi: Int
    let isSystemConnected: Bool
    let advertisesBatteryService: Bool
}

/// Reads the standard Bluetooth LE Battery Service (0x180F, characteristic
/// 0x2A19) from the chosen earbuds. Each check connects, reads, then
/// disconnects, so the BLE link stays free for the vendor phone app.
final class BatteryMonitor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onBluetoothState: ((String) -> Void)?
    var onCandidates: (([CandidateInfo]) -> Void)?
    var onReading: ((String, [BatteryValue]) -> Void)?
    var onAttemptFailed: ((String) -> Void)?
    var onDeviceChosen: ((String, String) -> Void)?
    var onDisconnected: ((String) -> Void)?
    var onConnected: (() -> Void)?

    var selectedUUIDString: String? {
        didSet {
            if oldValue != selectedUUIDString { clearCurrentAttempt() }
        }
    }
    var selectedName: String?

    private(set) var candidateInfos: [CandidateInfo] = []

    private var manager: CBCentralManager!
    private var target: CBPeripheral?
    private var targetName = ""
    private var candidates: [String: CBPeripheral] = [:]
    private var candidateData: [String: CandidateInfo] = [:]
    private var batteryCharacteristics: [CBCharacteristic] = []
    private var collectedValues: [Int: Int] = [:]
    private var unavailableIndexes: Set<Int> = []
    private var servicesToProcess = 0
    private var processedServices = 0
    private var serviceCharacteristicLog: [String] = []
    private var attempting = false
    private var scanning = false
    private var watchdog: Timer?
    private var scanStopTimer: Timer?
    private var connectedClassicNames: Set<String> = []
    private var audioPairedNames: Set<String> = []
    private var classicNamesRefreshed: Date?
    private let oppoClient = OppoRFCOMMClient()
    private var oppoReadInFlight = false
    private let xiaomiClient = XiaomiRFCOMMClient()
    private var xiaomiReadInFlight = false
    private var consecutiveRfcommOpenTimeouts = 0
    private var disconnectNotification: IOBluetoothUserNotification?
    private var disconnectDeviceName: String?
    private var connectNotification: IOBluetoothUserNotification?
    private var lastReportedDisconnect: String?
    private var pendingConnectCheck: DispatchWorkItem?
    private var reconnectingDevice: IOBluetoothDevice?
    private var reconnectRetryPending = false

    /// Wait for HFP/A2DP/SDP negotiation and initial battery reporting to
    /// settle after ACL connect; opening RFCOMM immediately can wedge
    /// bluetoothd's RFCOMM channel for the rest of the connection.
    private static let connectSettleDelay: TimeInterval = 2.5
    private static let maxRfcommOpenTimeoutsPerConnection = 2

    static let batteryServiceUUID = CBUUID(string: "180F")
    static let batteryLevelUUID = CBUUID(string: "2A19")

    override init() {
        super.init()
        manager = CBCentralManager(delegate: self, queue: .main)
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:)))
    }

    deinit {
        pendingConnectCheck?.cancel()
        disconnectNotification?.unregister()
        connectNotification?.unregister()
    }

    // MARK: commands

    var bluetoothStateDescription: String {
        stateDescription(manager.state)
    }

    func checkNow() {
        guard manager.state == .poweredOn else { return }
        refreshConnectedClassicNames()
        if !attempting, let name = selectedName, !name.isEmpty, !isSelectedDeviceConnected(name) {
            guard let device = connectedAudioDevice(), adopt(device, replacing: name) else {
                reportDisconnected(name: name)
                return
            }
        }
        let classic = ClassicBatteryReader.read(preferredName: selectedName)
        if let device = oppoDevice(preferredName: selectedName ?? classic?.name) {
            if consecutiveRfcommOpenTimeouts >= Self.maxRfcommOpenTimeoutsPerConnection {
                reportVendorFallback(device: device, classic: classic)
                return
            }
            readOppoBattery(device: device, classic: classic)
            return
        }
        if let device = xiaomiDevice(preferredName: selectedName ?? classic?.name) {
            if consecutiveRfcommOpenTimeouts >= Self.maxRfcommOpenTimeoutsPerConnection {
                reportVendorFallback(device: device, classic: classic)
                return
            }
            readXiaomiBattery(device: device, classic: classic)
            return
        }
        if let classic {
            reportReading(name: classic.name, values: classic.values, source: "classic")
            return
        }
        if let peripheral = savedPeripheral() ?? connectedMatch() ?? connectedAudioWithBattery() {
            beginAttempt()
            connect(peripheral)
        } else {
            startScan()
        }
    }

    /// Reports the classic single value, or clears a stale Off, when the
    /// vendor channel is not worth another attempt on this connection.
    private func reportVendorFallback(device: IOBluetoothDevice, classic: ClassicBatteryReading?) {
        let name = (device.name as String?) ?? classic?.name ?? "Earbuds"
        watchForDisconnect(device, name: name)
        if let classic {
            reportReading(name: classic.name, values: classic.values, source: "classic")
        } else {
            lastReportedDisconnect = nil
            onConnected?()
            startScan()
        }
    }

    /// OPPO family buds expose per bud and case battery over the Melody
    /// RFCOMM service, which rides the classic link and works while the buds
    /// stream audio. Falls back to the classic single value when the read
    /// fails.
    private func readOppoBattery(device: IOBluetoothDevice, classic: ClassicBatteryReading?) {
        guard !oppoReadInFlight else { return }
        oppoReadInFlight = true
        let name = (device.name as String?) ?? classic?.name ?? "Earbuds"
        watchForDisconnect(device, name: name)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.oppoReadInFlight = false }
            let outcome = await self.oppoClient.readBattery(device: device)
            switch outcome {
            case .reading(let reading):
                self.consecutiveRfcommOpenTimeouts = 0
                var values = Self.batteryValues(from: reading)
                if !values.isEmpty {
                    let latestClassic = ClassicBatteryReader.read(preferredName: self.selectedName ?? name) ?? classic
                    if values.count == 1,
                       !reading.isSingleLevel,
                       let systemLevel = BatteryMerge.pairLevel(
                           bud: values[0].percent,
                           system: latestClassic?.values.first?.percent) {
                        values.append(BatteryValue(label: "Battery", percent: systemLevel))
                    }
                    self.reportReading(name: name, values: values, source: "oppo")
                    return
                }
            case .rfcommOpenTimedOut:
                self.consecutiveRfcommOpenTimeouts += 1
                if self.consecutiveRfcommOpenTimeouts == Self.maxRfcommOpenTimeoutsPerConnection {
                    Log.event("oppo rfcomm open repeatedly timed out; using system battery until reconnect")
                }
            case .failed:
                break
            }
            let latestClassic = ClassicBatteryReader.read(preferredName: self.selectedName ?? name) ?? classic
            if let latestClassic {
                self.reportReading(name: latestClassic.name, values: latestClassic.values, source: "classic")
            } else {
                // The link is up but no level came back: clear a stale Off.
                self.lastReportedDisconnect = nil
                self.onConnected?()
                self.startScan()
            }
        }
    }

    /// Redmi, Xiaomi and POCO buds expose per bud and case battery over the
    /// RCSP service on the classic link. The Redmi Buds 3 Pro runs a SAFER+
    /// handshake first. Falls back to the classic single value when the read
    /// fails.
    private func readXiaomiBattery(device: IOBluetoothDevice, classic: ClassicBatteryReading?) {
        guard !xiaomiReadInFlight else { return }
        xiaomiReadInFlight = true
        let name = (device.name as String?) ?? classic?.name ?? "Earbuds"
        watchForDisconnect(device, name: name)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.xiaomiReadInFlight = false }
            let outcome = await self.xiaomiClient.readBattery(device: device, name: name)
            switch outcome {
            case .reading(let reading):
                self.consecutiveRfcommOpenTimeouts = 0
                var values = Self.batteryValues(from: reading)
                if !values.isEmpty {
                    let latestClassic = ClassicBatteryReader.read(preferredName: self.selectedName ?? name) ?? classic
                    if values.count == 1,
                       !reading.isSingleLevel,
                       let systemLevel = BatteryMerge.pairLevel(
                           bud: values[0].percent,
                           system: latestClassic?.values.first?.percent) {
                        values.append(BatteryValue(label: "Battery", percent: systemLevel))
                    }
                    self.reportReading(name: name, values: values, source: "xiaomi")
                    return
                }
            case .rfcommOpenTimedOut:
                self.consecutiveRfcommOpenTimeouts += 1
                if self.consecutiveRfcommOpenTimeouts == Self.maxRfcommOpenTimeoutsPerConnection {
                    Log.event("xiaomi rfcomm open repeatedly timed out; using system battery until reconnect")
                }
            case .failed:
                break
            }
            let latestClassic = ClassicBatteryReader.read(preferredName: self.selectedName ?? name) ?? classic
            if let latestClassic {
                self.reportReading(name: latestClassic.name, values: latestClassic.values, source: "classic")
            } else {
                // The link is up but no level came back: clear a stale Off.
                self.lastReportedDisconnect = nil
                self.onConnected?()
                self.startScan()
            }
        }
    }

    /// The menu values for a vendor reading, in the order the menu shows them.
    private static func batteryValues(from reading: BudBatteryReading) -> [BatteryValue] {
        if reading.isSingleLevel, let level = reading.left {
            return [BatteryValue(label: "Battery", percent: level.percent)]
        }
        var values: [BatteryValue] = []
        if let left = reading.left {
            values.append(BatteryValue(label: "Left", percent: left.percent))
        }
        if let right = reading.right {
            values.append(BatteryValue(label: "Right", percent: right.percent))
        }
        if let caseLevel = reading.caseLevel {
            values.append(BatteryValue(label: "Case", percent: caseLevel.percent))
        }
        return values
    }

    private func reportReading(name: String, values: [BatteryValue], source: String) {
        if selectedName != name {
            selectedName = name
            onDeviceChosen?("", name)
        }
        stopScan()
        lastReportedDisconnect = nil
        let summary = values.map { "\($0.label) \($0.percent)" }.joined(separator: ", ")
        Log.event("\(source) reading [\(summary)] for \(name)")
        if let device = connectedDevice(matching: name) {
            watchForDisconnect(device, name: name)
        }
        onReading?(name, values)
    }

    // MARK: connection state

    private func isSelectedDeviceConnected(_ name: String) -> Bool {
        if connectedDevice(matching: name) != nil { return true }
        if let peripheral = savedPeripheral(),
           peripheral.state == .connected || peripheral.state == .connecting {
            return true
        }
        return false
    }

    private func connectedDevice(matching name: String) -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        return devices.first { $0.isConnected() && nameMatches(bestName(for: $0), name) }
    }

    private func bestName(for device: IOBluetoothDevice) -> String {
        let name = (device.name as String?) ?? (device.nameOrAddress as String?)
        guard let name, !name.isEmpty else { return "Unnamed device" }
        return name
    }

    private func watchForDisconnect(_ device: IOBluetoothDevice, name: String) {
        if disconnectDeviceName == name, disconnectNotification != nil { return }
        disconnectNotification?.unregister()
        disconnectDeviceName = name
        disconnectNotification = device.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDisconnected(_:device:)))
        Log.event("watching for disconnect of \(name)")
    }

    @objc private func deviceDisconnected(
        _ notification: IOBluetoothUserNotification,
        device: IOBluetoothDevice
    ) {
        let name = (device.name as String?) ?? disconnectDeviceName ?? selectedName ?? "Earbuds"
        disconnectNotification = nil
        disconnectDeviceName = nil
        reportDisconnected(name: name)
    }

    @objc private func deviceConnected(
        _ notification: IOBluetoothUserNotification,
        device: IOBluetoothDevice
    ) {
        let name = bestName(for: device)
        Log.event("connected: \(name)")
        if let selectedName, !selectedName.isEmpty, !nameMatches(name, selectedName) {
            guard !isSelectedDeviceConnected(selectedName), adopt(device, replacing: selectedName) else {
                return
            }
        }
        consecutiveRfcommOpenTimeouts = 0
        guard manager.state == .poweredOn else { return }
        lastReportedDisconnect = nil
        onConnected?()
        pendingConnectCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingConnectCheck = nil
            self?.checkNow()
        }
        pendingConnectCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectSettleDelay, execute: work)
    }

    private func reportDisconnected(name: String) {
        pendingConnectCheck?.cancel()
        pendingConnectCheck = nil
        consecutiveRfcommOpenTimeouts = 0
        if lastReportedDisconnect == name { return }
        lastReportedDisconnect = name
        stopScan()
        Log.event("disconnected: \(name)")
        onDisconnected?(name)
    }

    /// The pinned pair is away but another audio device is connected, so the
    /// menu bar follows the buds actually in use instead of showing Off.
    /// Returns false when the connected device is the pinned one.
    @discardableResult
    private func adopt(_ device: IOBluetoothDevice, replacing pinnedName: String) -> Bool {
        let replacement = bestName(for: device)
        guard !nameMatches(replacement, pinnedName) else { return false }
        Log.event("pinned device \(pinnedName) is not connected; following \(replacement)")
        selectedUUIDString = nil
        selectedName = replacement
        onDeviceChosen?("", replacement)
        return true
    }

    private func oppoDevice(preferredName: String?) -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        let connected = devices.filter { $0.isConnected() }
        if let preferredName, !preferredName.isEmpty {
            let match = connected.first { device in
                let name = (device.name as String?) ?? (device.nameOrAddress as String?) ?? ""
                return Self.normalize(name) == Self.normalize(preferredName)
                    && OppoRFCOMMClient.isCandidate(name: name)
            }
            if let match { return match }
        }
        return connected.first { device in
            let name = (device.name as String?) ?? (device.nameOrAddress as String?) ?? ""
            return OppoRFCOMMClient.isCandidate(name: name)
        }
    }

    private func xiaomiDevice(preferredName: String?) -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        let connected = devices.filter { $0.isConnected() }
        if let preferredName, !preferredName.isEmpty {
            let match = connected.first { device in
                let name = (device.name as String?) ?? (device.nameOrAddress as String?) ?? ""
                return Self.normalize(name) == Self.normalize(preferredName)
                    && XiaomiRFCOMMClient.isCandidate(name: name)
            }
            if let match { return match }
        }
        return connected.first { device in
            let name = (device.name as String?) ?? (device.nameOrAddress as String?) ?? ""
            return XiaomiRFCOMMClient.isCandidate(name: name)
        }
    }

    func selectCandidate(_ uuidString: String) {
        guard let peripheral = candidates[uuidString] else { return }
        let name = bestName(for: peripheral)
        selectedUUIDString = uuidString
        selectedName = name
        onDeviceChosen?(uuidString, name)
        stopScan()
        beginAttempt()
        connect(peripheral)
    }

    func forgetDevice() {
        pendingConnectCheck?.cancel()
        pendingConnectCheck = nil
        clearCurrentAttempt()
        disconnectNotification?.unregister()
        disconnectNotification = nil
        disconnectDeviceName = nil
        lastReportedDisconnect = nil
        consecutiveRfcommOpenTimeouts = 0
        selectedUUIDString = nil
        selectedName = nil
        candidateInfos = []
        startScan()
    }

    func triggerScan() {
        guard manager.state == .poweredOn else { return }
        startScan()
    }

    /// Closes and reopens the classic link so the buds renegotiate A2DP
    /// after an app pulled them onto the call profile, or opens the link
    /// directly when the earbuds are currently disconnected.
    func reconnectBuds() {
        guard let device = oppoDevice(preferredName: selectedName)
            ?? connectedAudioDevice()
            ?? pairedDevice(preferredName: selectedName)
            ?? pairedAudioDevice()
        else {
            Log.event("reconnect skipped: no paired earbuds found")
            return
        }
        let name = bestName(for: device)
        consecutiveRfcommOpenTimeouts = 0
        if device.isConnected() {
            Log.event("reconnecting \(name) to restore the high quality profile")
            let closeStatus = device.closeConnection()
            Log.event("disconnect status: \(closeStatus)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.openConnectionAsync(device, allowRetry: true)
            }
        } else {
            Log.event("connecting \(name)")
            openConnectionAsync(device, allowRetry: true)
        }
    }

    private func openConnectionAsync(_ device: IOBluetoothDevice, allowRetry: Bool) {
        reconnectingDevice = device
        reconnectRetryPending = allowRetry
        let status = device.openConnection(self)
        if status != kIOReturnSuccess {
            Log.event("reconnect start failed: \(status)")
            reconnectingDevice = nil
            reconnectRetryPending = false
        }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard device === reconnectingDevice else { return }
        Log.event("reconnect status: \(status)")
        if status != kIOReturnSuccess, reconnectRetryPending {
            reconnectRetryPending = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, let target = self.reconnectingDevice else { return }
                let retryStart = target.openConnection(self)
                if retryStart != kIOReturnSuccess {
                    Log.event("reconnect retry failed to start: \(retryStart)")
                    self.reconnectingDevice = nil
                }
            }
            return
        }
        reconnectingDevice = nil
        reconnectRetryPending = false
        if status == kIOReturnSuccess {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectSettleDelay) { [weak self] in
                guard let self, self.pendingConnectCheck == nil else { return }
                self.checkNow()
            }
        }
    }

    private func connectedAudioDevice() -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        return devices.first { $0.isConnected() && $0.deviceClassMajor == Self.audioVideoMajorClass }
    }

    private func pairedDevice(preferredName: String?) -> IOBluetoothDevice? {
        guard let preferredName, !preferredName.isEmpty else { return nil }
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        return devices.first { nameMatches(bestName(for: $0), preferredName) }
    }

    private func pairedAudioDevice() -> IOBluetoothDevice? {
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        return devices.first { $0.deviceClassMajor == Self.audioVideoMajorClass }
    }

    // MARK: name and matching helpers

    private func bestName(for peripheral: CBPeripheral) -> String {
        if let name = peripheral.name, !name.isEmpty { return name }
        if let info = candidateData[peripheral.identifier.uuidString] { return info.name }
        return "Unnamed device"
    }

    private func savedPeripheral() -> CBPeripheral? {
        guard let uuidString = selectedUUIDString,
              let uuid = UUID(uuidString: uuidString) else { return nil }
        return manager.retrievePeripherals(withIdentifiers: [uuid]).first
    }

    private func connectedMatch() -> CBPeripheral? {
        let connected = manager.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID])
        return connected.first { matchesSaved($0) }
    }

    /// A system connected LE device exposing the Battery Service whose name
    /// matches a paired audio device, used when nothing is saved yet.
    private func connectedAudioWithBattery() -> CBPeripheral? {
        let connected = manager.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID])
        return connected.first {
            let name = bestName(for: $0)
            return audioPairedNames.contains(Self.normalize(name))
                || connectedClassicNames.contains(Self.normalize(name))
        }
    }

    private func matchesSaved(_ peripheral: CBPeripheral) -> Bool {
        if let uuidString = selectedUUIDString,
           peripheral.identifier.uuidString == uuidString {
            return true
        }
        guard let savedName = selectedName else { return false }
        return nameMatches(bestName(for: peripheral), savedName)
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Two names match when one contains the other after normalization, so
    /// "Enco Buds2 Pro" and "OPPO Enco Buds2 Pro" resolve to the same buds.
    private func nameMatches(_ lhs: String, _ rhs: String) -> Bool {
        let a = Self.normalize(lhs)
        let b = Self.normalize(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }

    private func refreshConnectedClassicNames() {
        if let refreshed = classicNamesRefreshed,
           Date().timeIntervalSince(refreshed) < 30 {
            return
        }
        classicNamesRefreshed = Date()
        var connected = Set<String>()
        var audioPaired = Set<String>()
        let paired = IOBluetoothDevice.pairedDevices() ?? []
        let devices = (paired as? [IOBluetoothDevice]) ?? paired.compactMap { $0 as? IOBluetoothDevice }
        for device in devices {
            let name = (device.name as String?) ?? (device.nameOrAddress as String?)
            guard let name, !name.isEmpty else { continue }
            if device.deviceClassMajor == Self.audioVideoMajorClass {
                audioPaired.insert(Self.normalize(name))
            }
            if device.isConnected() {
                connected.insert(Self.normalize(name))
            }
        }
        connectedClassicNames = connected
        audioPairedNames = audioPaired
        Log.event("paired audio devices: \(audioPairedNames.sorted().joined(separator: ", "))")
    }

    /// Audio video major device class, the group that holds headsets,
    /// headphones and speakers.
    private static let audioVideoMajorClass: BluetoothDeviceClassMajor = 0x04

    // MARK: scan

    private func startScan() {
        guard manager.state == .poweredOn, !scanning else { return }
        scanning = true
        refreshConnectedClassicNames()
        candidates.removeAll()
        candidateData.removeAll()
        for peripheral in manager.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID]) {
            Log.event("system connected device with battery service: \(bestName(for: peripheral))")
            registerCandidate(
                peripheral,
                name: bestName(for: peripheral),
                rssi: 0,
                isSystemConnected: true,
                advertisesBattery: true)
        }
        publishCandidates()
        Log.event("scanning for nearby Bluetooth devices")
        manager.scanForPeripherals(withServices: nil, options: nil)
        scanStopTimer?.invalidate()
        scanStopTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    private func stopScan() {
        scanStopTimer?.invalidate()
        scanStopTimer = nil
        guard scanning else { return }
        scanning = false
        manager.stopScan()
        Log.event("scan finished with \(candidateInfos.count) candidates")
        if selectedUUIDString == nil, selectedName == nil, !attempting {
            onAttemptFailed?("no battery device found; the earbuds may be off, closed in their case, or out of range")
        }
    }

    private func registerCandidate(
        _ peripheral: CBPeripheral,
        name: String,
        rssi: Int,
        isSystemConnected: Bool,
        advertisesBattery: Bool
    ) {
        let id = peripheral.identifier.uuidString
        candidates[id] = peripheral
        candidateData[id] = CandidateInfo(
            id: id,
            name: name,
            rssi: rssi,
            isSystemConnected: isSystemConnected,
            advertisesBatteryService: advertisesBattery)
    }

    private func publishCandidates() {
        candidateInfos = candidateData.values.sorted { lhs, rhs in
            if lhs.isSystemConnected != rhs.isSystemConnected { return lhs.isSystemConnected }
            return lhs.rssi > rhs.rssi
        }
        onCandidates?(candidateInfos)
    }

    /// When no device is chosen yet, a discovered peripheral whose name
    /// matches a device currently connected for audio is adopted, even if
    /// the advertisement omits the Battery Service UUID: the read attempt
    /// then shows whether the standard service is present.
    private func considerAdoption(_ peripheral: CBPeripheral, name: String, advertisesBattery: Bool) {
        if let savedUUID = selectedUUIDString {
            if peripheral.identifier.uuidString == savedUUID {
                adopt(peripheral)
            } else if let savedName = selectedName, nameMatches(name, savedName) {
                selectedUUIDString = peripheral.identifier.uuidString
                selectedName = name
                onDeviceChosen?(peripheral.identifier.uuidString, name)
                adopt(peripheral)
            }
            return
        }
        if let savedName = selectedName, nameMatches(name, savedName) {
            selectedUUIDString = peripheral.identifier.uuidString
            selectedName = name
            onDeviceChosen?(peripheral.identifier.uuidString, name)
            adopt(peripheral)
            return
        }
        if audioPairedNames.contains(Self.normalize(name))
            || connectedClassicNames.contains(Self.normalize(name)) {
            selectedUUIDString = peripheral.identifier.uuidString
            selectedName = name
            Log.event("auto selected \(name) because it matches a paired audio device, battery advertised: \(advertisesBattery)")
            onDeviceChosen?(peripheral.identifier.uuidString, name)
            adopt(peripheral)
        }
    }

    private func adopt(_ peripheral: CBPeripheral) {
        guard !attempting else { return }
        stopScan()
        beginAttempt()
        connect(peripheral)
    }

    // MARK: attempt lifecycle

    private func beginAttempt() {
        guard !attempting else { return }
        attempting = true
        batteryCharacteristics = []
        collectedValues = [:]
        unavailableIndexes = []
        processedServices = 0
        servicesToProcess = 0
        serviceCharacteristicLog = []
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            guard let self else { return }
            Log.event("battery read timed out")
            self.finishAttempt(failureReason: "timed out while reading the battery level")
        }
    }

    private func clearCurrentAttempt() {
        watchdog?.invalidate()
        watchdog = nil
        guard attempting else { return }
        attempting = false
        if let peripheral = target {
            manager.cancelPeripheralConnection(peripheral)
        }
        target = nil
    }

    private func connect(_ peripheral: CBPeripheral) {
        target = peripheral
        targetName = bestName(for: peripheral)
        if (selectedName ?? "").isEmpty {
            selectedName = targetName
        }
        peripheral.delegate = self
        Log.event("connecting to \(targetName)")
        manager.connect(peripheral, options: nil)
    }

    private func finishAttempt(failureReason: String? = nil) {
        guard attempting else { return }
        attempting = false
        watchdog?.invalidate()
        watchdog = nil
        let peripheral = target
        target = nil
        let name = targetName
        if let peripheral, peripheral.state != .disconnected {
            manager.cancelPeripheralConnection(peripheral)
        }
        let values = (0..<batteryCharacteristics.count).compactMap { index in
            collectedValues[index].map { BatteryValue(label: Self.bleLabel(index), percent: $0) }
        }
        if values.isEmpty {
            for line in serviceCharacteristicLog {
                Log.event("gatt: \(line)")
            }
            onAttemptFailed?(failureReason ?? "the device did not return a battery level")
        } else {
            onReading?(name, values)
        }
    }

    private func maybeComplete() {
        guard !batteryCharacteristics.isEmpty else { return }
        let allSettled = (0..<batteryCharacteristics.count).allSatisfy { index in
            collectedValues[index] != nil || unavailableIndexes.contains(index)
        }
        if allSettled {
            finishAttempt()
        }
    }

    private static func bleLabel(_ index: Int) -> String {
        switch index {
        case 0: return "Left"
        case 1: return "Right"
        case 2: return "Case"
        default: return "Battery \(index + 1)"
        }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let text = stateDescription(central.state)
        Log.event("bluetooth state: \(text)")
        if central.state != .poweredOn {
            pendingConnectCheck?.cancel()
            pendingConnectCheck = nil
            stopScan()
            clearCurrentAttempt()
            consecutiveRfcommOpenTimeouts = 0
            lastReportedDisconnect = nil
        }
        onBluetoothState?(text)
        if central.state == .poweredOn, selectedUUIDString == nil, selectedName == nil, !scanning {
            startScan()
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (peripheral.name ?? advertisedName) ?? "Unnamed device"
        let advertisedServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let advertisesBattery = advertisedServices.contains(Self.batteryServiceUUID)
        Log.event(
            "discovered \(name) rssi \(RSSI.intValue) services \(advertisedServices.map(\.uuidString).joined(separator: ","))")
        registerCandidate(
            peripheral,
            name: name,
            rssi: RSSI.intValue,
            isSystemConnected: false,
            advertisesBattery: advertisesBattery)
        publishCandidates()
        refreshConnectedClassicNames()
        considerAdoption(peripheral, name: name, advertisesBattery: advertisesBattery)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === target else { return }
        Log.event("connected to \(targetName), discovering services")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === target else { return }
        Log.event("connection failed: \(error?.localizedDescription ?? "unknown error")")
        finishAttempt(failureReason: "could not connect; the earbuds may be off or out of range")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === target else { return }
        if attempting {
            finishAttempt(failureReason: "the connection dropped before a battery level arrived")
        } else {
            let name = targetName.isEmpty ? (selectedName ?? "Earbuds") : targetName
            reportDisconnected(name: name)
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === target else { return }
        if let error {
            Log.event("service discovery failed: \(error.localizedDescription)")
            finishAttempt(failureReason: "could not read the device services")
            return
        }
        let services = peripheral.services ?? []
        guard !services.isEmpty else {
            finishAttempt(failureReason: "the device reported no services")
            return
        }
        servicesToProcess = services.count
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard peripheral === target else { return }
        let characteristicUUIDs = (service.characteristics ?? []).map { $0.uuid.uuidString }
        serviceCharacteristicLog.append(
            "service \(service.uuid.uuidString) chars \(characteristicUUIDs.joined(separator: ","))")
        if let characteristics = service.characteristics {
            for characteristic in characteristics
            where characteristic.uuid == Self.batteryLevelUUID {
                batteryCharacteristics.append(characteristic)
            }
        }
        processedServices += 1
        guard processedServices >= servicesToProcess else { return }
        guard !batteryCharacteristics.isEmpty else {
            Log.event("\(targetName) exposes no standard battery level characteristic")
            finishAttempt(
                failureReason: "the device exposes no standard battery level, so reading it needs vendor specific support")
            return
        }
        Log.event("reading \(batteryCharacteristics.count) battery level characteristics on \(targetName)")
        for characteristic in batteryCharacteristics {
            peripheral.readValue(for: characteristic)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === target,
              characteristic.uuid == Self.batteryLevelUUID,
              let index = batteryCharacteristics.firstIndex(where: { $0 === characteristic })
        else { return }
        if let error {
            Log.event("battery read failed on characteristic \(index), trying notifications: \(error.localizedDescription)")
            peripheral.setNotifyValue(true, for: characteristic)
            return
        }
        guard let data = characteristic.value, let first = data.first else {
            unavailableIndexes.insert(index)
            maybeComplete()
            return
        }
        collectedValues[index] = min(100, Int(first))
        maybeComplete()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === target,
              characteristic.uuid == Self.batteryLevelUUID,
              let index = batteryCharacteristics.firstIndex(where: { $0 === characteristic })
        else { return }
        if let error {
            Log.event("notifications also failed on characteristic \(index): \(error.localizedDescription)")
            unavailableIndexes.insert(index)
            maybeComplete()
        }
        // Otherwise a value update arrives via didUpdateValueFor.
    }

    // MARK: state text

    private func stateDescription(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "on"
        case .poweredOff: return "off"
        case .resetting: return "restarting"
        case .unauthorized: return "not authorized"
        case .unsupported: return "unsupported"
        case .unknown: return "starting"
        @unknown default: return "unknown"
        }
    }
}
