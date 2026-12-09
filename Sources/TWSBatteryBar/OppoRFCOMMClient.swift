// Ported from OppoPodsManager (https://github.com/Zhaoyi-ya/OppoPodsManager),
// Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation
import IOBluetooth
import OppoBudsProtocol

enum OppoReadOutcome {
    case reading(OppoBatteryReading)
    case rfcommOpenTimedOut
    case failed
}

/// Reads per bud and case battery from OPPO, OnePlus and realme earbuds over
/// the Melody RFCOMM service on the classic link, so it works while the buds
/// stream audio.
final class OppoRFCOMMClient: NSObject, IOBluetoothRFCOMMChannelDelegate {
    static let melodyServiceUUID: IOBluetoothSDPUUID = {
        let bytes: [UInt8] = [
            0x00, 0x00, 0x07, 0x9A, 0xD1, 0x02, 0x11, 0xE1,
            0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5,
        ]
        return IOBluetoothSDPUUID(data: Data(bytes))
    }()

    private var channel: IOBluetoothRFCOMMChannel?
    private var decoder = OppoFrameDecoder()
    private var continuation: CheckedContinuation<OppoReadOutcome, Never>?
    private var timeoutWork: DispatchWorkItem?
    private var stage = "idle"

    /// True when the name looks like an OPPO family earbud.
    static func isCandidate(name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("oppo") || lower.contains("oneplus") || lower.contains("enco")
    }

    func readBattery(device: IOBluetoothDevice, timeout: TimeInterval = 8) async -> OppoReadOutcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            decoder = OppoFrameDecoder()
            stage = "sdp"
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let timedOutStage = self.stage
                Log.event("oppo read timed out (stage=\(timedOutStage))")
                let outcome: OppoReadOutcome = timedOutStage.hasPrefix("rfcomm_open")
                    ? .rfcommOpenTimedOut
                    : .failed
                self.finish(outcome)
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
            let status = device.performSDPQuery(self)
            if status != kIOReturnSuccess {
                Log.event("oppo sdp query failed to start: \(status)")
                finish(.failed)
            }
        }
    }

    private func finish(_ outcome: OppoReadOutcome) {
        timeoutWork?.cancel()
        timeoutWork = nil
        if let channel {
            channel.setDelegate(nil)
            channel.close()
        }
        channel = nil
        stage = "idle"
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: outcome)
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard continuation != nil else { return }
        guard status == kIOReturnSuccess else {
            Log.event("oppo sdp query failed: \(status)")
            finish(.failed)
            return
        }
        guard let channelID = Self.controlChannelID(for: device) else {
            Log.event("oppo control service not found on \(device.name ?? "device")")
            finish(.failed)
            return
        }
        stage = "rfcomm_open(ch=\(channelID))"
        var newChannel: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelAsync(&newChannel, withChannelID: channelID, delegate: self)
        guard result == kIOReturnSuccess, let newChannel else {
            Log.event("oppo rfcomm open failed: \(result)")
            finish(.failed)
            return
        }
        channel = newChannel
    }

    /// Newer models expose the Melody service UUID, older ones expose the
    /// control channel as a service named oppointeraction.
    private static func controlChannelID(for device: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        if let record = device.getServiceRecord(for: melodyServiceUUID) {
            var channelID: BluetoothRFCOMMChannelID = 0
            if record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess {
                return channelID
            }
        }
        let services = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        for service in services {
            let name = (service.getServiceName() ?? "").lowercased()
            guard name.contains("oppo") else { continue }
            var channelID: BluetoothRFCOMMChannelID = 0
            if service.getRFCOMMChannelID(&channelID) == kIOReturnSuccess {
                return channelID
            }
        }
        return nil
    }

    @objc func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        guard continuation != nil else { return }
        guard status == kIOReturnSuccess else {
            Log.event("oppo rfcomm channel open error: \(status)")
            finish(.failed)
            return
        }
        stage = "waiting_data"
        var frame = OppoFrame(command: OppoCommand.battery).encoded()
        let result = frame.withUnsafeMutableBytes { buffer in
            rfcommChannel.writeSync(buffer.baseAddress, length: UInt16(buffer.count))
        }
        if result != kIOReturnSuccess {
            Log.event("oppo battery query write failed: \(result)")
            finish(.failed)
        }
    }

    @objc func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard continuation != nil else { return }
        let bytes = [UInt8](UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        for frame in decoder.append(bytes) where frame.command == OppoCommand.batteryResponse {
            if let reading = OppoBatteryParser.parse(frame.payload) {
                finish(.reading(reading))
                return
            }
        }
    }

    @objc func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        finish(.failed)
    }
}
