// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

/// One Xiaomi RCSP frame: a flags byte, an opcode and a body.
public struct RCSPFrame: Equatable {
    public static let magic: [UInt8] = [0xFE, 0xDC, 0xBA]
    public static let terminator: UInt8 = 0xEF
    public static let maxBody = 1024

    public let flags: UInt8
    public let opcode: UInt8
    public let body: [UInt8]

    public init(flags: UInt8, opcode: UInt8, body: [UInt8]) {
        self.flags = flags
        self.opcode = opcode
        self.body = body
    }

    /// Encodes the frame: magic, flags, opcode, body length as a big endian
    /// UInt16, body, terminator.
    public func encoded() -> [UInt8] {
        var frame = Self.magic
        frame.append(flags)
        frame.append(opcode)
        let count = UInt16(clamping: body.count)
        frame.append(UInt8((count >> 8) & 0xFF))
        frame.append(UInt8(count & 0xFF))
        frame.append(contentsOf: body)
        frame.append(Self.terminator)
        return frame
    }

    /// True when the frame carries a command rather than a response.
    public var isCommand: Bool {
        flags & 0x80 != 0
    }

    /// The sequence number: the first body byte on a command, the second on a
    /// response, which carries the status byte first.
    public var sequence: UInt8? {
        let index = isCommand ? 0 : 1
        return body.count > index ? body[index] : nil
    }

    /// The status byte a response carries first. A command has none.
    public var status: UInt8? {
        isCommand ? nil : body.first
    }

    /// The body without the sequence and status bytes.
    public var payload: [UInt8] {
        let skip = isCommand ? 1 : 2
        return body.count > skip ? Array(body.dropFirst(skip)) : []
    }
}

/// Incremental decoder that keeps partial data across reads.
public struct RCSPFrameDecoder {
    private var buffer: [UInt8] = []

    public init() {}

    /// Appends a read and returns every frame it completes.
    public mutating func append(_ bytes: [UInt8]) -> [RCSPFrame] {
        buffer.append(contentsOf: bytes)
        var frames: [RCSPFrame] = []
        while true {
            guard let start = firstMagicIndex() else {
                // No magic yet: keep only the bytes that could begin one.
                let keep = RCSPFrame.magic.count - 1
                if buffer.count > keep {
                    buffer.removeFirst(buffer.count - keep)
                }
                break
            }
            if start > 0 {
                buffer.removeFirst(start)
            }
            guard buffer.count >= 7 else { break }
            let size = Int(buffer[5]) << 8 | Int(buffer[6])
            if size > RCSPFrame.maxBody {
                buffer.removeFirst()
                continue
            }
            let total = 8 + size
            guard buffer.count >= total else { break }
            guard buffer[total - 1] == RCSPFrame.terminator else {
                buffer.removeFirst()
                continue
            }
            frames.append(
                RCSPFrame(
                    flags: buffer[3],
                    opcode: buffer[4],
                    body: Array(buffer[7..<(7 + size)])))
            buffer.removeFirst(total)
        }
        return frames
    }

    private func firstMagicIndex() -> Int? {
        let magic = RCSPFrame.magic
        guard buffer.count >= magic.count else { return nil }
        for index in 0...(buffer.count - magic.count)
        where buffer[index..<(index + magic.count)].elementsEqual(magic) {
            return index
        }
        return nil
    }
}
