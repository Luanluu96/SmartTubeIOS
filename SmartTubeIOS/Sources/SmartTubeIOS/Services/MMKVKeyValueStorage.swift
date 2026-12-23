import Foundation
import MMKV
import SmartTubeIOSCore
import os

private let mmkvLog = Logger(subsystem: appSubsystem, category: "MMKVStorage")

// MARK: - MMKVKeyValueStorage

/// `KeyValueStorage` backed by Tencent's `MMKV` memory-mapped key-value store.
/// MMKV instances are thread-safe internally.
public final class MMKVKeyValueStorage: KeyValueStorage, @unchecked Sendable {
    private let mmkv: MMKV

    public init?(mmapID: String) {
        guard let instance = MMKV(mmapID: mmapID) else {
            mmkvLog.error("Failed to open MMKV instance for mmapID=\(mmapID, privacy: .public)")
            return nil
        }
        self.mmkv = instance
    }

    public func data(forKey key: String) -> Data? {
        mmkv.data(forKey: key)
    }

    public func set(_ data: Data, forKey key: String) {
        mmkv.set(data, forKey: key)
    }

    public func removeValue(forKey key: String) {
        mmkv.removeValue(forKey: key)
    }

    public func removeAll() {
        mmkv.clearAll()
    }
}

// MARK: - MMKVStorageBootstrap

/// Initializes MMKV once and wires `ListStorage.shared` and `ListStorage.feedCache`.
public enum MMKVStorageBootstrap {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var isConfigured = false

    public static func configure() {
        lock.lock()
        defer { lock.unlock() }
        guard !isConfigured else { return }

        MMKV.initialize(rootDir: nil, logLevel: .warning)
        if let persistent = MMKVKeyValueStorage(mmapID: "smarttube.lists"),
            let feedCache = MMKVKeyValueStorage(mmapID: "smarttube.feed_cache")
        {
            ListStorage.configure(persistent: persistent, feedCache: feedCache)
            mmkvLog.info("MMKV list storage configured")
        } else {
            mmkvLog.error("MMKV initialization failed; keeping default UserDefaults storage")
        }
        if let downloadsStorage = MMKVKeyValueStorage(mmapID: "smarttube.downloads") {
            Task { @MainActor in
                OfflineDownloadStore.configure(storage: downloadsStorage)
            }
            mmkvLog.info("MMKV download storage configured")
        }
        isConfigured = true
    }
}
