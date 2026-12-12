import AppKit
import CoreAudio
import TWSCore

@_silgen_name("IOBluetoothPreferenceSetControllerPowerState")
private func IOBluetoothPreferenceSetControllerPowerState(_ state: Int32)

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var monitor: BatteryMonitor!
    private var tracker = LowBatteryTracker(lowThreshold: 20, criticalThreshold: 10)
    private var pollTimer: Timer?
    private var readings: [BatteryValue] = []
    private var lastCheck: Date?
    private var lastError: String?
    private var disconnected = false
    private var bluetoothState = "starting"
    private var candidates: [CandidateInfo] = []
    private var didInitialCheck = false
    private var lastNonBudsInputID: AudioDeviceID?

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let low = "lowThresholdPercent"
        static let critical = "criticalThresholdPercent"
        static let interval = "pollIntervalMinutes"
        static let deviceUUID = "selectedDeviceUUID"
        static let deviceName = "selectedDeviceName"
        static let keepOutput = "keepEarbudsAsOutput"
        static let useBudsMic = "useEarbudsMicrophone"
    }

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        remakeTracker()
        buildStatusBarItem()
        setupMonitor()
        startPollTimer()
        Notifier.shared.setup()
        AudioRouteGuard.addDefaultInputListener { [weak self] in
            self?.enforceInputIfNeeded()
        }
        Log.event("TWS Battery Bar started, version \(Self.appVersion)")
    }

    private static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }

    // MARK: monitor wiring

    private func setupMonitor() {
        monitor = BatteryMonitor()
        monitor.selectedUUIDString = defaults.string(forKey: Keys.deviceUUID)
        monitor.selectedName = defaults.string(forKey: Keys.deviceName)
        monitor.onBluetoothState = { [weak self] state in
            guard let self else { return }
            let previous = self.bluetoothState
            self.bluetoothState = state
            if state == "off" {
                self.readings = []
                self.disconnected = true
                self.lastError = "Bluetooth is off"
                self.tracker.reset()
            } else if state == "on" {
                if !self.didInitialCheck {
                    self.didInitialCheck = true
                    self.runCheck()
                } else if previous != "on" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                        self?.runCheck()
                    }
                }
            }
            self.updateStatusItem()
        }
        monitor.onCandidates = { [weak self] list in
            self?.candidates = list
        }
        monitor.onReading = { [weak self] name, values in
            guard let self else { return }
            self.readings = values
            self.disconnected = false
            self.lastError = nil
            self.defaults.set(name, forKey: Keys.deviceName)
            let summary = values.map { "\($0.label) \($0.percent)" }.joined(separator: ", ")
            Log.event("battery values [\(summary)] for \(name)")
            self.warnIfNeeded(values)
            self.enforceOutputIfNeeded(deviceName: name)
            self.enforceInputIfNeeded()
            self.updateStatusItem()
        }
        monitor.onAttemptFailed = { [weak self] reason in
            guard let self else { return }
            self.lastError = reason
            Log.event("check failed: \(reason)")
            self.updateStatusItem()
        }
        monitor.onDeviceChosen = { [weak self] uuid, name in
            guard let self else { return }
            if uuid.isEmpty {
                self.defaults.removeObject(forKey: Keys.deviceUUID)
            } else {
                self.defaults.set(uuid, forKey: Keys.deviceUUID)
            }
            self.defaults.set(name, forKey: Keys.deviceName)
            self.tracker.reset()
            self.readings = []
            self.lastError = nil
            Log.event("device chosen: \(name)")
        }
        monitor.onConnected = { [weak self] in
            guard let self, self.disconnected else { return }
            self.disconnected = false
            self.lastError = nil
            self.updateStatusItem()
        }
        monitor.onDisconnected = { [weak self] name in
            guard let self else { return }
            self.readings = []
            self.disconnected = true
            self.lastError = "Disconnected"
            self.tracker.reset()
            Log.event("device disconnected: \(name)")
            self.updateStatusItem()
        }
    }

    private func runCheck() {
        lastCheck = Date()
        monitor.checkNow()
    }

    private func startPollTimer() {
        pollTimer?.invalidate()
        let minutes = storedInt(Keys.interval, defaultValue: 5)
        pollTimer = Timer.scheduledTimer(
            withTimeInterval: TimeInterval(minutes * 60),
            repeats: true
        ) { [weak self] _ in
            self?.runCheck()
        }
    }

    // MARK: warnings

    private func warnIfNeeded(_ values: [BatteryValue]) {
        guard let level = headlineBattery(values) else { return }
        let name = monitor.selectedName ?? "Earbuds"
        if let event = tracker.evaluate(level) {
            switch event {
            case .low:
                Notifier.shared.notify(
                    title: "\(name) battery low",
                    body: "Earbud battery at \(level)%. Time to charge.")
            case .critical:
                Notifier.shared.notify(
                    title: "\(name) battery critical",
                    body: "Earbud battery at \(level)%. Charge now.")
            }
        }
    }

    /// The lowest earbud value, so a single connected bud still drives the
    /// warning. Falls back to the case when no bud value is reported.
    private func headlineBattery(_ values: [BatteryValue]) -> Int? {
        let buds = values
            .filter { $0.label != "Case" }
            .map(\.percent)
        if let lowest = buds.min() { return lowest }
        return values.first?.percent
    }

    // MARK: audio output

    private func enforceOutputIfNeeded(deviceName: String) {
        guard storedBool(Keys.keepOutput, defaultValue: true) else { return }
        if let switched = AudioRouteGuard.restoreOutput(matching: deviceName) {
            Log.event("default output switched to \(switched)")
        }
    }

    /// Keeps the default input off the buds unless the user asked for their
    /// mic, so the buds stay on the high quality audio profile.
    private func enforceInputIfNeeded() {
        guard let name = monitor.selectedName, !name.isEmpty else { return }
        let preferBuds = storedBool(Keys.useBudsMic, defaultValue: false)
        if let current = AudioRouteGuard.defaultInputDeviceID(),
           current != AudioRouteGuard.inputDeviceID(matching: name) {
            lastNonBudsInputID = current
        }
        if let switched = AudioRouteGuard.enforceInput(
            preferBuds: preferBuds,
            deviceName: name,
            fallbackID: lastNonBudsInputID) {
            Log.event("default input switched to \(switched)")
        }
    }

    // MARK: status bar

    private func buildStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let image = NSImage(
                systemSymbolName: "headphones",
                accessibilityDescription: "earbuds") {
                button.image = image
            }
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let isOff = disconnected || bluetoothState == "off"
        let level = isOff ? nil : headlineBattery(readings)
        let title = isOff ? "Off" : (level.map { "\($0)%" } ?? "")
        if button.title != title {
            Log.event("status title: \(title.isEmpty ? "(empty)" : title)")
        }
        button.title = title
        if let level {
            button.contentTintColor = level <= tracker.criticalThreshold ? NSColor.systemRed : nil
        } else {
            button.contentTintColor = nil
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        Notifier.shared.refreshStatus()
        rebuildMenu()
        if let lastCheck, Date().timeIntervalSince(lastCheck) > 60 {
            runCheck()
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        addInfo("TWS Battery Bar")
        if let name = monitor.selectedName, !name.isEmpty {
            addInfo("Device: \(name)")
        } else {
            addInfo("No device chosen yet")
        }
        if bluetoothState != "on" {
            addInfo("Bluetooth is \(bluetoothState)")
        }
        menu.addItem(.separator())

        if readings.isEmpty {
            addInfo(lastError ?? waitingLine())
        } else {
            for value in readings {
                addInfo("\(value.label): \(value.percent)%")
            }
            let labels = Set(readings.map(\.label))
            if labels.contains("Right"), !labels.contains("Left") {
                addInfo("Left: not connected")
            } else if labels.contains("Left"), !labels.contains("Right") {
                addInfo("Right: not connected")
            }
        }
        if let lastCheck {
            addInfo("Checked at \(Self.clockFormatter.string(from: lastCheck))")
        }
        let checkItem = addItem("Check Now", action: #selector(checkNowClicked))
        checkItem.keyEquivalent = "c"
        menu.addItem(.separator())

        addDeviceSection()
        addThresholdSection()
        addIntervalSection()
        menu.addItem(.separator())

        if !Notifier.shared.isSupported {
            addInfo("Run the app bundle to enable notifications")
        } else if Notifier.shared.isDenied {
            addInfo("Notifications are off in System Settings")
        }
        if LoginItem.isSupported {
            let loginRow = NSMenuItem(
                title: "Launch at login",
                action: #selector(loginClicked(_:)),
                keyEquivalent: "")
            loginRow.target = self
            loginRow.state = LoginItem.isEnabled ? .on : .off
            menu.addItem(loginRow)
        }
        let outputRow = NSMenuItem(
            title: "Keep earbuds as output",
            action: #selector(keepOutputClicked(_:)),
            keyEquivalent: "")
        outputRow.target = self
        outputRow.state = storedBool(Keys.keepOutput, defaultValue: true) ? .on : .off
        menu.addItem(outputRow)
        let micRow = NSMenuItem(
            title: "Use earbuds microphone",
            action: #selector(useBudsMicClicked(_:)),
            keyEquivalent: "")
        micRow.target = self
        micRow.state = storedBool(Keys.useBudsMic, defaultValue: false) ? .on : .off
        menu.addItem(micRow)
        let reconnectRow = NSMenuItem(
            title: "Reconnect earbuds",
            action: #selector(reconnectClicked),
            keyEquivalent: "")
        reconnectRow.target = self
        menu.addItem(reconnectRow)
        let powerRow = NSMenuItem(
            title: bluetoothState == "on" ? "Turn Bluetooth off" : "Turn Bluetooth on",
            action: #selector(bluetoothPowerClicked),
            keyEquivalent: "")
        powerRow.target = self
        menu.addItem(powerRow)
        addItem("About", action: #selector(aboutClicked))
        addItem("Quit", action: #selector(quitClicked))
    }

    private func waitingLine() -> String {
        if bluetoothState != "on" {
            return "Waiting for Bluetooth"
        }
        return monitor.candidateInfos.isEmpty
            ? "Searching for the earbuds"
            : "No battery data yet"
    }

    private func addDeviceSection() {
        let deviceItem = NSMenuItem(title: "Device", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if monitor.selectedName != nil {
            let forget = NSMenuItem(
                title: "Forget current device",
                action: #selector(forgetClicked),
                keyEquivalent: "")
            forget.target = self
            submenu.addItem(forget)
            submenu.addItem(.separator())
        }
        let rescan = NSMenuItem(
            title: "Scan again",
            action: #selector(rescanClicked),
            keyEquivalent: "")
        rescan.target = self
        submenu.addItem(rescan)
        if candidates.isEmpty {
            let hint = NSMenuItem(
                title: "No devices found. Wear the earbuds or open their case, then scan again.",
                action: nil,
                keyEquivalent: "")
            hint.isEnabled = false
            submenu.addItem(hint)
        } else {
            submenu.addItem(.separator())
            for info in candidates.prefix(20) {
                let suffix = info.isSystemConnected ? " (connected)" : " \(info.rssi) dBm"
                let row = NSMenuItem(
                    title: "\(info.name)\(suffix)",
                    action: #selector(candidateClicked(_:)),
                    keyEquivalent: "")
                row.target = self
                row.representedObject = info.id
                if info.id == monitor.selectedUUIDString {
                    row.state = .on
                }
                submenu.addItem(row)
            }
        }
        deviceItem.submenu = submenu
        menu.addItem(deviceItem)
    }

    private func addThresholdSection() {
        let section = NSMenuItem(title: "Warn below", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let low = storedInt(Keys.low, defaultValue: 20)
        for value in [30, 20, 15, 10] {
            let row = NSMenuItem(
                title: "Low warning at \(value)%",
                action: #selector(thresholdClicked(_:)),
                keyEquivalent: "")
            row.target = self
            row.representedObject = value
            row.tag = 1
            if value == low {
                row.state = .on
            }
            submenu.addItem(row)
        }
        submenu.addItem(.separator())
        let critical = storedInt(Keys.critical, defaultValue: 10)
        for value in [15, 10, 5] {
            let row = NSMenuItem(
                title: "Critical warning at \(value)%",
                action: #selector(thresholdClicked(_:)),
                keyEquivalent: "")
            row.target = self
            row.representedObject = value
            row.tag = 2
            if value == critical {
                row.state = .on
            }
            submenu.addItem(row)
        }
        section.submenu = submenu
        menu.addItem(section)
    }

    private func addIntervalSection() {
        let section = NSMenuItem(title: "Check every", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let current = storedInt(Keys.interval, defaultValue: 5)
        for minutes in [2, 5, 10, 30, 60] {
            let row = NSMenuItem(
                title: minutes == 60 ? "1 hour" : "\(minutes) min",
                action: #selector(intervalClicked(_:)),
                keyEquivalent: "")
            row.target = self
            row.representedObject = minutes
            if minutes == current {
                row.state = .on
            }
            submenu.addItem(row)
        }
        section.submenu = submenu
        menu.addItem(section)
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.isEnabled = action != nil
        if action != nil {
            item.target = self
        }
        menu.addItem(item)
        return item
    }

    private func addInfo(_ title: String) {
        _ = addItem(title, action: nil)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func storedInt(_ key: String, defaultValue: Int) -> Int {
        let stored = defaults.integer(forKey: key)
        return stored > 0 ? stored : defaultValue
    }

    private func storedBool(_ key: String, defaultValue: Bool) -> Bool {
        guard let value = defaults.object(forKey: key) as? Bool else { return defaultValue }
        return value
    }

    private func remakeTracker() {
        tracker = LowBatteryTracker(
            lowThreshold: storedInt(Keys.low, defaultValue: 20),
            criticalThreshold: storedInt(Keys.critical, defaultValue: 10))
    }

    // MARK: actions

    @objc private func checkNowClicked() {
        runCheck()
    }

    @objc private func rescanClicked() {
        monitor.triggerScan()
    }

    @objc private func forgetClicked() {
        defaults.removeObject(forKey: Keys.deviceUUID)
        defaults.removeObject(forKey: Keys.deviceName)
        readings = []
        disconnected = false
        lastError = nil
        tracker.reset()
        monitor.forgetDevice()
        updateStatusItem()
    }

    @objc private func candidateClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        readings = []
        disconnected = false
        lastError = nil
        monitor.selectCandidate(id)
        updateStatusItem()
    }

    @objc private func thresholdClicked(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Int else { return }
        if sender.tag == 1 {
            defaults.set(value, forKey: Keys.low)
        } else if sender.tag == 2 {
            defaults.set(value, forKey: Keys.critical)
        }
        remakeTracker()
        updateStatusItem()
    }

    @objc private func intervalClicked(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        defaults.set(minutes, forKey: Keys.interval)
        startPollTimer()
    }

    @objc private func loginClicked(_ sender: NSMenuItem) {
        let next = !LoginItem.isEnabled
        if LoginItem.setEnabled(next) {
            sender.state = next ? .on : .off
        }
    }

    @objc private func keepOutputClicked(_ sender: NSMenuItem) {
        let next = !storedBool(Keys.keepOutput, defaultValue: true)
        defaults.set(next, forKey: Keys.keepOutput)
        sender.state = next ? .on : .off
        if next, !disconnected, let name = monitor.selectedName, !name.isEmpty {
            enforceOutputIfNeeded(deviceName: name)
        }
    }

    @objc private func useBudsMicClicked(_ sender: NSMenuItem) {
        let next = !storedBool(Keys.useBudsMic, defaultValue: false)
        defaults.set(next, forKey: Keys.useBudsMic)
        sender.state = next ? .on : .off
        enforceInputIfNeeded()
        if !next {
            monitor.reconnectBuds()
        }
    }

    @objc private func reconnectClicked() {
        monitor.reconnectBuds()
    }

    @objc private func bluetoothPowerClicked() {
        let turnOff = bluetoothState == "on"
        Log.event("bluetooth power \(turnOff ? "off" : "on") requested")
        IOBluetoothPreferenceSetControllerPowerState(turnOff ? 0 : 1)
    }

    @objc private func aboutClicked() {
        let alert = NSAlert()
        alert.messageText = "TWS Battery Bar \(Self.appVersion)"
        alert.informativeText = "Shows wireless earbud battery in the menu bar and warns before it runs out. Reads battery via OPPO RFCOMM, Xiaomi RCSP, macOS Bluetooth accessory power sources, and Bluetooth LE Battery Service. Logs at ~/Library/Logs/TWSBatteryBar.log"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quitClicked() {
        NSApp.terminate(nil)
    }
}
