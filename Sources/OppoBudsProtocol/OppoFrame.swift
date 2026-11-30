// Ported from OppoPodsManager (https://github.com/Zhaoyi-ya/OppoPodsManager),
// Copyright (C) 2026 Zhaoyi-ya, GPL-3.0-or-later.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

/// One OPPO Melody protocol frame: a command word and its payload.
public struct OppoFrame: Equatable {
    public static let header: UInt8 = 0xAA
    public static let headerLength = 9

    public let command: UInt16
    public let payload: [UInt8]

    public init(command: UInt16, payload: [UInt8] = []) {
        self.command = command
        self.payload = payload
    }

    /// Encodes the frame: header, body length, two zero bytes, command,
    /// 0xF0, payload length, payload.
    public func encoded() -> [UInt8] {
        let bodyLength = 7 + payload.count
        var frame = [UInt8](repeating: 0, count: bodyLength + 2)
        frame[0] = Self.header
        frame[1] = UInt8(bodyLength & 0xFF)
        frame[2] = 0
        frame[3] = 0
        frame[4] = UInt8(command & 0xFF)
        frame[5] = UInt8((command >> 8) & 0xFF)
        frame[6] = 0xF0
        frame[7] = UInt8(payload.count & 0xFF)
        frame[8] = UInt8((payload.count >> 8) & 0xFF)
        frame.replaceSubrange(Self.headerLength..., with: payload)
        return frame
    }
}

/// Incremental decoder that keeps partial data across reads.
public struct OppoFrameDecoder {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: [UInt8]) -> [OppoFrame] {
        buffer.append(contentsOf: bytes)
        var frames: [OppoFrame] = []
        while true {
            guard let headerIndex = buffer.firstIndex(of: OppoFrame.header) else {
                buffer.removeAll()
                break
            }
            if headerIndex > 0 {
                buffer.removeFirst(headerIndex)
            }
            guard buffer.count >= 2 else { break }
            let frameLength = Int(buffer[1]) + 2
            if frameLength < OppoFrame.headerLength {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= frameLength else { break }
            let frame = Array(buffer[0..<frameLength])
            let command = UInt16(frame[4]) | (UInt16(frame[5]) << 8)
            var payloadLength = Int(UInt16(frame[7]) | (UInt16(frame[8]) << 8))
            payloadLength = min(payloadLength, frame.count - OppoFrame.headerLength)
            let payload = Array(frame[OppoFrame.headerLength..<(OppoFrame.headerLength + payloadLength)])
            frames.append(OppoFrame(command: command, payload: payload))
            buffer.removeFirst(frameLength)
        }
        return frames
    }
}
