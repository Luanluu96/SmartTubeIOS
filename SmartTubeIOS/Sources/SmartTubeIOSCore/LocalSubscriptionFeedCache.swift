import Foundation

// MARK: - LocalSubscriptionFeedCache
//
// Per-channel TTL cache for local subscription feed videos.
// Prevents redundant RSS fetches when the user navigates away and back.
// Mirrors VideoPreloadCache's entry / TTL structure.
// Thread-safe: Swift actor.

public actor LocalSubscriptionFeedCache {

    // MARK: - Singleton

    public static let shared = LocalSubscriptionFeedCache()

    // MARK: - TTL

    /// Cache lifetime — matches FreeTube's implicit refresh behaviour.
    static let ttl: TimeInterval = 15 * 60  // 15 minutes

    // MARK: - State

    private struct DiskEntry: Codable, Sendable {
        let videos: [Video]
        let storedAt: Date
    }

    private var cache = TTLCache<String, [Video]>(ttl: LocalSubscriptionFeedCache.ttl)
    private let storage: any KeyValueStorage

    public init(storage: any KeyValueStorage = ListStorage.feedCache) {
        self.storage = storage
    }

    private static func storageKey(for channelId: String) -> String {
        "subfeed:\(channelId)"
    }

    // MARK: - Public API

    /// Returns cached videos for `channelId` if still within TTL; nil if stale or missing.
    public func videos(for channelId: String) -> [Video]? {
        if let inMemory = cache.get(channelId) {
            return inMemory
        }
        guard
            let entry = ListStorage.loadCodable(
                DiskEntry.self,
                forKey: Self.storageKey(for: channelId),
                from: storage,
                migrateFromDefaults: nil
            )
        else { return nil }
        guard Date().timeIntervalSince(entry.storedAt) < Self.ttl else {
            storage.removeValue(forKey: Self.storageKey(for: channelId))
            return nil
        }
        cache.set(entry.videos, for: channelId)
        return entry.videos
    }

    /// Stores a fetch result for `channelId`, stamped with the current time.
    public func store(videos: [Video], for channelId: String) {
        cache.set(videos, for: channelId)
        ListStorage.saveCodable(
            DiskEntry(videos: videos, storedAt: Date()),
            forKey: Self.storageKey(for: channelId),
            to: storage
        )
    }

    /// Removes the cached entry for `channelId` (e.g. after unfollow).
    public func invalidate(channelId: String) {
        cache.invalidate(channelId)
        storage.removeValue(forKey: Self.storageKey(for: channelId))
    }

    /// Clears all cached entries. Call on manual pull-to-refresh.
    public func invalidateAll() {
        cache.invalidateAll()
    }
}
