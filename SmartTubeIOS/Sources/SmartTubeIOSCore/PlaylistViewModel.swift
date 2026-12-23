import Foundation
import Observation
import os

private let playlistLog = ViewModelLogger(category: "Playlist")

// MARK: - QueuedPlaylistLoader
//
// Seam that decouples PlaylistViewModel from CurrentQueueStore's concrete type.
// The default adapter (`CurrentQueuePlaylistLoader`) delegates to the store;
// tests inject a mock that returns controlled video arrays.

public protocol QueuedPlaylistLoader: Sendable {
    /// Returns the current play-queue videos tagged with playlist metadata,
    /// or `nil` if the given playlist ID is not the play queue.
    func loadQueuedVideos(for playlistId: String) async -> [Video]?
}

public struct CurrentQueuePlaylistLoader: QueuedPlaylistLoader {
    public init() {}
    public func loadQueuedVideos(for playlistId: String) async -> [Video]? {
        guard playlistId == CurrentQueueStore.playlistID else { return nil }
        let videos = await CurrentQueueStore.shared.videos
        return videos.enumerated().map { index, v in
            var copy = v
            copy.playlistId = CurrentQueueStore.playlistID
            copy.playlistIndex = index
            return copy
        }
    }
}

// MARK: - PlaylistViewModel
//
// Fetches and paginates the videos inside a single playlist.
// Mirrors the Android `PlaylistPresenter`.

@MainActor
@Observable
public final class PlaylistViewModel {
    public private(set) var videos: [Video] = []
    public private(set) var isLoading = false
    public var error: Error?

    private struct CachedPlaylist: Codable {
        let videos: [Video]
        let nextPageToken: String?
        let savedAt: Date
    }

    private var playlistId: String = ""
    private var nextPageToken: String?
    private var fetchTask: Task<Void, Never>?
    private let api: any InnerTubeAPIProtocol
    private let queueLoader: any QueuedPlaylistLoader
    private let feedCache: any KeyValueStorage
    private var hideObserverTasks: [Task<Void, Never>] = []

    public init(
        api: any InnerTubeAPIProtocol = InnerTubeAPI(),
        queueLoader: any QueuedPlaylistLoader = CurrentQueuePlaylistLoader(),
        feedCache: any KeyValueStorage = ListStorage.feedCache
    ) {
        self.api = api
        self.queueLoader = queueLoader
        self.feedCache = feedCache
        observeFeedHideNotifications()
    }

    private static func cacheKey(for playlistId: String) -> String {
        "playlist:\(playlistId)"
    }

    public func load(playlistId: String, refresh: Bool = false) {
        // ── Queue short-circuit ────────────────────────────────────────────────
        // Delegates to `queueLoader` so this ViewModel is not coupled to
        // CurrentQueueStore's concrete type or magic playlist ID.
        fetchTask?.cancel()
        fetchTask = Task {
            if let queuedVideos = await self.queueLoader.loadQueuedVideos(for: playlistId) {
                self.videos = queuedVideos
                return
            }
            // ── Existing API path ──────────────────────────────────────────────────
            // If the same playlist is already loaded and no refresh was requested,
            // do nothing — this preserves scroll position when navigating back.
            if !refresh && self.playlistId == playlistId && !self.videos.isEmpty {
                return
            }
            let isNewPlaylist = self.playlistId != playlistId
            if refresh || isNewPlaylist {
                self.playlistId = playlistId
                self.videos = []
                self.nextPageToken = nil
                if !refresh,
                    let cached = ListStorage.loadCodable(
                        CachedPlaylist.self,
                        forKey: Self.cacheKey(for: playlistId),
                        from: feedCache,
                        migrateFromDefaults: nil
                    )
                {
                    self.videos = cached.videos
                    self.nextPageToken = cached.nextPageToken
                }
            }
            await self.fetch(isBackgroundRefresh: !self.videos.isEmpty && isNewPlaylist)
        }
    }

    public func loadMoreIfNeeded(lastVideo: Video) {
        guard let last = videos.last, last.id == lastVideo.id,
            nextPageToken != nil, !isLoading
        else { return }
        fetchTask = Task { await fetch(isBackgroundRefresh: false) }
    }

    private func fetch(isBackgroundRefresh: Bool) async {
        isLoading = true
        defer { isLoading = false }
        let pageToken = isBackgroundRefresh ? nil : self.nextPageToken
        playlistLog.notice("fetchPlaylistVideos id=\(self.playlistId) page=\(pageToken ?? "first")")
        do {
            let group = try await retryWithBackoff(label: "PlaylistVM") {
                try await api.fetchPlaylistVideos(playlistId: self.playlistId, continuationToken: pageToken)
            }
            if !Task.isCancelled {
                // Tag each video with the playlistId and its position so the player
                // can navigate next/prev in the correct order. The offset accounts for
                // previously-loaded pages so indices are monotonically increasing.
                let offset = isBackgroundRefresh ? 0 : videos.count
                let tagged = group.videos.enumerated().map { (idx, v) -> Video in
                    var copy = v
                    copy.playlistId = playlistId
                    copy.playlistIndex = offset + idx
                    return copy
                }
                if isBackgroundRefresh {
                    videos = tagged
                } else {
                    videos.append(contentsOf: tagged)
                }
                nextPageToken = group.nextPageToken
                ListStorage.saveCodable(
                    CachedPlaylist(videos: videos, nextPageToken: nextPageToken, savedAt: Date()),
                    forKey: Self.cacheKey(for: playlistId),
                    to: feedCache
                )
                playlistLog.notice("fetchPlaylistVideos → \(tagged.count) videos (total \(self.videos.count))")
            }
        } catch {
            if !Task.isCancelled {
                playlistLog.error("fetchPlaylistVideos error: \(String(describing: error))")
                if videos.isEmpty {
                    self.error = error
                }
            }
        }
    }

    // MARK: - Feed hide handling

    private func observeFeedHideNotifications() {
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideVideoFromFeed) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.videos.removeAll { $0.id == videoId }
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                // #157: a video removed from Watch Later leaves the open Watch Later playlist.
                for await note in NotificationCenter.default.notifications(named: .watchLaterDidChange) {
                    guard let self, self.playlistId == "WL", note.userInfo?["added"] as? Bool == false,
                        let videoId = note.userInfo?["videoId"] as? String
                    else { continue }
                    self.videos.removeAll { $0.id == videoId }
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideChannelFromFeed) {
                    guard let self, let channelId = note.userInfo?["channelId"] as? String else { continue }
                    self.videos.removeAll { $0.channelId == channelId }
                }
            })
    }
}
