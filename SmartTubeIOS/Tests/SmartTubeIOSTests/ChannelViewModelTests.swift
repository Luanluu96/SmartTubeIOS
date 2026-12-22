import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - ChannelViewModelTests
//
// Regression tests for GitHub issue #138: a channel's video list stopped after the first page
// (about 50 items). The Home tab's continuation tokens are per shelf and return no videos, so
// the list must page the Videos tab instead. Shorts are not in the Videos tab; they come from
// the Home shelf.

@Suite("ChannelViewModel pagination")
@MainActor
struct ChannelViewModelTests {

    private struct FetchFailure: Error {}

    private func video(_ id: String, isShort: Bool = false) -> Video {
        Video(id: id, title: "Video \(id)", channelTitle: "Channel", isShort: isShort)
    }

    private func loadedVM(
        home: [Video], homeToken: String? = "home_shelf_token", videosTab: VideoGroup,
        videosTabError: Error? = nil
    ) async -> (ChannelViewModel, MockInnerTubeAPI) {
        let mock = MockInnerTubeAPI()
        mock.channelResult = (
            Channel(id: "UCchannel", title: "Channel"),
            VideoGroup(title: "Home", videos: home, nextPageToken: homeToken)
        )
        mock.channelVideosResult = videosTab
        mock.channelVideosError = videosTabError
        let vm = ChannelViewModel(api: mock)
        await vm.loadAsync(channelId: "UCchannel")
        return (vm, mock)
    }

    @Test("load() takes the first page from the Videos tab, not the Home shelves")
    func firstPageComesFromVideosTab() async {
        let (vm, mock) = await loadedVM(
            home: [video("homeOnly1")],
            videosTab: VideoGroup(title: "V", videos: [video("grid1"), video("grid2")], nextPageToken: "grid_p2"))

        #expect(vm.videos.map(\.id) == ["grid1", "grid2"])
        #expect(
            mock.calls.map(\.method) == ["fetchChannel", "fetchChannelVideos"],
            "Home supplies the header, the Videos tab supplies the list")
        #expect(mock.calls.last?.args == ["UCchannel", "nil"])
    }

    @Test("loadMore() continues with the Videos tab token, never the Home token")
    func loadMoreUsesVideosTabToken() async {
        let (vm, mock) = await loadedVM(
            home: [video("homeOnly1")],
            videosTab: VideoGroup(title: "V", videos: [video("grid1")], nextPageToken: "grid_p2"))

        mock.channelVideosResult = VideoGroup(title: "V", videos: [video("grid2")], nextPageToken: "grid_p3")
        await vm.loadMoreAsync()

        #expect(vm.videos.map(\.id) == ["grid1", "grid2"])
        #expect(mock.calls.last?.args == ["UCchannel", "grid_p2"])

        mock.channelVideosResult = VideoGroup(title: "V", videos: [video("grid3")])
        await vm.loadMoreAsync()

        #expect(vm.videos.map(\.id) == ["grid1", "grid2", "grid3"])
        #expect(mock.calls.last?.args == ["UCchannel", "grid_p3"])
        #expect(
            !mock.calls.contains { $0.args.contains("home_shelf_token") },
            "The per-shelf Home token returns no videos and must not be sent")
    }

    @Test("Shorts from the Home shelf land in shorts, not in the paged video list")
    func shortsComeFromHome() async {
        let (vm, _) = await loadedVM(
            home: [video("homeShort1", isShort: true), video("homeVideo1")],
            videosTab: VideoGroup(title: "V", videos: [video("grid1")], nextPageToken: "grid_p2"))

        #expect(vm.shorts.map(\.id) == ["homeShort1"])
        #expect(vm.videos.map(\.id) == ["grid1"])
    }

    @Test("An empty Videos tab falls back to the Home videos")
    func emptyVideosTabFallsBackToHome() async {
        let (vm, _) = await loadedVM(
            home: [video("homeVideo1")], videosTab: VideoGroup(title: "V", videos: []))

        #expect(vm.videos.map(\.id) == ["homeVideo1"])
    }

    @Test("A failing Videos tab still shows the Home page and does not raise an error")
    func failingVideosTabFallsBackToHome() async {
        let (vm, _) = await loadedVM(
            home: [video("homeVideo1"), video("homeShort1", isShort: true)],
            videosTab: VideoGroup(title: "V", videos: []), videosTabError: FetchFailure())

        #expect(vm.videos.map(\.id) == ["homeVideo1", "homeShort1"])
        #expect(vm.shorts.map(\.id) == ["homeShort1"])
        #expect(vm.error == nil)
    }

    @Test("Dynamic channel tabs exclude Shorts and load/paginate selected category")
    func dynamicChannelTabsExcludeShortsAndLoadCategory() async {
        let homeTab = ChannelTab(title: "Home", params: "homeParams", isSelected: true)
        let videosTab = ChannelTab(title: "Videos", params: "EgZ2aWRlb3PyBgQKAjoA")
        let shortsTab = ChannelTab(title: "Shorts", params: "EgZzaG9ydHPyBgUKA5oBAA%3D%3D")
        let liveTab = ChannelTab(title: "Live", params: "liveParams")
        let playlistsTab = ChannelTab(title: "Playlists", params: "playlistsParams")

        let mock = MockInnerTubeAPI()
        mock.channelResult = (
            Channel(id: "UCchannel", title: "Channel", tabs: [homeTab, videosTab, shortsTab, liveTab, playlistsTab]),
            VideoGroup(title: "Home", videos: [video("home1")])
        )
        mock.channelVideosResult = VideoGroup(title: "Videos", videos: [video("vid1")])
        mock.channelTabResults["liveParams"] = VideoGroup(
            title: "Live", videos: [video("live1")], nextPageToken: "live_p2")

        let vm = ChannelViewModel(api: mock)
        await vm.loadAsync(channelId: "UCchannel")

        #expect(vm.tabs.map(\.title) == ["Home", "Videos", "Live", "Playlists"])
        #expect(vm.selectedTab == videosTab)
        #expect(vm.videos.map(\.id) == ["vid1"])

        await vm.selectTabAsync(liveTab)
        #expect(vm.selectedTab == liveTab)
        #expect(vm.videos.map(\.id) == ["live1"])

        mock.channelTabResults["liveParams"] = VideoGroup(title: "Live", videos: [video("live2")])
        await vm.loadMoreAsync()
        #expect(vm.videos.map(\.id) == ["live1", "live2"])
        #expect(mock.calls.last?.args == ["UCchannel", "liveParams", "live_p2"])

        // Switching back to Videos uses cached videos without re-fetching.
        let callCountBefore = mock.calls.count
        await vm.selectTabAsync(videosTab)
        #expect(vm.selectedTab == videosTab)
        #expect(vm.videos.map(\.id) == ["vid1"])
        #expect(mock.calls.count == callCountBefore)
    }
}
