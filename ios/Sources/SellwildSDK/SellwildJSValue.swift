// SellwildJSValue.swift — reads remote config and JSON values the way the
// web widget's JavaScript reads them, so the parity code gives the same
// answer for the same input. Pure.

import Foundation

enum SellwildJSValue {

    /// Whether a JSON value is a boolean. `JSONSerialization` gives booleans
    /// as `NSNumber`, and `as? Bool` also matches the numbers 0 and 1, so
    /// this checks the CoreFoundation type.
    static func isBool(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return value is Bool }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    /// JavaScript `Number(value)`: null and blank text are 0, booleans 0/1,
    /// numeric text its number, anything else NaN.
    static func number(_ value: Any?) -> Double {
        switch value {
        case nil, is NSNull:
            return 0
        case let n as NSNumber:
            return isBool(n) ? (n.boolValue ? 1 : 0) : n.doubleValue
        case let b as Bool:
            return b ? 1 : 0
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return 0 }
            return Double(t) ?? .nan
        default:
            return .nan
        }
    }

    /// The web's `numeric`: a finite number, or numeric text; nil otherwise
    /// (booleans included).
    static func numeric(_ value: Any?) -> Double? {
        if isBool(value) { return nil }
        switch value {
        case let n as NSNumber:
            return n.doubleValue.isFinite ? n.doubleValue : nil
        case let s as String:
            let n = number(s)
            return n.isFinite ? n : nil
        default:
            return nil
        }
    }

    /// The web's `envFlag`: text is a switch ("false", "0", "no", "off" are
    /// off), anything else its truthiness.
    static func flag(_ value: Any?) -> Bool {
        if let s = value as? String {
            let text = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !s.isEmpty && !["false", "0", "no", "off"].contains(text)
        }
        if isBool(value) { return (value as? NSNumber)?.boolValue ?? (value as? Bool ?? false) }
        if let n = value as? NSNumber { return n.doubleValue != 0 && !n.doubleValue.isNaN }
        return false
    }

    /// A value that may be JSON text: parsed when it is text, as is when not.
    /// Text that does not parse is nil.
    static func parsedJSON(_ value: Any?) -> Any? {
        guard let s = value as? String else { return value }
        guard let data = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Whether `pattern` matches the whole string (a trailing newline does
    /// not slip past `$`).
    static func matches(_ s: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        guard let r = s.range(of: pattern, options: regexOptions(caseInsensitive)) else { return false }
        return r.lowerBound == s.startIndex && r.upperBound == s.endIndex
    }

    /// Whether `pattern` matches anywhere in the string (anchor it with `^`).
    static func found(_ s: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        s.range(of: pattern, options: regexOptions(caseInsensitive)) != nil
    }

    private static func regexOptions(_ caseInsensitive: Bool) -> String.CompareOptions {
        caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression
    }

    /// A listing id as the web reads it: text or a number, else nil. The
    /// decoder turns a missing id into "", which counts as none.
    static func listingId(_ listing: SellwildListing) -> String? {
        listing.id.isEmpty ? nil : listing.id
    }

    /// The last path part of a URL (the web's `urlFileName`).
    static func urlFileName(_ url: String) -> String {
        let end = url.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? url.endIndex
        let path = url[..<end]
        guard let slash = path.lastIndex(of: "/") else { return String(path) }
        return String(path[path.index(after: slash)...])
    }
}
