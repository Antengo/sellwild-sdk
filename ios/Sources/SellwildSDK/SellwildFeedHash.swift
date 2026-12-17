// SellwildFeedHash.swift — the web widget's hashes, bit for bit
// (spec/FEED-PARITY.md section 1). Pure.

import Foundation

enum SellwildFeedHash {

    private static let offset: UInt32 = 0x811c9dc5
    private static let prime: UInt32 = 0x01000193

    /// FNV-1a 32-bit over the string's UTF-8 bytes: the web's
    /// `failures/core.ts` `fnv1a32`, used for a reader's place in slices.
    static func fnv1a32(_ s: String) -> UInt32 {
        var h = offset
        for byte in s.utf8 {
            h ^= UInt32(byte)
            h = h &* prime
        }
        return h
    }

    /// FNV-1a 32-bit over the string's UTF-16 code units (the web's
    /// `charCodeAt`): the web's `utils/feedArm.ts` `hashKey`, used for the
    /// click tag.
    static func hashKey(_ s: String) -> UInt32 {
        var h = offset
        for unit in s.utf16 {
            h ^= UInt32(unit)
            h = h &* prime
        }
        return h
    }

    /// 36^6: the tag is six base-36 characters.
    static let tagSpace: UInt32 = 2_176_782_336

    /// The click tag `sw=`: base36(hashKey("experiment|arm|rv") mod 36^6),
    /// left-padded with "0" to six characters.
    static func feedTag(experiment: String, arm: String, rv: String) -> String {
        baseDigits(UInt64(hashKey("\(experiment)|\(arm)|\(rv)") % tagSpace), base: 36, width: 6)
    }

    private static let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    /// `value` in `base` (2-36, else 16), lower case, zero-padded to `width`.
    static func baseDigits(_ value: UInt64, base: Int, width: Int) -> String {
        let b = UInt64((2...36).contains(base) ? base : 16)
        var n = value
        var out: [Character] = []
        repeat {
            out.append(digits[Int(n % b)])
            n /= b
        } while n > 0
        while out.count < width { out.append("0") }
        return String(out.reversed())
    }
}
