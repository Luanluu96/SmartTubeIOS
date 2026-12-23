import Foundation
import MMKV
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

// MARK: - MMKVListStorageTests

@Suite("MMKVListStorage", .serialized)
struct MMKVListStorageTests {

    private func makeTempMMKV(name: String) -> MMKVKeyValueStorage {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mmkv-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        MMKV.initialize(rootDir: dir.path, logLevel: .none)
        return MMKVKeyValueStorage(mmapID: name)!
    }

    @Test("MMKVKeyValueStorage roundtrips, removes, and clears data")
    func mmkvRoundtripAndClear() throws {
        let storage = makeTempMMKV(name: "test.mmkv.\(UUID().uuidString)")
        let payload = Data("hello-mmkv".utf8)
        storage.set(payload, forKey: "key1")
        #expect(storage.data(forKey: "key1") == payload)

        storage.removeValue(forKey: "key1")
        #expect(storage.data(forKey: "key1") == nil)

        storage.set(payload, forKey: "key2")
        storage.removeAll()
        #expect(storage.data(forKey: "key2") == nil)
    }

    @Test("ListStorage.loadCodable migrates legacy UserDefaults data once")
    func legacyMigration() throws {
        let suite = "test-migrate-\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        let expected = [Video(id: "v1", title: "Legacy Video", channelTitle: "Ch")]
        let encoded = try JSONEncoder().encode(expected)
        ud.set(encoded, forKey: "legacy_list")

        let target = InMemoryKeyValueStorage()
        let loaded = ListStorage.loadCodable(
            [Video].self,
            forKey: "legacy_list",
            from: target,
            migrateFromDefaults: ud
        )
        #expect(loaded?.map(\.id) == ["v1"])
        #expect(target.data(forKey: "legacy_list") != nil)
    }

    @Test("CurrentQueueStore persists list across instances backed by KeyValueStorage")
    func currentQueueStorePersistence() async {
        let storage = InMemoryKeyValueStorage()
        let store1 = CurrentQueueStore(storage: storage)
        await store1.append(Video(id: "q1", title: "Queued 1", channelTitle: "Ch"))
        await store1.append(Video(id: "q2", title: "Queued 2", channelTitle: "Ch"))

        let store2 = CurrentQueueStore(storage: storage)
        let videos = await store2.videos
        #expect(videos.map(\.id) == ["q1", "q2"])
    }

    @Test("LocalSubscriptionFeedCache persists and restores videos from KeyValueStorage")
    func localSubscriptionFeedCacheDiskRoundtrip() async {
        let storage = InMemoryKeyValueStorage()
        let cache1 = LocalSubscriptionFeedCache(storage: storage)
        let videos = [Video(id: "s1", title: "Sub Video", channelTitle: "Ch")]
        await cache1.store(videos: videos, for: "UC123")

        let cache2 = LocalSubscriptionFeedCache(storage: storage)
        let restored = await cache2.videos(for: "UC123")
        #expect(restored?.map(\.id) == ["s1"])

        await cache2.invalidate(channelId: "UC123")
        let cache3 = LocalSubscriptionFeedCache(storage: storage)
        #expect(await cache3.videos(for: "UC123") == nil)
    }

    @Test("HomeViewModel restores cached feed immediately and refreshes in background")
    @MainActor
    func homeViewModelStaleWhileRevalidate() async throws {
        let storage = InMemoryKeyValueStorage()
        let api1 = MockInnerTubeAPI()
        api1.homeRowsResult = [
            VideoGroup(title: "Rec", videos: [Video(id: "h1", title: "Cached Home", channelTitle: "Ch")])
        ]
        api1.subscriptionsResult = VideoGroup(
            title: "Subs",
            videos: [Video(id: "s1", title: "Cached Sub", channelTitle: "Ch")]
        )

        let vm1 = HomeViewModel(api: api1, feedCache: storage)
        vm1.load()
        for _ in 0..<50 {
            if !vm1.isRefreshing { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(vm1.mergedVideos.map(\.id).contains("h1"))
        vm1.cancel()

        // New VM with same storage restores cached videos synchronously on init
        let api2 = MockInnerTubeAPI()
        let vm2 = HomeViewModel(api: api2, feedCache: storage)
        #expect(vm2.mergedVideos.map(\.id).contains("h1"))
        #expect(vm2.mergedVideos.map(\.id).contains("s1"))
        vm2.cancel()
    }

    @Test("BrowseViewModel restores cached section and clears feed cache on sign-out")
    @MainActor
    func browseViewModelCacheAndSignOut() async throws {
        let storage = InMemoryKeyValueStorage()
        let api = MockInnerTubeAPI()
        api.recommendedResult = VideoGroup(
            title: "Recommended",
            videos: [Video(id: "r1", title: "Rec 1", channelTitle: "Ch")]
        )

        let recSection = BrowseSection(type: .recommended)
        let vm1 = BrowseViewModel(api: api, initialSection: recSection, feedCache: storage)
        vm1.loadContent(for: recSection, refresh: true, source: "test")
        for _ in 0..<50 {
            if !vm1.isLoading && !vm1.videoGroups.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(vm1.videoGroups.first?.videos.map(\.id) == ["r1"])

        // Second VM restores immediately from cache
        let vm2 = BrowseViewModel(api: api, initialSection: recSection, feedCache: storage)
        #expect(vm2.videoGroups.first?.videos.map(\.id) == ["r1"])

        // Sign-out clears feed cache
        await vm2.updateAuthToken("tok")
        await vm2.updateAuthToken(nil)
        let vm3 = BrowseViewModel(api: api, initialSection: recSection, feedCache: storage)
        #expect(vm3.videoGroups.isEmpty)
    }

    @Test("PlaylistViewModel restores cached playlist immediately")
    @MainActor
    func playlistViewModelCache() async throws {
        let storage = InMemoryKeyValueStorage()
        let api = MockInnerTubeAPI()
        api.playlistVideosResult = VideoGroup(
            title: "PL",
            videos: [Video(id: "p1", title: "PL Video", channelTitle: "Ch")]
        )

        let vm1 = PlaylistViewModel(api: api, feedCache: storage)
        vm1.load(playlistId: "PL_TEST")
        for _ in 0..<50 {
            if !vm1.isLoading && !vm1.videos.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(vm1.videos.map(\.id) == ["p1"])

        let vm2 = PlaylistViewModel(api: api, feedCache: storage)
        vm2.load(playlistId: "PL_TEST")
        for _ in 0..<20 {
            if !vm2.videos.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(vm2.videos.map(\.id) == ["p1"])
    }
}
