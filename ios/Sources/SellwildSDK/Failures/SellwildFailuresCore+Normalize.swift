// SellwildFailuresCore+Normalize.swift — the field normalizers and the
// dedupe key of the pure failure core (contracts/FAILURES.md), split out of
// SellwildFailuresCore.swift to keep that file within its lint size.

import Foundation

extension SellwildFailuresCore {

    // MARK: Field normalizers

    /// A code that fails the registry format becomes "client.code.invalid".
    static func normalizeCode(_ code: Any?) -> String {
        guard let s = string(code), s.utf16.count <= Limits.codeMax else { return invalidCode }
        let parts = s.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
        let valid = parts.count == 3 && parts.enumerated().allSatisfy { n, part in
            guard let first = part.first, ("a"..."z").contains(first) else { return false }
            return part.dropFirst().allSatisfy { c in
                ("a"..."z").contains(c) || isDigit(c) || (n > 0 && c == "_")
            }
        }
        return valid ? s : invalidCode
    }

    /// Exact match against the component list, else "unknown".
    static func normalizeComponent(_ component: Any?) -> String {
        member(component, of: components) ?? unknown
    }

    /// Exact match against fatal | error | warn, else "error".
    static func normalizeSeverity(_ severity: Any?) -> String {
        member(severity, of: severities) ?? "error"
    }

    private static func isInteger(_ d: Double) -> Bool {
        d.isFinite && d.rounded(.towardZero) == d
    }

    /// HTTP status as exactly three digits, else nil.
    static func normalizeHttpStatus(_ v: Any?) -> String? {
        switch value(v) {
        case .number(let d):
            return isInteger(d) && (100...999).contains(d) ? String(Int(d)) : nil
        case .string(let s):
            let t = trimAscii(s)
            return t.unicodeScalars.count == 3 && t.unicodeScalars.allSatisfy(isDigit) ? t : nil
        default:
            return nil
        }
    }

    /// Integer numbers or strings; cleaned and cut to 32 code points.
    static func normalizeZoneId(_ v: Any?) -> String? {
        let s: String
        switch value(v) {
        case .number(let d):
            // Number.isSafeInteger
            guard isInteger(d), abs(d) <= 9_007_199_254_740_991 else { return nil }
            s = String(Int64(d))
        case .string(let raw):
            s = raw
        default:
            return nil
        }
        return cleanBounded(s, Limits.zoneId)
    }

    static func cleanBounded(_ v: Any?, _ max: Int) -> String? {
        guard string(v) != nil else { return nil }
        let t = cleanText(v)
        return t.isEmpty ? nil : truncateUnicode(t, max)
    }

    // MARK: Dedupe

    /// action|label|errName|first 64 code points of the sanitized, uncut message.
    static func dedupeKey(action: String, label: String, errName: String?, msgFull: String) -> String {
        [action, label, errName ?? "", firstCodePoints(msgFull, Limits.msgKey)].joined(separator: "|")
    }

    /// The sanitized `message` and error message joined with ": ", the error
    /// message left out when it equals the message (FAILURES.md 7.5).
    static func fullMessage(_ input: Input) -> String {
        let fromMessage = sanitizeMessage(input.message)
        let fromError = sanitizeMessage(input.errMessage)
        let parts = same(fromError, fromMessage) ? [fromMessage] : [fromMessage, fromError]
        return parts.filter { !$0.isEmpty }.joined(separator: ": ")
    }
}
