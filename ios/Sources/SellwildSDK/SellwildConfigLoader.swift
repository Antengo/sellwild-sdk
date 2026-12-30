import Foundation

/// Decides whether `SellwildSDK.configure` downloads the config or reuses the
/// one it already has. The same rules apply on Android
/// (`SellwildConfigLoader.kt`) and in the JavaScript core (`remote-config.ts`):
///
///  1. A config downloaded less than `reuseSeconds` ago is returned from
///     memory. An app that calls `configure` on every screen downloads once.
///  2. After that the next call downloads again and waits for it, so a change
///     made by Sellwild reaches an open app within `reuseSeconds` plus one call.
///  3. Calls made while a download is running share it.
///  4. Only a good download is kept in memory. After a failed one the call gets
///     the copy saved on disk, and the next call tries the download again.
final class SellwildConfigLoader: @unchecked Sendable {

    /// How long a downloaded config is reused. Matches the CDN's `max-age`.
    static let reuseSeconds: TimeInterval = 300

    /// One download. It reports its own failure.
    typealias Fetch = @Sendable (
        _ partnerCode: String, _ slug: String, _ timeout: TimeInterval, _ platform: String
    ) async -> SellwildSDK.FetchOutcome

    private struct Key: Hashable {
        let partnerCode: String
        let slug: String
    }

    /// The timeout is part of the key: a caller never waits longer than it asked
    /// to because it joined a more patient download.
    private struct DownloadKey: Hashable {
        let key: Key
        let timeout: TimeInterval
    }

    private struct Download {
        let id: UUID
        let task: Task<SellwildConfig, Never>
    }

    private let lock = NSLock()
    private var recent: [Key: (config: SellwildConfig, at: TimeInterval)] = [:]
    private var running: [DownloadKey: Download] = [:]
    /// How long each good download took, until `configure` records it.
    private var downloadMs: [Key: Double] = [:]

    private let directory: URL?
    private let now: @Sendable () -> TimeInterval
    private let fetch: Fetch

    /// `SellwildSDK.ConfigureEnvironment` makes the one partners use. `now` is
    /// for tests.
    init(
        directory: URL? = nil,
        now: @escaping @Sendable () -> TimeInterval = SellwildConfigLoader.secondsSinceBoot,
        fetch: @escaping Fetch
    ) {
        self.directory = directory
        self.now = now
        self.fetch = fetch
    }

    /// Seconds since boot, time asleep included. `SellwildClock.uptime` stops
    /// while the device sleeps, which would make an hours-old config look recent, and the
    /// wall clock can be changed by the user.
    static let secondsSinceBoot: @Sendable () -> TimeInterval = {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    func load(
        partnerCode: String,
        slug: String,
        timeout: TimeInterval,
        useCachedConfigFirst: Bool,
        platform: String
    ) async -> SellwildConfig {
        if let config = recentConfig(Key(partnerCode: partnerCode, slug: slug)) { return config }

        let saved = useCachedConfigFirst
            ? SellwildSDK.savedConfig(partnerCode: partnerCode, slug: slug, cacheDirectory: directory)
            : nil
        let download = startOrJoinDownload(
            partnerCode: partnerCode, slug: slug, timeout: timeout, platform: platform
        )
        // With a saved copy, the download goes on by itself for the next call.
        if let saved { return saved }
        return await download.value
    }

    /// The switches the last run's config held, for what is logged and sent
    /// before this run's config is in.
    func savedValues(partnerCode: String, slug: String) -> [String: Any]? {
        SellwildConfigCache.savedValues(partnerCode: partnerCode, slug: slug, directory: directory)
    }

    /// Forget what is in memory, so the next call downloads. A download already
    /// running still answers its callers but is not kept. The copy on disk stays.
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        recent.removeAll()
        running.removeAll()
    }

    /// The time of the last good download, in milliseconds, or nil when it was
    /// already taken or nothing was downloaded: a reused config is no download.
    func takeDownloadMs(partnerCode: String, slug: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return downloadMs.removeValue(forKey: Key(partnerCode: partnerCode, slug: slug))
    }

    private func recentConfig(_ key: Key) -> SellwildConfig? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = recent[key], now() - entry.at < Self.reuseSeconds else { return nil }
        return entry.config
    }

    private func startOrJoinDownload(
        partnerCode: String, slug: String, timeout: TimeInterval, platform: String
    ) -> Task<SellwildConfig, Never> {
        let key = DownloadKey(key: Key(partnerCode: partnerCode, slug: slug), timeout: timeout)
        lock.lock()
        defer { lock.unlock() }
        if let download = running[key] { return download.task }

        let id = UUID()
        let task = Task.detached(priority: .userInitiated) { [self] in
            let started = SellwildTiming.monotonic()
            let outcome = await fetch(partnerCode, slug, timeout, platform)
            let ms = (SellwildTiming.monotonic() - started) * 1000
            let config = SellwildSDK.resolveConfig(
                partnerCode: partnerCode, slug: slug, outcome: outcome, cacheDirectory: directory
            )
            finish(key, id: id, ms: ms, outcome: outcome, config: config)
            return config
        }
        running[key] = Download(id: id, task: task)
        return task
    }

    private func finish(
        _ key: DownloadKey, id: UUID, ms: Double, outcome: SellwildSDK.FetchOutcome, config: SellwildConfig
    ) {
        lock.lock()
        defer { lock.unlock() }
        // Cleared while it ran: not ours to keep.
        guard running[key]?.id == id else { return }
        running[key] = nil
        if case .payload = outcome {
            recent[key.key] = (config, now())
            downloadMs[key.key] = ms
        } else if outcome == .gone {
            recent[key.key] = nil
        }
    }
}
