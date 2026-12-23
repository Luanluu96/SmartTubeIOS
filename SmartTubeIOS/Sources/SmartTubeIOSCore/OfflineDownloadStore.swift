import Foundation
import Observation

// MARK: - OfflineMediaType

/// Supported offline download media formats.
public enum OfflineMediaType: String, Codable, Sendable, CaseIterable {
    case mp3
    case mp4

    public var displayName: String {
        switch self {
        case .mp3: return "MP3"
        case .mp4: return "MP4"
        }
    }

    public var fileExtension: String {
        switch self {
        case .mp3: return "m4a"
        case .mp4: return "mp4"
        }
    }
}

// MARK: - OfflineDownloadItem

/// A downloaded MP3 or MP4 item persisted in MMKV (via `KeyValueStorage`).
/// Stores the original download link alongside metadata and local file name.
public struct OfflineDownloadItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let thumbnailURL: URL?
    public let duration: Double
    public let mediaType: OfflineMediaType
    public let qualityLabel: String
    public let downloadLink: String
    public let localFileName: String
    public let fileSizeBytes: Int64
    public let downloadedAt: Date

    public init(
        id: String = UUID().uuidString,
        videoId: String,
        title: String,
        channelTitle: String,
        thumbnailURL: URL?,
        duration: Double,
        mediaType: OfflineMediaType,
        qualityLabel: String,
        downloadLink: String,
        localFileName: String,
        fileSizeBytes: Int64,
        downloadedAt: Date = Date()
    ) {
        self.id = id
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.mediaType = mediaType
        self.qualityLabel = qualityLabel
        self.downloadLink = downloadLink
        self.localFileName = localFileName
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
    }

    /// Synthesises a `Video` value with `localFileURL` populated for offline playback.
    public func video(at localURL: URL) -> Video {
        var v = Video(
            id: videoId,
            title: title,
            channelTitle: channelTitle,
            thumbnailURL: thumbnailURL,
            duration: duration
        )
        v.localFileURL = localURL
        return v
    }
}

// MARK: - OfflineDownloadStore

/// Persistent registry of downloaded MP3/MP4 items backed by MMKV (`KeyValueStorage`).
///
/// Media files live in `Documents/SmartTubeDownloads/<localFileName>`, while the
/// metadata and original download links are persisted in MMKV under `smarttube.downloads`.
@Observable
@MainActor
public final class OfflineDownloadStore {
    public static let shared = OfflineDownloadStore()

    private static let storageKey = "offline_downloads_v1"

    public private(set) var entries: [OfflineDownloadItem] = []

    private var storage: KeyValueStorage
    private let downloadsDirectoryOverride: URL?

    public var downloadsDirectory: URL {
        if let downloadsDirectoryOverride {
            return downloadsDirectoryOverride
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SmartTubeDownloads")
    }

    public init(
        storage: KeyValueStorage = UserDefaultsKeyValueStorage(),
        downloadsDirectory: URL? = nil
    ) {
        self.storage = storage
        self.downloadsDirectoryOverride = downloadsDirectory
        loadFromStorage()
    }

    /// Replaces the backing storage (called at app launch with `MMKVKeyValueStorage`).
    public static func configure(storage: KeyValueStorage) {
        shared.storage = storage
        shared.loadFromStorage()
    }

    /// Returns the local file URL for a downloaded item.
    public func fileURL(for item: OfflineDownloadItem) -> URL {
        downloadsDirectory.appendingPathComponent(item.localFileName)
    }

    /// Generates a unique local destination URL for a new download.
    public func makeDestinationURL(videoId: String, mediaType: OfflineMediaType, qualityLabel: String) -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let safeId = videoId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "video"
        let safeQuality =
            qualityLabel.replacingOccurrences(of: " ", with: "_")
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "std"
        let unique = String(UUID().uuidString.prefix(8))
        let fileName = "\(safeId)_\(mediaType.rawValue)_\(safeQuality)_\(unique).\(mediaType.fileExtension)"
        return downloadsDirectory.appendingPathComponent(fileName)
    }

    /// Adds or replaces an entry matching the same `videoId`, `mediaType`, and `qualityLabel`,
    /// then persists the list to MMKV.
    public func add(_ item: OfflineDownloadItem) {
        let existing = entries.filter {
            $0.videoId == item.videoId && $0.mediaType == item.mediaType && $0.qualityLabel == item.qualityLabel
        }
        for old in existing where old.localFileName != item.localFileName {
            try? FileManager.default.removeItem(at: fileURL(for: old))
        }
        entries.removeAll {
            $0.videoId == item.videoId && $0.mediaType == item.mediaType && $0.qualityLabel == item.qualityLabel
        }
        entries.insert(item, at: 0)
        saveToStorage()
    }

    /// Removes the item from MMKV and deletes its local media file.
    public func remove(id: String) {
        if let item = entries.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: fileURL(for: item))
        }
        entries.removeAll { $0.id == id }
        saveToStorage()
    }

    /// Removes all items from MMKV and deletes their local media files.
    public func removeAll() {
        for item in entries {
            try? FileManager.default.removeItem(at: fileURL(for: item))
        }
        entries.removeAll()
        storage.removeValue(forKey: Self.storageKey)
    }

    // MARK: - Persistence

    private func loadFromStorage() {
        guard let data = storage.data(forKey: Self.storageKey),
            let decoded = try? JSONDecoder().decode([OfflineDownloadItem].self, from: data)
        else {
            entries = []
            return
        }
        let fm = FileManager.default
        entries =
            decoded
            .filter { fm.fileExists(atPath: fileURL(for: $0).path) }
            .sorted { $0.downloadedAt > $1.downloadedAt }
    }

    private func saveToStorage() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        storage.set(data, forKey: Self.storageKey)
    }
}
