import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - LocalFavoritePlaylistStoreTests

@MainActor
@Suite("LocalFavoritePlaylistStore")
struct LocalFavoritePlaylistStoreTests {

    private func makeStore() -> (LocalFavoritePlaylistStore, UserDefaults, String) {
        let suite = "LocalFavoritePlaylistStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (LocalFavoritePlaylistStore(defaults: defaults), defaults, suite)
    }

    private func video(_ id: String) -> Video {
        Video(id: id, title: "Title \(id)", channelTitle: "Channel \(id)", channelId: "UC-\(id)")
    }

    @Test("single video common list add, toggle, remove, and persistence")
    func singleVideoLifecycle() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let v1 = video("v1")
        let v2 = video("v2")

        store.addSingleVideo(v1)
        store.addSingleVideo(v1)  // no duplicate
        store.addSingleVideo(v2)
        #expect(store.singleVideos.map(\.id) == ["v2", "v1"])
        #expect(store.isSingleVideoFavorite("v1"))
        #expect(store.isFavorite("v1"))

        let reloaded = LocalFavoritePlaylistStore(defaults: defaults)
        #expect(reloaded.singleVideos.map(\.id) == ["v2", "v1"])

        reloaded.toggleSingleVideo(v1)
        #expect(!reloaded.isSingleVideoFavorite("v1"))
        #expect(reloaded.singleVideos.map(\.id) == ["v2"])
    }

    @Test("mix playlist create, add/remove video, rename, delete, and persistence")
    func mixPlaylistLifecycle() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let v1 = video("v1")
        let v2 = video("v2")

        let mix = store.createMixPlaylist(title: "Chill Mix", initialVideos: [v1, v1])
        #expect(mix.title == "Chill Mix")
        #expect(mix.videos.map(\.id) == ["v1"])
        #expect(store.isVideo("v1", inMixPlaylist: mix.id))
        #expect(store.isFavorite("v1"))
        #expect(!store.isSingleVideoFavorite("v1"))

        store.addVideo(v2, toMixPlaylist: mix.id)
        store.renameMixPlaylist(id: mix.id, title: "Evening Mix")

        let reloaded = LocalFavoritePlaylistStore(defaults: defaults)
        #expect(reloaded.mixPlaylists.count == 1)
        #expect(reloaded.mixPlaylists[0].title == "Evening Mix")
        #expect(reloaded.mixPlaylists[0].videos.map(\.id) == ["v1", "v2"])

        reloaded.removeVideo(videoId: "v1", fromMixPlaylist: mix.id)
        #expect(!reloaded.isFavorite("v1"))
        #expect(reloaded.mixPlaylists[0].videos.map(\.id) == ["v2"])

        reloaded.deleteMixPlaylist(id: mix.id)
        #expect(reloaded.mixPlaylists.isEmpty)
        #expect(!reloaded.isFavorite("v2"))
    }

    @Test("removeAllFavorites removes video from both single list and mix playlists")
    func removeAllFavoritesClearsBoth() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let v1 = video("v1")
        let v2 = video("v2")
        store.addSingleVideo(v1)
        store.addSingleVideo(v2)
        let mix = store.createMixPlaylist(title: "Mix", initialVideos: [v1, v2])

        store.removeAllFavorites(videoId: "v1")
        #expect(!store.isFavorite("v1"))
        #expect(!store.isSingleVideoFavorite("v1"))
        #expect(!store.isVideo("v1", inMixPlaylist: mix.id))
        #expect(store.isFavorite("v2"))
    }
}
