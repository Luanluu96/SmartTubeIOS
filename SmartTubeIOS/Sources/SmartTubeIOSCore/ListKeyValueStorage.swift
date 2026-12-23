import Foundation

// MARK: - KeyValueStorage

/// Thread-safe key-value binary storage abstraction used by list stores and feed caches.
/// `SmartTubeIOSCore` stays Foundation-only by depending on this protocol; `SmartTubeIOS`
/// provides the MMKV-backed implementation at app launch via `ListStorage.configure(...)`.
public protocol KeyValueStorage: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data, forKey key: String)
    func removeValue(forKey key: String)
    func removeAll()
}

// MARK: - UserDefaultsKeyValueStorage

/// Default `KeyValueStorage` backed by `UserDefaults`. Used as a fallback when MMKV has not
/// been configured (e.g. extensions or `suiteName`-isolated unit tests).
public final class UserDefaultsKeyValueStorage: KeyValueStorage, @unchecked Sendable {
    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func set(_ data: Data, forKey key: String) {
        defaults.set(data, forKey: key)
    }

    public func removeValue(forKey key: String) {
        defaults.removeObject(forKey: key)
    }

    public func removeAll() {
        for key in defaults.dictionaryRepresentation().keys {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - InMemoryKeyValueStorage

/// Thread-safe in-memory `KeyValueStorage` for deterministic unit tests.
public final class InMemoryKeyValueStorage: KeyValueStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? {
        lock.withLock { storage[key] }
    }

    public func set(_ data: Data, forKey key: String) {
        lock.withLock { storage[key] = data }
    }

    public func removeValue(forKey key: String) {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }

    public func removeAll() {
        lock.withLock { storage.removeAll() }
    }
}

// MARK: - ListStorage

/// Global registry for the app's persistent list storage (`shared`) and remote feed cache
/// (`feedCache`). Defaults to `UserDefaultsKeyValueStorage` until `configure(...)` is called
/// with MMKV instances at app startup.
public enum ListStorage {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _shared: any KeyValueStorage = UserDefaultsKeyValueStorage()
    private nonisolated(unsafe) static var _feedCache: any KeyValueStorage = UserDefaultsKeyValueStorage()

    /// Persistent storage for user-owned lists (queue, search history, local subscriptions,
    /// local watch history, RSS feeds, watch later membership, video state).
    public static var shared: any KeyValueStorage {
        lock.withLock { _shared }
    }

    /// Ephemeral disk cache for remote feeds and browse/playlist/channel lists.
    /// Cleared on sign-out or active-channel switch without affecting user-owned lists.
    public static var feedCache: any KeyValueStorage {
        lock.withLock { _feedCache }
    }

    /// Configures the global storage backends. Call once at app startup before stores are accessed.
    public static func configure(persistent: any KeyValueStorage, feedCache: any KeyValueStorage) {
        lock.withLock {
            _shared = persistent
            _feedCache = feedCache
        }
    }

    /// Helper that loads Codable values from `storage`, with one-time migration from
    /// `UserDefaults.standard` when `migrateFromDefaultsKey` is provided.
    public static func loadCodable<T: Decodable>(
        _ type: T.Type,
        forKey key: String,
        from storage: any KeyValueStorage = ListStorage.shared,
        migrateFromDefaults: UserDefaults? = .standard
    ) -> T? {
        if let data = storage.data(forKey: key),
            let decoded = try? JSONDecoder().decode(type, from: data)
        {
            return decoded
        }
        if let defaults = migrateFromDefaults,
            let legacyData = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode(type, from: legacyData)
        {
            storage.set(legacyData, forKey: key)
            return decoded
        }
        return nil
    }

    /// Encodes and stores `value` in `storage`.
    public static func saveCodable<T: Encodable>(
        _ value: T,
        forKey key: String,
        to storage: any KeyValueStorage = ListStorage.shared
    ) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        storage.set(data, forKey: key)
    }
}
