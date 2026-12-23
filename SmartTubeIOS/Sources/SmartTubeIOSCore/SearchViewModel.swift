import Foundation
import Observation

// MARK: - SearchViewModel
//
// Mirrors the Android `SearchPresenter`.

@MainActor
@Observable
public final class SearchViewModel {

    public var query: String = ""
    public var filter: SearchFilter = .default
    public private(set) var results: [Video] = []
    public private(set) var channels: [Channel] = []
    public private(set) var suggestions: [String] = []
    public private(set) var history: [SearchHistoryEntry] = []
    public private(set) var isLoading: Bool = false
    public var error: Error?

    private let api: any InnerTubeAPIProtocol
    private let historyStore: SearchHistoryStore
    private var nextPageToken: String?
    private var searchTask: Task<Void, Never>?
    private var suggestTask: Task<Void, Never>?
    private var hideObserverTasks: [Task<Void, Never>] = []

    private static let recommendedTerms: [String] = [
        "trending videos", "music 2025", "cooking recipes", "travel vlog",
        "programming tutorial", "workout", "movie trailer", "lofi hip hop",
        "documentary", "gaming highlights",
    ]

    /// History entries that match the current query (case-insensitive). Returns
    /// the full history when the query is empty.
    public var filteredHistory: [SearchHistoryEntry] {
        guard !query.isEmpty else { return history }
        return history.filter { $0.query.localizedCaseInsensitiveContains(query) }
    }

    public init(api: any InnerTubeAPIProtocol = InnerTubeAPI(), historyStore: SearchHistoryStore = .shared) {
        self.api = api
        self.historyStore = historyStore
        suggestions = Self.recommendedTerms
        Task { await loadHistory() }
        observeFeedHideNotifications()
    }

    /// Call from `.task(id: query)` in the view to debounce live suggestions.
    /// When `q` is empty, restores the recommended terms immediately.
    public func updateSuggestions(for q: String) async {
        print("[Suggestions] updateSuggestions called, q='\(q)'")
        if q.isEmpty {
            print("[Suggestions] Empty query — restoring recommendedTerms")
            suggestions = Self.recommendedTerms
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else {
            print("[Suggestions] Task cancelled before fetch")
            return
        }
        fetchSuggestions(for: q)
    }

    public func search() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        results = []
        channels = []
        nextPageToken = nil
        searchTask?.cancel()
        searchTask = Task { await performSearch(query: trimmed, filter: filter) }
        Task { await recordSearch(trimmed) }
    }

    /// Resets the search query, results, channels, pagination, active filter, and suggestions.
    public func clearSearch() {
        query = ""
        filter = .default
        results = []
        channels = []
        nextPageToken = nil
        searchTask?.cancel()
        searchTask = nil
        suggestTask?.cancel()
        suggestTask = nil
        isLoading = false
        error = nil
        suggestions = Self.recommendedTerms
    }

    // MARK: - History management

    /// Loads history from the store into the published `history` property.
    public func loadHistory() async {
        history = await historyStore.all
    }

    /// Saves `query` to history and refreshes the in-memory list.
    private func recordSearch(_ query: String) async {
        await historyStore.add(query)
        history = await historyStore.all
    }

    /// Removes a single entry from history.
    public func removeHistoryEntry(_ query: String) {
        Task {
            await historyStore.remove(query)
            history = await historyStore.all
        }
    }

    /// Clears all history entries.
    public func clearHistory() {
        Task {
            await historyStore.clear()
            history = await historyStore.all
        }
    }

    /// Apply a new filter and re-run the current search immediately.
    public func applyFilter(_ newFilter: SearchFilter) {
        filter = newFilter
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        results = []
        channels = []
        nextPageToken = nil
        searchTask?.cancel()
        searchTask = Task { await performSearch(query: query, filter: filter) }
    }

    public func loadMore() {
        guard let token = nextPageToken, !isLoading else { return }
        searchTask = Task { await performSearch(query: query, continuationToken: token, filter: filter) }
    }

    private func performSearch(query: String, continuationToken: String? = nil, filter: SearchFilter = .default) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let searchResult = try await retryWithBackoff(label: "SearchVM") {
                try await api.searchResults(query: query, continuationToken: continuationToken, filter: filter)
            }
            if continuationToken == nil {
                channels = searchResult.channels
                results = searchResult.videos
            } else {
                let existingChannelIds = Set(channels.map(\.id))
                let newChannels = searchResult.channels.filter { !existingChannelIds.contains($0.id) }
                channels.append(contentsOf: newChannels)
                results.append(contentsOf: searchResult.videos)
            }
            nextPageToken = searchResult.nextPageToken
        } catch {
            if !Task.isCancelled { self.error = error }
        }
    }

    private func fetchSuggestions(for query: String) {
        print("[Suggestions] fetchSuggestions spawning task for q='\(query)'")
        suggestTask?.cancel()
        suggestTask = Task {
            do {
                let s = try await api.fetchSearchSuggestions(query: query)
                guard !Task.isCancelled else {
                    print("[Suggestions] Task cancelled after fetch")
                    return
                }
                let result = s.isEmpty ? Self.recommendedTerms : s
                print("[Suggestions] Setting \(result.count) suggestions")
                suggestions = result
            } catch {
                print("[Suggestions] fetchSearchSuggestions threw: \(error)")
                if !Task.isCancelled { suggestions = Self.recommendedTerms }
            }
        }
    }

    // MARK: - Feed hide handling

    private func observeFeedHideNotifications() {
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideVideoFromFeed) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.results.removeAll { $0.id == videoId }
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideChannelFromFeed) {
                    guard let self, let channelId = note.userInfo?["channelId"] as? String else { continue }
                    self.results.removeAll { $0.channelId == channelId }
                    self.channels.removeAll { $0.id == channelId }
                }
            })
    }
}

// MARK: - ChannelViewModel

@MainActor
@Observable
public final class ChannelViewModel {

    public private(set) var channel: Channel?
    /// Dynamic channel category tabs (Home, Videos, Live, Podcasts, Playlists, etc.), excluding Shorts.
    public private(set) var tabs: [ChannelTab] = []
    public private(set) var selectedTab: ChannelTab?
    /// Videos for the currently selected channel tab.
    public private(set) var videos: [Video] = []
    /// Shorts from the channel's Home tab. The Videos tab does not list Shorts, so they come
    /// from the Home shelf and are not paged.
    public private(set) var shorts: [Video] = []
    public private(set) var isLoading: Bool = false
    public var error: Error?

    private struct CachedChannel: Codable {
        let channel: Channel
        let tabs: [ChannelTab]
        let selectedTab: ChannelTab?
        let videos: [Video]
        let shorts: [Video]
        let nextPageToken: String?
        let savedAt: Date
    }

    private let api: any InnerTubeAPIProtocol
    private let feedCache: any KeyValueStorage
    private var nextPageToken: String?
    private var tabCache: [String: (videos: [Video], nextPageToken: String?)] = [:]
    private var hideObserverTasks: [Task<Void, Never>] = []

    private static let videosTabParams = "EgZ2aWRlb3PyBgQKAjoA"

    public init(
        api: any InnerTubeAPIProtocol = InnerTubeAPI(),
        feedCache: any KeyValueStorage = ListStorage.feedCache
    ) {
        self.api = api
        self.feedCache = feedCache
        observeFeedHideNotifications()
    }

    private static func cacheKey(for channelId: String) -> String {
        "channel:\(channelId)"
    }

    public func load(channelId: String) {
        Task { await loadAsync(channelId: channelId) }
    }

    func loadAsync(channelId: String) async {
        if channel == nil,
            let cached = ListStorage.loadCodable(
                CachedChannel.self,
                forKey: Self.cacheKey(for: channelId),
                from: feedCache,
                migrateFromDefaults: nil
            )
        {
            channel = cached.channel
            tabs = cached.tabs
            selectedTab = cached.selectedTab
            videos = cached.videos
            shorts = cached.shorts
            nextPageToken = cached.nextPageToken
        }
        isLoading = true
        defer { isLoading = false }
        tabCache = [:]
        do {
            let (ch, home) = try await api.fetchChannel(channelId: channelId)
            channel = ch
            let nonShortTabs = ch.tabs.filter { !$0.isShorts }
            tabs = nonShortTabs

            if let homeTab = nonShortTabs.first(where: { isHomeTab($0) }) {
                tabCache[homeTab.id] = (home.videos, nil)
            }

            // The Home tab's continuation tokens are per shelf and return no videos, so paging
            // them stopped the list after the first page (#138). Page the Videos tab instead,
            // and keep Home for the header and the Shorts shelf.
            let grid = try? await retryWithBackoff(label: "ChannelVM") {
                try await api.fetchChannelVideos(channelId: ch.id, continuationToken: nil)
            }
            if let grid, !grid.videos.isEmpty {
                videos = grid.videos
                nextPageToken = grid.nextPageToken
                if let videosTab = nonShortTabs.first(where: { isVideosTab($0) }) {
                    selectedTab = videosTab
                    tabCache[videosTab.id] = (grid.videos, grid.nextPageToken)
                } else {
                    selectedTab = nonShortTabs.first
                }
            } else {
                // No Videos tab (or the request failed): show what Home has, as before.
                videos = home.videos
                nextPageToken = home.nextPageToken
                selectedTab = nonShortTabs.first(where: { isHomeTab($0) }) ?? nonShortTabs.first
            }
            var seen = Set<String>()
            shorts = (home.videos + videos).filter { $0.isShort && seen.insert($0.id).inserted }
            ListStorage.saveCodable(
                CachedChannel(
                    channel: ch,
                    tabs: nonShortTabs,
                    selectedTab: selectedTab,
                    videos: videos,
                    shorts: shorts,
                    nextPageToken: nextPageToken,
                    savedAt: Date()
                ),
                forKey: Self.cacheKey(for: channelId),
                to: feedCache
            )
        } catch {
            if channel == nil {
                self.error = error
            }
        }
    }

    public func selectTab(_ tab: ChannelTab) {
        Task { await selectTabAsync(tab) }
    }

    func selectTabAsync(_ tab: ChannelTab) async {
        if selectedTab == tab, !videos.isEmpty || isLoading {
            return
        }
        if let current = selectedTab, !videos.isEmpty {
            tabCache[current.id] = (videos, nextPageToken)
        }
        selectedTab = tab
        if let cached = tabCache[tab.id] {
            videos = cached.videos
            nextPageToken = cached.nextPageToken
            return
        }
        guard let id = channel?.id else { return }
        videos = []
        nextPageToken = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let group = try await retryWithBackoff(label: "ChannelVM") {
                if isVideosTab(tab) {
                    return try await api.fetchChannelVideos(channelId: id, continuationToken: nil)
                } else {
                    return try await api.fetchChannelTab(channelId: id, params: tab.params, continuationToken: nil)
                }
            }
            tabCache[tab.id] = (group.videos, group.nextPageToken)
            if selectedTab == tab {
                videos = group.videos
                nextPageToken = group.nextPageToken
            }
        } catch {
            if selectedTab == tab {
                self.error = error
            }
        }
    }

    public func loadMore() {
        Task { await loadMoreAsync() }
    }

    func loadMoreAsync() async {
        guard let id = channel?.id, let token = nextPageToken, !isLoading else { return }
        let targetTab = selectedTab
        isLoading = true
        defer { isLoading = false }
        do {
            let group = try await retryWithBackoff(label: "ChannelVM") {
                if let targetTab, !isVideosTab(targetTab) {
                    return try await api.fetchChannelTab(
                        channelId: id, params: targetTab.params, continuationToken: token)
                } else {
                    return try await api.fetchChannelVideos(channelId: id, continuationToken: token)
                }
            }
            if selectedTab == targetTab {
                videos.append(contentsOf: group.videos)
                nextPageToken = group.nextPageToken
                if let targetTab {
                    tabCache[targetTab.id] = (videos, nextPageToken)
                }
            }
        } catch {
            self.error = error
        }
    }

    private func isVideosTab(_ tab: ChannelTab) -> Bool {
        tab.params == Self.videosTabParams || tab.title.caseInsensitiveCompare("Videos") == .orderedSame
    }

    private func isHomeTab(_ tab: ChannelTab) -> Bool {
        tab.isSelected || tab.title.caseInsensitiveCompare("Home") == .orderedSame
    }

    // MARK: - Feed hide handling

    private func observeFeedHideNotifications() {
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideVideoFromFeed) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.videos.removeAll { $0.id == videoId }
                    self.shorts.removeAll { $0.id == videoId }
                    for key in self.tabCache.keys {
                        self.tabCache[key]?.videos.removeAll { $0.id == videoId }
                    }
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideChannelFromFeed) {
                    guard let self, let channelId = note.userInfo?["channelId"] as? String else { continue }
                    self.videos.removeAll { $0.channelId == channelId }
                    self.shorts.removeAll { $0.channelId == channelId }
                    for key in self.tabCache.keys {
                        self.tabCache[key]?.videos.removeAll { $0.channelId == channelId }
                    }
                }
            })
    }
}
