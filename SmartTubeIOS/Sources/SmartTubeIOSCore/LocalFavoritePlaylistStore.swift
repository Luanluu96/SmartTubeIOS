import Foundation
import Observation

// MARK: - LocalMixPlaylist

/// A user-curated on-device mix playlist containing an ordered list of videos.
public struct LocalMixPlaylist: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var videos: [Video]
    public let createdAt: Date
    public var updatedAt: Date

    public var thumbnailURL: URL? { videos.first?.thumbnailURL }

    public init(
        id: String = UUID().uuidString,
        title: String,
        videos: [Video] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.videos = videos
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - LocalFavoritePlaylistStore

/// On-device store for favorite local playlists, supporting two types:
/// 1. Favorite Mix Playlists (`mixPlaylists`): named playlists each containing a list of videos.
/// 2. Common Single Video List (`singleVideos`): a shared list of individual favorite videos.
@Observable
@MainActor
public final class LocalFavoritePlaylistStore {
    public static let shared = LocalFavoritePlaylistStore(
        storage: ListStorage.shared,
        migrateFromDefaults: .standard
    )

    private struct StoragePayload: Codable, Sendable {
        var mixPlaylists: [LocalMixPlaylist]
        var singleVideos: [Video]
    }

    private static let defaultsKey = "com.smarttube.localFavoritePlaylists"

    public private(set) var mixPlaylists: [LocalMixPlaylist] = []
    public private(set) var singleVideos: [Video] = []

    private let storage: any KeyValueStorage

    public init(storage: any KeyValueStorage, migrateFromDefaults: UserDefaults? = nil) {
        self.storage = storage
        if let decoded = ListStorage.loadCodable(
            StoragePayload.self,
            forKey: Self.defaultsKey,
            from: storage,
            migrateFromDefaults: migrateFromDefaults
        ) {
            mixPlaylists = decoded.mixPlaylists
            singleVideos = decoded.singleVideos
        }
    }

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(storage: UserDefaultsKeyValueStorage(defaults: defaults))
    }

    // MARK: - Queries

    public func isSingleVideoFavorite(_ videoId: String) -> Bool {
        singleVideos.contains { $0.id == videoId }
    }

    public func isVideo(_ videoId: String, inMixPlaylist playlistId: String) -> Bool {
        mixPlaylists.first { $0.id == playlistId }?.videos.contains { $0.id == videoId } ?? false
    }

    /// True if the video is saved in the common single-video list or any favorite mix playlist.
    public func isFavorite(_ videoId: String) -> Bool {
        isSingleVideoFavorite(videoId) || mixPlaylists.contains { $0.videos.contains { $0.id == videoId } }
    }

    // MARK: - Common Single Video List (Type 2)

    public func addSingleVideo(_ video: Video) {
        guard !isSingleVideoFavorite(video.id) else { return }
        singleVideos.insert(Self.slimVideo(video), at: 0)
        persist()
    }

    public func removeSingleVideo(id videoId: String) {
        let countBefore = singleVideos.count
        singleVideos.removeAll { $0.id == videoId }
        if singleVideos.count != countBefore {
            persist()
        }
    }

    public func toggleSingleVideo(_ video: Video) {
        if isSingleVideoFavorite(video.id) {
            removeSingleVideo(id: video.id)
        } else {
            addSingleVideo(video)
        }
    }

    // MARK: - Favorite Mix Playlists (Type 1)

    @discardableResult
    public func createMixPlaylist(
        title: String,
        initialVideos: [Video] = [],
        now: Date = Date()
    ) -> LocalMixPlaylist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "Favorite Mix" : trimmed
        var seenIds = Set<String>()
        let slimmed = initialVideos.compactMap { video -> Video? in
            guard seenIds.insert(video.id).inserted else { return nil }
            return Self.slimVideo(video)
        }
        let playlist = LocalMixPlaylist(
            title: resolvedTitle,
            videos: slimmed,
            createdAt: now,
            updatedAt: now
        )
        mixPlaylists.insert(playlist, at: 0)
        persist()
        return playlist
    }

    public func addVideo(_ video: Video, toMixPlaylist playlistId: String, now: Date = Date()) {
        guard let idx = mixPlaylists.firstIndex(where: { $0.id == playlistId }) else { return }
        guard !mixPlaylists[idx].videos.contains(where: { $0.id == video.id }) else { return }
        mixPlaylists[idx].videos.append(Self.slimVideo(video))
        mixPlaylists[idx].updatedAt = now
        persist()
    }

    public func removeVideo(videoId: String, fromMixPlaylist playlistId: String, now: Date = Date()) {
        guard let idx = mixPlaylists.firstIndex(where: { $0.id == playlistId }) else { return }
        let countBefore = mixPlaylists[idx].videos.count
        mixPlaylists[idx].videos.removeAll { $0.id == videoId }
        if mixPlaylists[idx].videos.count != countBefore {
            mixPlaylists[idx].updatedAt = now
            persist()
        }
    }

    public func toggleVideo(_ video: Video, inMixPlaylist playlistId: String, now: Date = Date()) {
        if isVideo(video.id, inMixPlaylist: playlistId) {
            removeVideo(videoId: video.id, fromMixPlaylist: playlistId, now: now)
        } else {
            addVideo(video, toMixPlaylist: playlistId, now: now)
        }
    }

    public func renameMixPlaylist(id playlistId: String, title: String, now: Date = Date()) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = mixPlaylists.firstIndex(where: { $0.id == playlistId }) else { return }
        mixPlaylists[idx].title = trimmed
        mixPlaylists[idx].updatedAt = now
        persist()
    }

    public func deleteMixPlaylist(id playlistId: String) {
        let countBefore = mixPlaylists.count
        mixPlaylists.removeAll { $0.id == playlistId }
        if mixPlaylists.count != countBefore {
            persist()
        }
    }

    /// Removes `videoId` from both the common single-video list and all favorite mix playlists.
    public func removeAllFavorites(videoId: String, now: Date = Date()) {
        var changed = false
        let singleBefore = singleVideos.count
        singleVideos.removeAll { $0.id == videoId }
        if singleVideos.count != singleBefore { changed = true }

        for idx in mixPlaylists.indices {
            let countBefore = mixPlaylists[idx].videos.count
            mixPlaylists[idx].videos.removeAll { $0.id == videoId }
            if mixPlaylists[idx].videos.count != countBefore {
                mixPlaylists[idx].updatedAt = now
                changed = true
            }
        }

        if changed {
            persist()
        }
    }

    // MARK: - Helpers

    private static func slimVideo(_ video: Video) -> Video {
        Video(
            id: video.id,
            title: video.title,
            channelTitle: video.channelTitle,
            channelId: video.channelId,
            thumbnailURL: video.thumbnailURL,
            duration: video.duration,
            isLive: video.isLive,
            isShort: video.isShort
        )
    }

    private func persist() {
        let payload = StoragePayload(mixPlaylists: mixPlaylists, singleVideos: singleVideos)
        ListStorage.saveCodable(payload, forKey: Self.defaultsKey, to: storage)
    }
}
