import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

@Suite("OfflineDownloadStore")
@MainActor
struct OfflineDownloadStoreTests {

    private func makeIsolatedStore() -> (store: OfflineDownloadStore, storage: UserDefaultsKeyValueStorage, dir: URL) {
        let suiteName = "OfflineDownloadStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let storage = UserDefaultsKeyValueStorage(defaults: defaults)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineDL-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = OfflineDownloadStore(storage: storage, downloadsDirectory: dir)
        return (store, storage, dir)
    }

    @Test("Add, persist, and remove MP3 and MP4 items with download links")
    func addPersistAndRemove() throws {
        let (store, storage, dir) = makeIsolatedStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp3Dest = store.makeDestinationURL(videoId: "vid123", mediaType: .mp3, qualityLabel: "128 kbps")
        try Data("mp3-bytes".utf8).write(to: mp3Dest)

        let mp4Dest = store.makeDestinationURL(videoId: "vid123", mediaType: .mp4, qualityLabel: "720p")
        try Data("mp4-bytes".utf8).write(to: mp4Dest)

        let mp3Item = OfflineDownloadItem(
            videoId: "vid123",
            title: "Test Video",
            channelTitle: "Test Channel",
            thumbnailURL: URL(string: "https://i.ytimg.com/vi/vid123/hqdefault.jpg"),
            duration: 185,
            mediaType: .mp3,
            qualityLabel: "128 kbps",
            downloadLink: "https://cdn.example.com/audio.m4a",
            localFileName: mp3Dest.lastPathComponent,
            fileSizeBytes: 9
        )
        let mp4Item = OfflineDownloadItem(
            videoId: "vid123",
            title: "Test Video",
            channelTitle: "Test Channel",
            thumbnailURL: URL(string: "https://i.ytimg.com/vi/vid123/hqdefault.jpg"),
            duration: 185,
            mediaType: .mp4,
            qualityLabel: "720p",
            downloadLink: "https://cdn.example.com/video.mp4",
            localFileName: mp4Dest.lastPathComponent,
            fileSizeBytes: 9
        )

        store.add(mp3Item)
        store.add(mp4Item)
        #expect(store.entries.count == 2)

        // Reload from storage to verify persistence of title, thumbnail, and downloadLink
        let reloaded = OfflineDownloadStore(storage: storage, downloadsDirectory: dir)
        #expect(reloaded.entries.count == 2)
        #expect(
            reloaded.entries.contains { $0.mediaType == .mp3 && $0.downloadLink == "https://cdn.example.com/audio.m4a" }
        )
        #expect(reloaded.entries.contains { $0.mediaType == .mp4 && $0.qualityLabel == "720p" })

        reloaded.remove(id: mp3Item.id)
        #expect(reloaded.entries.count == 1)
        #expect(!FileManager.default.fileExists(atPath: mp3Dest.path))
    }

    @Test("Extract MP3 and MP4 quality options from PlayerInfo formats")
    func extractOptionsFromPlayerInfo() {
        let video = Video(id: "abc123", title: "Sample", channelTitle: "Chan")
        let formats: [VideoFormat] = [
            VideoFormat(
                label: "360p",
                width: 640,
                height: 360,
                fps: 30,
                mimeType: "video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"",
                url: URL(string: "https://cdn.example.com/360p.mp4"),
                bitrate: 500_000
            ),
            VideoFormat(
                label: "1080p",
                width: 1920,
                height: 1080,
                fps: 30,
                mimeType: "video/mp4; codecs=\"avc1.640028\"",
                url: URL(string: "https://cdn.example.com/1080p.mp4"),
                bitrate: 2_500_000
            ),
            VideoFormat(
                label: "medium",
                width: 0,
                height: 0,
                fps: 0,
                mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                url: URL(string: "https://cdn.example.com/audio128.m4a"),
                bitrate: 128_000
            ),
        ]
        let info = PlayerInfo(
            video: video,
            formats: formats,
            hlsURL: nil,
            dashURL: nil,
            captionTracks: [],
            trackingURLs: nil,
            endCards: []
        )

        let extracted = OfflineDownloadService.extractOptions(
            from: info,
            userAgent: InnerTubeClients.Android.userAgent
        )
        #expect(extracted.audio.count == 1)
        #expect(extracted.audio.first?.mediaType == .mp3)
        #expect(extracted.audio.first?.qualityLabel == "128 kbps")

        #expect(extracted.video.count == 2)
        #expect(extracted.video.first?.qualityLabel == "1080p")
        #expect(extracted.video.first?.isMuxed == false)
        #expect(extracted.video.last?.qualityLabel == "360p")
        #expect(extracted.video.last?.isMuxed == true)
    }
}
