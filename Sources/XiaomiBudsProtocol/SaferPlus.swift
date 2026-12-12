// Ported from omarchy-headphones (https://github.com/ncr/omarchy-headphones),
// GPL-3.0-or-later, for the framing and the SAFER+ routine.
// This file is part of TWS Battery Bar, licensed GPL-3.0-or-later.

import Foundation

/// SAFER+ Ar' as Bluetooth uses it for the Redmi Buds 3 Pro handshake: the
/// challenge is the key, and the answer is a fixed block run through eight
/// rounds of the cipher.
public enum SaferPlus {
    /// Returns the 16 byte answer to a 16 byte challenge, or nil when the
    /// challenge is the wrong size.
    public static func response(challenge: [UInt8]) -> [UInt8]? {
        guard challenge.count == 16 else { return nil }
        var key = challenge
        key[15] ^= 6
        var register = key + [0]
        for byte in key {
            register[16] ^= byte
        }
        var keys: [[UInt8]] = [key]
        for round in 1...16 {
            register = register.map { (($0 >> 5) | ($0 << 3)) & 0xFF }
            keys.append(
                (0..<16).map { index in
                    register[(round + index) % 17] &+ bias[round - 1][index]
                })
        }
        let plain = authBlock
        var block = plain
        let inverse = xor.map { !$0 }
        for round in 0..<8 {
            if round == 2 {
                block = mix(block, plain, xor)
            }
            block = mix(block, keys[2 * round], xor)
            block = (0..<16).map { index in
                xor[index] ? exp[Int(block[index])] : log[Int(block[index])]
            }
            block = mix(block, keys[2 * round + 1], inverse)
            block = pht.map { row in
                var sum: UInt8 = 0
                for index in 0..<16 {
                    sum = sum &+ row[index] &* block[index]
                }
                return sum
            }
        }
        return mix(block, keys[16], xor)
    }

    // MARK: tables

    /// The fixed block the cipher runs over.
    private static let authBlock: [UInt8] = [
        0x11, 0x22, 0x33, 0x33, 0x22, 0x11, 0x11, 0x22,
        0x33, 0x33, 0x22, 0x11, 0x11, 0x22, 0x33, 0x33,
    ]

    /// Which of the two mixing operations each byte position uses.
    private static let xor: [Bool] = (0..<16).map { (0x9999 >> $0) & 1 != 0 }

    /// The exponentiation table over the field of 257, with 256 folded to 0.
    private static let exp: [UInt8] = (0..<256).map { index in
        let value = modPow(45, index, 257)
        return value == 256 ? 0 : UInt8(value)
    }

    /// The discrete logarithm table that inverts `exp`.
    private static let log: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for (index, value) in exp.enumerated() {
            table[Int(value)] = UInt8(index)
        }
        table[0] = 128
        return table
    }()

    /// The per round key bias.
    private static let bias: [[UInt8]] = (0..<16).map { row in
        (0..<16).map { column in
            let exponent = modPow(45, 17 * (row + 2) + column + 1, 257)
            let value = modPow(45, exponent, 257)
            return value == 256 ? 0 : UInt8(value)
        }
    }

    /// The pseudo Hadamard transform, a 16 by 16 matrix of small coefficients.
    private static let pht: [[UInt8]] = [
        [2, 1, 1, 1, 4, 2, 1, 1, 2, 2, 4, 2, 4, 4, 16, 8],
        [2, 1, 1, 1, 4, 2, 1, 1, 1, 1, 2, 1, 2, 2, 8, 4],
        [1, 1, 4, 2, 2, 2, 4, 2, 16, 8, 4, 4, 2, 1, 1, 1],
        [1, 1, 4, 2, 1, 1, 2, 1, 8, 4, 2, 2, 2, 1, 1, 1],
        [16, 8, 2, 2, 4, 2, 4, 4, 1, 1, 4, 2, 1, 1, 2, 1],
        [8, 4, 1, 1, 2, 1, 2, 2, 1, 1, 4, 2, 1, 1, 2, 1],
        [2, 2, 4, 2, 4, 4, 16, 8, 2, 1, 1, 1, 4, 2, 1, 1],
        [1, 1, 2, 1, 2, 2, 8, 4, 2, 1, 1, 1, 4, 2, 1, 1],
        [4, 2, 4, 4, 16, 8, 2, 2, 1, 1, 2, 1, 1, 1, 4, 2],
        [2, 1, 2, 2, 8, 4, 1, 1, 1, 1, 2, 1, 1, 1, 4, 2],
        [4, 4, 16, 8, 1, 1, 2, 1, 4, 2, 1, 1, 4, 2, 2, 2],
        [2, 2, 8, 4, 1, 1, 2, 1, 4, 2, 1, 1, 2, 1, 1, 1],
        [1, 1, 2, 1, 1, 1, 4, 2, 4, 4, 16, 8, 2, 2, 4, 2],
        [1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 8, 4, 1, 1, 2, 1],
        [4, 2, 1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 16, 8, 4, 4],
        [4, 2, 1, 1, 2, 1, 1, 1, 2, 1, 1, 1, 8, 4, 2, 2],
    ]

    // MARK: helpers

    /// Mixes two blocks byte by byte, adding where the flag is false and
    /// exclusive or where it is true.
    private static func mix(_ lhs: [UInt8], _ rhs: [UInt8], _ flags: [Bool]) -> [UInt8] {
        (0..<16).map { index in
            flags[index] ? lhs[index] ^ rhs[index] : lhs[index] &+ rhs[index]
        }
    }

    /// Modular exponentiation, so the tables can be built without a big
    /// integer type.
    private static func modPow(_ base: Int, _ exponent: Int, _ modulus: Int) -> Int {
        var result = 1
        var factor = base % modulus
        var remaining = exponent
        while remaining > 0 {
            if remaining & 1 == 1 {
                result = result * factor % modulus
            }
            factor = factor * factor % modulus
            remaining >>= 1
        }
        return result
    }
}
