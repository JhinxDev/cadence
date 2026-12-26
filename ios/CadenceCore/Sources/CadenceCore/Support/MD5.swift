import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// MD5 is only used where the OpenSubsonic token scheme demands it and to build stable folder names.
enum MD5 {
    static func hex(_ string: String) -> String {
        #if canImport(CryptoKit)
        return Insecure.MD5.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        return portableHex(Array(string.utf8))
        #endif
    }

    #if !canImport(CryptoKit)
    private static func portableHex(_ input: [UInt8]) -> String {
        let shifts: [UInt32] = [
            7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
            5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
            4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
            6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
        ]
        let constants: [UInt32] = (0..<64).map { index in
            UInt32(truncatingIfNeeded: UInt64(abs(sin(Double(index + 1))) * 4_294_967_296))
        }
        var message = input
        let bitLength = UInt64(input.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 0, to: 64, by: 8) {
            message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }
        var h: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476]
        for chunk in stride(from: 0, to: message.count, by: 64) {
            let words: [UInt32] = (0..<16).map { word in
                let base = chunk + word * 4
                return UInt32(message[base])
                    | UInt32(message[base + 1]) << 8
                    | UInt32(message[base + 2]) << 16
                    | UInt32(message[base + 3]) << 24
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            for i in 0..<64 {
                let f: UInt32
                let g: Int
                switch i {
                case 0..<16:
                    f = (b & c) | (~b & d)
                    g = i
                case 16..<32:
                    f = (d & b) | (~d & c)
                    g = (5 * i + 1) % 16
                case 32..<48:
                    f = b ^ c ^ d
                    g = (3 * i + 5) % 16
                default:
                    f = c ^ (b | ~d)
                    g = (7 * i) % 16
                }
                let sum = a &+ f &+ constants[i] &+ words[g]
                a = d
                d = c
                c = b
                b = b &+ ((sum << shifts[i]) | (sum >> (32 - shifts[i])))
            }
            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
        }
        return h.flatMap { value in
            (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
        }
        .map { String(format: "%02x", $0) }
        .joined()
    }
    #endif
}
