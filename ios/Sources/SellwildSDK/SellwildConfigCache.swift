import Foundation

// MARK: - SellwildConfigCache
//
// Last-good remote config, persisted so a failed fetch (offline launch, CDN
// blip, timeout) still configures ad zones and the ad stack. One file per
// partnerCode + slug:
//
//   <Application Support>/SellwildSDK/config-<partner>-<slug>-<hash>.json
//
// <hash> is a stable hash of the raw "partner/slug" key, so keys that
// sanitize to the same text never share a file.
//
// The file holds the raw CDN response body, untouched. No TTL — a stale
// config beats none. A disk error is reported and otherwise ignored: caching is
// best-effort and must never throw or crash the host app.

enum SellwildConfigCache {

    /// Default cache directory, or nil if Application Support is unavailable.
    static var defaultDirectory: URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("SellwildSDK", isDirectory: true)
    }

    /// Replace anything outside `[A-Za-z0-9_-]` with `_` so partner/slug are
    /// safe as a single path component (no separators, no `..`).
    static func sanitize(_ component: String) -> String {
        String(component.unicodeScalars.map { u -> Character in
            switch u {
            case "A"..."Z", "a"..."z", "0"..."9", "_", "-": return Character(u)
            default: return "_"
            }
        })
    }

    /// Longest sanitized partner/slug kept in the file name.
    static let maxComponentLength = 64

    /// Stable (process-independent) FNV-1a hash of the raw key, as hex. Keeps
    /// keys that sanitize alike ("a-b"+"c" vs "a"+"b-c", "a/b" vs "a_b") in
    /// separate files. `hashValue` is seeded per process, so it can't be used.
    static func keyHash(partnerCode: String, slug: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(partnerCode)/\(slug)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    static func fileName(partnerCode: String, slug: String) -> String {
        let partner = String(sanitize(partnerCode).prefix(maxComponentLength))
        let slugPart = String(sanitize(slug).prefix(maxComponentLength))
        return "config-\(partner)-\(slugPart)-\(keyHash(partnerCode: partnerCode, slug: slug)).json"
    }

    static func fileURL(partnerCode: String, slug: String, directory: URL? = nil) -> URL? {
        (directory ?? defaultDirectory)?
            .appendingPathComponent(fileName(partnerCode: partnerCode, slug: slug), isDirectory: false)
    }

    /// Persist a raw config payload. Creates the directory on demand and
    /// writes atomically. A failure is reported (`storage.cache_dir.exception`
    /// or `storage.write.exception`) and otherwise ignored: it only means no
    /// fallback next launch.
    static func store(_ data: Data, partnerCode: String, slug: String, directory: URL? = nil) {
        guard let url = fileURL(partnerCode: partnerCode, slug: slug, directory: directory) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        } catch {
            SellwildFailures.log(code: .storageCacheDirException, component: .storage, severity: .warn, error: error,
                                 message: "config cache directory could not be created",
                                 context: ["op": "config_cache"])
            return
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            SellwildFailures.log(code: .storageWriteException, component: .storage, severity: .warn, error: error,
                                 message: "config cache could not be written", context: ["op": "config_cache"])
        }
    }

    /// The last stored payload for this partner + slug, or nil if there is
    /// none or it can't be read (reported as `storage.read.exception`).
    static func load(partnerCode: String, slug: String, directory: URL? = nil) -> Data? {
        guard let url = fileURL(partnerCode: partnerCode, slug: slug, directory: directory),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            SellwildFailures.log(code: .storageReadException, component: .storage, severity: .warn, error: error,
                                 message: "config cache could not be read", context: ["op": "config_cache"])
            return nil
        }
    }

    /// The last stored config's values, or nil when there is none that can be
    /// read. Quiet: `load` reports a file that cannot be read when the config
    /// itself is needed.
    static func savedValues(partnerCode: String, slug: String, directory: URL? = nil) -> [String: Any]? {
        fileURL(partnerCode: partnerCode, slug: slug, directory: directory)
            .flatMap { FileManager.default.contents(atPath: $0.path) }
            .flatMap(jsonObject)
    }

    /// Delete the stored payload for this partner + slug, if any, and its 403
    /// count. A failure is reported (`storage.write.exception`) and otherwise
    /// ignored.
    static func remove(partnerCode: String, slug: String, directory: URL? = nil) {
        deleteFile(fileURL(partnerCode: partnerCode, slug: slug, directory: directory))
        clearDenied(partnerCode: partnerCode, slug: slug, directory: directory)
    }

    private static func deleteFile(_ url: URL?) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            SellwildFailures.log(code: .storageWriteException, component: .storage, severity: .warn, error: error,
                                 message: "config cache could not be deleted", context: ["op": "config_cache"])
        }
    }

    // 403 answers in a row for this partner + slug, kept beside the payload so
    // the count survives a relaunch. See `SellwildSDK.deniedAnswersBeforeGone`.

    static func deniedURL(partnerCode: String, slug: String, directory: URL? = nil) -> URL? {
        fileURL(partnerCode: partnerCode, slug: slug, directory: directory)?
            .appendingPathExtension("denied")
    }

    /// Count one more 403 and return the new total. Returns 1 when the count
    /// cannot be read or saved, so a broken disk never deletes a saved config.
    @discardableResult
    static func recordDenied(partnerCode: String, slug: String, directory: URL? = nil) -> Int {
        guard let url = deniedURL(partnerCode: partnerCode, slug: slug, directory: directory) else { return 1 }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            // No file is the usual case: the first 403 in a row.
            let stored = FileManager.default.contents(atPath: url.path).flatMap { String(data: $0, encoding: .utf8) }
            let before = max(stored.flatMap { Int($0) } ?? 0, 0)
            let count = before == .max ? before : before + 1
            try Data(String(count).utf8).write(to: url, options: .atomic)
            return count
        } catch {
            SellwildFailures.log(code: .storageWriteException, component: .storage, severity: .warn, error: error,
                                 message: "the count of 403 config answers could not be kept",
                                 context: ["op": "config_cache"])
            return 1
        }
    }

    static func clearDenied(partnerCode: String, slug: String, directory: URL? = nil) {
        deleteFile(deniedURL(partnerCode: partnerCode, slug: slug, directory: directory))
    }

    /// Parse a payload as a JSON object; nil for anything else.
    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
