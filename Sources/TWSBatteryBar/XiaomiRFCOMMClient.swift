// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation
import IOBluetooth
import TWSCore
import XiaomiBudsProtocol

/// Reads per bud and case battery from Redmi, Xiaomi and POCO earbuds over the
/// Xiaomi RCSP service on the classic link, so it works while the buds stream
/// audio. The Redmi Buds 3 Pro answers nothing until the SAFER+ handshake is
/// done, so that model runs the handshake first.
final class XiaomiRFCOMMClient: NSObject, IOBluetoothRFCOMMChannelDelegate {
    static let serviceUUID: IOBluetoothSDPUUID = {
        let bytes: [UInt8] = [
            0x00, 0x00, 0xFD, 0x2D, 0x00, 0x00, 0x10, 0x00,
            0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB,
        ]
        return IOBluetoothSDPUUID(data: Data(bytes))
    }()

    /// Where the read is, so a timeout can tell an opening channel from a
    /// silent one.
    private enum Stage {
        case idle
        case sdp
        case rfcommOpen(channelID: BluetoothRFCOMMChannelID)
        case authChallengeSent
        case authConfirmSent
        case peerChallengeExpected
        case peerConfirmExpected
        case batteryQuerySent

        var description: String {
            switch self {
            case .idle: return "idle"
            case .sdp: return "sdp"
            case .rfcommOpen(let channelID): return "rfcomm_open(ch=\(channelID))"
            case .authChallengeSent: return "auth_challenge_sent"
            case .authConfirmSent: return "auth_confirm_sent"
            case .peerChallengeExpected: return "peer_challenge_expected"
            case .peerConfirmExpected: return "peer_confirm_expected"
            case .batteryQuerySent: return "waiting_data"
            }
        }

        var isOpeningChannel: Bool {
            if case .rfcommOpen = self { return true }
            return false
        }
    }

    /// A command that wants an answer: the flag pair every query carries.
    private static let queryFlags = RCSPFlag.command | RCSPFlag.wantsResponse

    private var channel: IOBluetoothRFCOMMChannel?
    private var decoder = RCSPFrameDecoder()
    private var continuation: CheckedContinuation<VendorReadOutcome, Never>?
    private var timeoutWork: DispatchWorkItem?
    private var stage = Stage.idle
    private var deviceName = ""
    private var sequence: UInt8 = 0
    private var expectedAnswer: [UInt8] = []

    /// True when the name looks like a Redmi, Xiaomi or POCO earbud.
    static func isCandidate(name: String) -> Bool {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return normalized.contains("redmi")
            || normalized.contains("xiaomi")
            || normalized.contains("poco")
    }

    func readBattery(
        device: IOBluetoothDevice,
        name: String,
        timeout: TimeInterval = 10
    ) async -> VendorReadOutcome {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            decoder = RCSPFrameDecoder()
            stage = .sdp
            deviceName = name
            sequence = 0
            expectedAnswer = []
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let timedOutStage = self.stage
                Log.event("xiaomi read timed out (stage=\(timedOutStage.description))")
                self.finish(timedOutStage.isOpeningChannel ? .rfcommOpenTimedOut : .failed)
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
            let status = device.performSDPQuery(self)
            if status != kIOReturnSuccess {
                Log.event("xiaomi sdp query failed to start: \(status)")
                finish(.failed)
            }
        }
    }

    private func finish(_ outcome: VendorReadOutcome) {
        timeoutWork?.cancel()
        timeoutWork = nil
        if let channel {
            channel.setDelegate(nil)
            channel.close()
        }
        channel = nil
        stage = .idle
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: outcome)
    }

    // MARK: channel lifecycle

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard continuation != nil else { return }
        guard status == kIOReturnSuccess else {
            Log.event("xiaomi sdp query failed: \(status)")
            finish(.failed)
            return
        }
        guard let channelID = Self.controlChannelID(for: device) else {
            Log.event("xiaomi rcsp service not found on \(device.name ?? "device")")
            finish(.failed)
            return
        }
        stage = .rfcommOpen(channelID: channelID)
        var newChannel: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelAsync(&newChannel, withChannelID: channelID, delegate: self)
        guard result == kIOReturnSuccess, let newChannel else {
            Log.event("xiaomi rfcomm open failed: \(result)")
            finish(.failed)
            return
        }
        channel = newChannel
    }

    private static func controlChannelID(for device: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        guard let record = device.getServiceRecord(for: serviceUUID) else { return nil }
        var channelID: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess else { return nil }
        return channelID
    }

    @objc func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        guard continuation != nil else { return }
        guard status == kIOReturnSuccess else {
            Log.event("xiaomi rfcomm channel open error: \(status)")
            finish(.failed)
            return
        }
        Log.event("xiaomi rfcomm open")
        if XiaomiModel.requiresAuthentication(name: deviceName) {
            sendAuthChallenge()
        } else {
            sendBatteryQuery()
        }
    }

    @objc func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        finish(.failed)
    }

    // MARK: handshake

    private func sendAuthChallenge() {
        let challenge = (0..<16).map { _ in UInt8.random(in: 0...255) }
        guard let answer = SaferPlus.response(challenge: challenge) else {
            finish(.failed)
            return
        }
        expectedAnswer = answer
        let sn = nextSequence()
        stage = .authChallengeSent
        Log.event("xiaomi auth challenge sent (sn=\(sn))")
        write(
            RCSPFrame(
                flags: Self.queryFlags,
                opcode: RCSPCommand.authChallenge,
                body: [sn, 0x01] + challenge))
    }

    private func handleAuthChallengeResponse(_ frame: RCSPFrame) {
        guard !frame.isCommand, frame.opcode == RCSPCommand.authChallenge else { return }
        guard frame.status == 0 else {
            Log.event("xiaomi auth challenge refused (status=\(frame.status ?? 0xFF))")
            finish(.failed)
            return
        }
        guard let answer = Self.saferAnswer(in: frame.payload), answer == expectedAnswer else {
            Log.event("xiaomi auth challenge answer did not match the expected SAFER+ response")
            finish(.failed)
            return
        }
        Log.event("xiaomi auth challenge accepted")
        let sn = nextSequence()
        stage = .authConfirmSent
        Log.event("xiaomi auth confirm sent (sn=\(sn))")
        write(
            RCSPFrame(
                flags: Self.queryFlags,
                opcode: RCSPCommand.authConfirm,
                body: [sn, 0x01, 0x00]))
    }

    private func handleAuthConfirmResponse(_ frame: RCSPFrame) {
        guard !frame.isCommand, frame.opcode == RCSPCommand.authConfirm else { return }
        guard frame.status == 0 else {
            Log.event("xiaomi auth confirm refused (status=\(frame.status ?? 0xFF))")
            finish(.failed)
            return
        }
        Log.event("xiaomi auth confirm accepted, waiting for the peer challenge")
        stage = .peerChallengeExpected
    }

    private func handlePeerChallenge(_ frame: RCSPFrame) {
        guard frame.isCommand, frame.opcode == RCSPCommand.authChallenge else { return }
        guard let challenge = Self.saferAnswer(in: frame.payload) else {
            Log.event("xiaomi peer challenge was malformed")
            finish(.failed)
            return
        }
        guard let answer = SaferPlus.response(challenge: challenge) else {
            Log.event("xiaomi peer challenge was not 16 bytes")
            finish(.failed)
            return
        }
        // A response echoes the sequence number of the command it answers.
        let sn = frame.sequence ?? 0
        stage = .peerConfirmExpected
        Log.event("xiaomi peer challenge answered (sn=\(sn))")
        write(
            RCSPFrame(
                flags: RCSPFlag.app,
                opcode: RCSPCommand.authChallenge,
                body: [0x00, sn, 0x01] + answer))
    }

    private func handlePeerConfirm(_ frame: RCSPFrame) {
        guard frame.isCommand, frame.opcode == RCSPCommand.authConfirm else { return }
        let sn = frame.sequence ?? 0
        Log.event("xiaomi peer confirm answered (sn=\(sn))")
        write(
            RCSPFrame(
                flags: RCSPFlag.app,
                opcode: RCSPCommand.authConfirm,
                body: [0x00, sn, 0x01]))
        sendBatteryQuery()
    }

    /// The 16 byte SAFER+ answer a handshake frame carries after its status,
    /// sequence and parameter bytes.
    private static func saferAnswer(in payload: [UInt8]) -> [UInt8]? {
        guard payload.count == 17, payload[0] == 0x01 else { return nil }
        return Array(payload.dropFirst())
    }

    // MARK: battery

    private func sendBatteryQuery() {
        let sn = nextSequence()
        stage = .batteryQuerySent
        Log.event("xiaomi battery query sent (sn=\(sn))")
        write(
            RCSPFrame(
                flags: Self.queryFlags,
                opcode: RCSPCommand.getTargetInfo,
                body: [sn, 0xFF, 0xFF, 0xFF, 0xFF]))
    }

    private func handleBatteryResponse(_ frame: RCSPFrame) {
        guard !frame.isCommand, frame.opcode == RCSPCommand.getTargetInfo else { return }
        guard frame.status == 0 else {
            Log.event("xiaomi battery query refused (status=\(frame.status ?? 0xFF))")
            finish(.failed)
            return
        }
        guard let reading = XiaomiBatteryParser.parseTargetInfo(frame.payload) else {
            Log.event("xiaomi battery answer carried no attribute 7")
            finish(.failed)
            return
        }
        let attributes = frame.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
        Log.event("xiaomi battery answer attributes \(attributes)")
        finish(.reading(reading))
    }

    // MARK: frames

    @objc func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard continuation != nil else { return }
        let bytes = [UInt8](UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        for frame in decoder.append(bytes) {
            handle(frame)
        }
    }

    private func handle(_ frame: RCSPFrame) {
        // The buds repeat their own announcements until they are answered, so
        // this runs in every stage, the handshake included.
        if frame.isCommand,
           frame.opcode == RCSPCommand.reportStatus || frame.opcode == RCSPCommand.notifyConfig {
            acknowledge(frame)
            return
        }
        switch stage {
        case .authChallengeSent:
            handleAuthChallengeResponse(frame)
        case .authConfirmSent:
            handleAuthConfirmResponse(frame)
        case .peerChallengeExpected:
            handlePeerChallenge(frame)
        case .peerConfirmExpected:
            handlePeerConfirm(frame)
        case .batteryQuerySent:
            handleBatteryResponse(frame)
        case .idle, .sdp, .rfcommOpen:
            break
        }
    }

    private func acknowledge(_ frame: RCSPFrame) {
        guard let sn = frame.sequence else { return }
        Log.event("xiaomi answering announcement opcode 0x\(Self.hex(frame.opcode)) (sn=\(sn))")
        write(RCSPFrame(flags: RCSPFlag.app, opcode: frame.opcode, body: [0x00, sn]))
    }

    private func write(_ frame: RCSPFrame) {
        guard let channel else {
            finish(.failed)
            return
        }
        var bytes = frame.encoded()
        let result = bytes.withUnsafeMutableBytes { buffer in
            channel.writeSync(buffer.baseAddress, length: UInt16(buffer.count))
        }
        if result != kIOReturnSuccess {
            Log.event("xiaomi write failed: \(result)")
            finish(.failed)
        }
    }

    private func nextSequence() -> UInt8 {
        let sn = sequence
        sequence = sequence &+ 1
        return sn
    }

    private static func hex(_ byte: UInt8) -> String {
        String(format: "%02X", byte)
    }
}
