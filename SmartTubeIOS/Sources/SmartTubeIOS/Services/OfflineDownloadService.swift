import AVFoundation
import Foundation
import Observation
import SmartTubeIOSCore
import os

private let offlineDownloadLog = Logger(subsystem: appSubsystem, category: "OfflineDownload")

// MARK: - OfflineDownloadOption

/// A selectable MP3 (audio) or MP4 (video) quality option for downloading a video.
public struct OfflineDownloadOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let mediaType: OfflineMediaType
    public let qualityLabel: String
    public let detailLabel: String
    public let primaryURL: URL
    public let audioURL: URL?
    public let isMuxed: Bool
    public let userAgent: String
    public let bitrate: Int
    public let height: Int
    public let formatId: String?
    public let audioFormatId: String?

    public init(
        id: String,
        mediaType: OfflineMediaType,
        qualityLabel: String,
        detailLabel: String,
        primaryURL: URL,
        audioURL: URL? = nil,
        isMuxed: Bool,
        userAgent: String,
        bitrate: Int,
        height: Int,
        formatId: String? = nil,
        audioFormatId: String? = nil
    ) {
        self.id = id
        self.mediaType = mediaType
        self.qualityLabel = qualityLabel
        self.detailLabel = detailLabel
        self.primaryURL = primaryURL
        self.audioURL = audioURL
        self.isMuxed = isMuxed
        self.userAgent = userAgent
        self.bitrate = bitrate
        self.height = height
        self.formatId = formatId
        self.audioFormatId = audioFormatId
    }
}

// MARK: - OfflineDownloadService

/// Fetches MP3/MP4 quality options from InnerTube, downloads & merges streams,
/// and persists completed items (with their download links) in `OfflineDownloadStore` (MMKV).
@MainActor
@Observable
public final class OfflineDownloadService {

    public enum DownloadState: Equatable {
        case idle
        case downloading(optionId: String, progress: Double)
        case merging(optionId: String)
        case completed(itemId: String)
        case failed(String)

        public var isActive: Bool {
            switch self {
            case .downloading, .merging: return true
            default: return false
            }
        }
    }

    public private(set) var state: DownloadState = .idle
    public private(set) var isLoadingOptions = false
    public private(set) var optionsError: String?
    public private(set) var audioOptions: [OfflineDownloadOption] = []
    public private(set) var videoOptions: [OfflineDownloadOption] = []

    private let api: InnerTubeAPI
    private var downloadTask: Task<Void, Never>?

    private static let cdnSession = URLSession(configuration: .default)

    public init(api: InnerTubeAPI = InnerTubeAPI()) {
        self.api = api
    }

    // MARK: - Fetch Options

    public func loadOptions(for videoId: String) async {
        guard !isLoadingOptions else { return }
        isLoadingOptions = true
        optionsError = nil
        audioOptions = []
        videoOptions = []
        defer { isLoadingOptions = false }

        var collectedAudio: [OfflineDownloadOption] = []
        var collectedVideo: [OfflineDownloadOption] = []

        #if !os(tvOS)
        if let ytDlpOptions = await YtDlpPythonExtractor.fetchOptions(videoId: videoId) {
            collectedAudio = ytDlpOptions.audio
            collectedVideo = ytDlpOptions.video
        }
        #endif

        let api = self.api
        let candidates: [(String, () async throws -> PlayerInfo)] = [
            (InnerTubeClients.Web.userAgent, { try await api.fetchPlayerInfoWebAuthenticated(videoId: videoId) }),
            (InnerTubeClients.iOS.userAgent, { try await api.fetchPlayerInfoiOSAuthenticated(videoId: videoId) }),
            (InnerTubeClients.AndroidVR.userAgent, { try await api.fetchPlayerInfoAndroidVR(videoId: videoId) }),
            (InnerTubeClients.VisionOS.userAgent, { try await api.fetchPlayerInfoVisionOS(videoId: videoId) }),
            (InnerTubeClients.Android.userAgent, { try await api.fetchPlayerInfoAndroid(videoId: videoId) }),
            (InnerTubeClients.Web.userAgent, { try await api.fetchPlayerInfoForDownload(videoId: videoId) }),
            (InnerTubeClients.MWEB.userAgent, { try await api.fetchPlayerInfoMWEB(videoId: videoId) }),
            (InnerTubeClients.Web.userAgent, { try await api.fetchPlayerInfoWebCreator(videoId: videoId) }),
            (InnerTubeClients.iOS.userAgent, { try await api.fetchPlayerInfo(videoId: videoId) }),
        ]

        for (userAgent, fetch) in candidates {
            guard collectedAudio.isEmpty || collectedVideo.isEmpty else { break }
            guard let info = try? await fetch() else { continue }
            let parsed = Self.extractOptions(from: info, userAgent: userAgent)
            if collectedAudio.isEmpty {
                collectedAudio.append(contentsOf: parsed.audio)
            }
            if collectedVideo.isEmpty {
                collectedVideo.append(contentsOf: parsed.video)
            }
        }

        #if !os(tvOS)
        if collectedAudio.isEmpty || collectedVideo.isEmpty,
            let botGuardInfo = await fetchWithBotGuardPoToken(videoId: videoId)
        {
            let parsed = Self.extractOptions(from: botGuardInfo, userAgent: InnerTubeClients.Web.userAgent)
            if collectedAudio.isEmpty {
                collectedAudio.append(contentsOf: parsed.audio)
            }
            if collectedVideo.isEmpty {
                collectedVideo.append(contentsOf: parsed.video)
            }
        }
        #endif

        audioOptions = collectedAudio
        videoOptions = collectedVideo

        if audioOptions.isEmpty && videoOptions.isEmpty {
            optionsError = "No downloadable MP3 or MP4 streams are available for this video."
        }
    }

    #if !os(tvOS)
    private func fetchWithBotGuardPoToken(videoId: String) async -> PlayerInfo? {
        if !BotGuardWebViewRunner.shared.isReady {
            await BotGuardWebViewRunner.shared.prepare(for: videoId)
        }
        guard BotGuardWebViewRunner.shared.isReady else { return nil }
        let webVD = BotGuardWebViewRunner.shared.webVisitorData
        let apiVD = await api.currentVisitorData() ?? ""
        let identifier = webVD.isEmpty ? apiVD : webVD
        guard let mintedToken = await BotGuardWebViewRunner.shared.mintToken(identifier: identifier) else {
            return nil
        }
        await api.storeExternalPoToken(mintedToken, for: videoId)
        return try? await api.fetchPlayerInfoWebWithPoToken(
            videoId: videoId,
            visitorData: webVD.isEmpty ? nil : webVD
        )
    }
    #endif

    // MARK: - Download

    public func download(video: Video, option: OfflineDownloadOption) {
        guard !state.isActive else { return }
        state = .downloading(optionId: option.id, progress: 0)
        downloadTask = Task {
            await performDownload(video: video, option: option)
        }
    }

    public func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
        state = .idle
    }

    public func resetState() {
        if !state.isActive {
            state = .idle
        }
    }

    // MARK: - Option Extraction

    nonisolated static func extractOptions(
        from info: PlayerInfo,
        userAgent: String
    ) -> (audio: [OfflineDownloadOption], video: [OfflineDownloadOption]) {
        // 1. Audio options (MP3 / M4A)
        let audioFormats = info.formats.filter {
            $0.mimeType.hasPrefix("audio/mp4") && $0.url != nil
        }.sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }

        var seenBitrates = Set<Int>()
        var audioOptions: [OfflineDownloadOption] = []
        for fmt in audioFormats {
            guard let url = fmt.url else { continue }
            let kbps = max(1, (fmt.bitrate ?? 128_000) / 1000)
            let bucket = (kbps / 16) * 16
            guard seenBitrates.insert(bucket).inserted else { continue }
            let qualityLabel = "\(kbps) kbps"
            let tier: String
            if kbps >= 120 {
                tier = "High • \(kbps) kbps"
            } else if kbps >= 64 {
                tier = "Medium • \(kbps) kbps"
            } else {
                tier = "Low • \(kbps) kbps"
            }
            audioOptions.append(
                OfflineDownloadOption(
                    id: "mp3-\(kbps)",
                    mediaType: .mp3,
                    qualityLabel: qualityLabel,
                    detailLabel: tier,
                    primaryURL: url,
                    audioURL: nil,
                    isMuxed: true,
                    userAgent: userAgent,
                    bitrate: fmt.bitrate ?? 0,
                    height: 0
                )
            )
        }

        // 2. Video options (MP4)
        let bestAudioURL = audioFormats.first?.url

        let muxedFormats = info.formats.filter {
            $0.mimeType.hasPrefix("video/mp4") && $0.mimeType.contains(", ") && $0.url != nil && $0.height > 0
        }
        let adaptiveVideos = info.formats.filter {
            $0.mimeType.hasPrefix("video/mp4") && !$0.mimeType.contains(", ") && $0.url != nil && $0.height > 0
        }

        // Group by height: prefer muxed at same height, otherwise adaptive video + best audio.
        var byHeight: [Int: OfflineDownloadOption] = [:]

        for fmt in muxedFormats.sorted(by: { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }) {
            guard let url = fmt.url, byHeight[fmt.height] == nil else { continue }
            let qLabel = fmt.qualityLabel
            let codec = fmt.codecShortLabel.isEmpty ? "MP4" : fmt.codecShortLabel
            byHeight[fmt.height] = OfflineDownloadOption(
                id: "mp4-\(fmt.height)",
                mediaType: .mp4,
                qualityLabel: qLabel,
                detailLabel: "\(codec) • Direct",
                primaryURL: url,
                audioURL: nil,
                isMuxed: true,
                userAgent: userAgent,
                bitrate: fmt.bitrate ?? 0,
                height: fmt.height
            )
        }

        if let audioURL = bestAudioURL {
            // Prefer H.264 (avc1) over VP9/AV1 for universal AVPlayer/AVAssetWriter compatibility.
            let sortedAdaptive = adaptiveVideos.sorted { lhs, rhs in
                let lhsH264 = lhs.mimeType.contains("avc1")
                let rhsH264 = rhs.mimeType.contains("avc1")
                if lhsH264 != rhsH264 { return lhsH264 }
                return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
            }
            for fmt in sortedAdaptive {
                guard let url = fmt.url, byHeight[fmt.height] == nil else { continue }
                let qLabel = fmt.qualityLabel
                let codec = fmt.codecShortLabel.isEmpty ? "MP4" : fmt.codecShortLabel
                byHeight[fmt.height] = OfflineDownloadOption(
                    id: "mp4-\(fmt.height)",
                    mediaType: .mp4,
                    qualityLabel: qLabel,
                    detailLabel: "\(codec) • HD",
                    primaryURL: url,
                    audioURL: audioURL,
                    isMuxed: false,
                    userAgent: userAgent,
                    bitrate: fmt.bitrate ?? 0,
                    height: fmt.height
                )
            }
        }

        let videoOptions = byHeight.values.sorted { $0.height > $1.height }
        return (audioOptions, videoOptions)
    }

    // MARK: - Download Execution

    private func performDownload(video: Video, option: OfflineDownloadOption) async {
        do {
            let destURL = OfflineDownloadStore.shared.makeDestinationURL(
                videoId: video.id,
                mediaType: option.mediaType,
                qualityLabel: option.qualityLabel
            )

            let usedOption: OfflineDownloadOption
            do {
                try await downloadOptionToDestination(videoId: video.id, option: option, destURL: destURL)
                usedOption = option
            } catch {
                offlineDownloadLog.notice(
                    "[offline] primary option failed (\(error.localizedDescription)), trying fallback clients")
                guard
                    let fallback = await downloadWithFallbackClients(
                        video: video, preferredOption: option, destURL: destURL)
                else {
                    throw error
                }
                usedOption = fallback
            }

            let fileSize =
                (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
            guard fileSize > 0 else {
                try? FileManager.default.removeItem(at: destURL)
                state = .failed("Downloaded file was empty. Please try another quality.")
                return
            }

            let item = OfflineDownloadItem(
                videoId: video.id,
                title: video.title,
                channelTitle: video.channelTitle,
                thumbnailURL: video.thumbnailURL,
                duration: video.duration ?? 0,
                mediaType: usedOption.mediaType,
                qualityLabel: usedOption.qualityLabel,
                downloadLink: usedOption.primaryURL.absoluteString,
                localFileName: destURL.lastPathComponent,
                fileSizeBytes: fileSize,
                downloadedAt: Date()
            )
            OfflineDownloadStore.shared.add(item)
            offlineDownloadLog.notice(
                "[offline] ✅ saved \(usedOption.mediaType.rawValue) (\(usedOption.qualityLabel)) for \(video.id) bytes=\(fileSize)"
            )
            state = .completed(itemId: item.id)
        } catch is CancellationError {
            state = .idle
        } catch {
            offlineDownloadLog.error("[offline] ❌ download failed: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
        }
    }

    private func downloadOptionToDestination(
        videoId: String,
        option: OfflineDownloadOption,
        destURL: URL
    ) async throws {
        #if !os(tvOS)
        if option.formatId != nil {
            state = .downloading(optionId: option.id, progress: 0.25)
            if await YtDlpPythonExtractor.download(
                videoId: videoId,
                option: option,
                destinationURL: destURL,
                onMerging: { [weak self] in
                    Task { @MainActor in
                        self?.state = .merging(optionId: option.id)
                    }
                }
            ) {
                return
            }
        }
        #endif

        if option.mediaType == .mp3 || option.isMuxed || option.audioURL == nil {
            state = .downloading(optionId: option.id, progress: 0.25)
            let tempURL = try await Self.downloadToTemp(
                url: option.primaryURL,
                fileName: "dl-\(videoId)-\(UUID().uuidString.prefix(6)).\(option.mediaType.fileExtension)",
                userAgent: option.userAgent
            )
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try? FileManager.default.removeItem(at: destURL)
            try FileManager.default.moveItem(at: tempURL, to: destURL)
        } else if let audioURL = option.audioURL {
            state = .downloading(optionId: option.id, progress: 0.3)
            let mergedTemp = try await Self.mergeAdaptiveStreams(
                videoURL: option.primaryURL,
                audioURL: audioURL,
                videoId: videoId,
                userAgent: option.userAgent
            ) { [weak self] in
                Task { @MainActor in
                    self?.state = .merging(optionId: option.id)
                }
            }
            defer { try? FileManager.default.removeItem(at: mergedTemp) }
            try? FileManager.default.removeItem(at: destURL)
            try FileManager.default.moveItem(at: mergedTemp, to: destURL)
        }
    }

    private func downloadWithFallbackClients(
        video: Video,
        preferredOption: OfflineDownloadOption,
        destURL: URL
    ) async -> OfflineDownloadOption? {
        let api = self.api
        let clients: [(String, () async throws -> PlayerInfo)] = [
            (InnerTubeClients.AndroidVR.userAgent, { try await api.fetchPlayerInfoAndroidVR(videoId: video.id) }),
            (InnerTubeClients.Android.userAgent, { try await api.fetchPlayerInfoAndroid(videoId: video.id) }),
            (InnerTubeClients.iOS.userAgent, { try await api.fetchPlayerInfo(videoId: video.id) }),
            (InnerTubeClients.Web.userAgent, { try await api.fetchPlayerInfoForDownload(videoId: video.id) }),
        ]

        for (ua, fetch) in clients {
            guard let info = try? await fetch() else { continue }
            let extracted = Self.extractOptions(from: info, userAgent: ua)
            let pool = preferredOption.mediaType == .mp3 ? extracted.audio : extracted.video
            let sortedPool = pool.sorted { lhs, rhs in
                if preferredOption.mediaType == .mp4 {
                    return abs(lhs.height - preferredOption.height) < abs(rhs.height - preferredOption.height)
                }
                return abs(lhs.bitrate - preferredOption.bitrate) < abs(rhs.bitrate - preferredOption.bitrate)
            }
            for candidate in sortedPool {
                if (try? await downloadOptionToDestination(videoId: video.id, option: candidate, destURL: destURL))
                    != nil
                {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: - CDN Helpers

    nonisolated private static func cdnRequest(for url: URL, userAgent: String) -> URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var queryItems = components?.queryItems ?? []
        if !queryItems.contains(where: { $0.name == "alr" }) {
            queryItems.append(URLQueryItem(name: "alr", value: "yes"))
        }
        components?.queryItems = queryItems
        let finalURL = components?.url ?? url
        var req = URLRequest(url: finalURL)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    nonisolated private static func downloadToTemp(
        url: URL,
        fileName: String,
        userAgent: String
    ) async throws -> URL {
        let req = cdnRequest(for: url, userAgent: userAgent)
        let (tempURL, response) = try await cdnSession.download(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let size = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int) ?? 0
        offlineDownloadLog.notice("[offline] downloadToTemp status=\(status) bytes=\(size)")
        guard status == 200 || status == 206, size > 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.badServerResponse)
        }
        let destURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destURL)
        try FileManager.default.moveItem(at: tempURL, to: destURL)
        return destURL
    }

    nonisolated private static func mergeAdaptiveStreams(
        videoURL: URL,
        audioURL: URL,
        videoId: String,
        userAgent: String,
        onMerging: @Sendable () -> Void
    ) async throws -> URL {
        let videoReq = cdnRequest(for: videoURL, userAgent: userAgent)
        let audioReq = cdnRequest(for: audioURL, userAgent: userAgent)
        async let videoTemp = cdnSession.download(for: videoReq)
        async let audioTemp = cdnSession.download(for: audioReq)
        let (videoResult, audioResult) = try await (videoTemp, audioTemp)

        let videoStatus = (videoResult.1 as? HTTPURLResponse)?.statusCode ?? 0
        let audioStatus = (audioResult.1 as? HTTPURLResponse)?.statusCode ?? 0
        offlineDownloadLog.notice(
            "[offline] adaptive status video=\(videoStatus) audio=\(audioStatus)"
        )
        guard videoStatus == 200 || videoStatus == 206, audioStatus == 200 || audioStatus == 206 else {
            try? FileManager.default.removeItem(at: videoResult.0)
            try? FileManager.default.removeItem(at: audioResult.0)
            throw URLError(.badServerResponse)
        }
        let videoFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(videoId)-off-vid.mp4")
        let audioFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(videoId)-off-aud.m4a")
        try? FileManager.default.removeItem(at: videoFile)
        try? FileManager.default.removeItem(at: audioFile)
        try FileManager.default.moveItem(at: videoResult.0, to: videoFile)
        try FileManager.default.moveItem(at: audioResult.0, to: audioFile)

        defer {
            try? FileManager.default.removeItem(at: videoFile)
            try? FileManager.default.removeItem(at: audioFile)
        }

        let videoSize = (try? FileManager.default.attributesOfItem(atPath: videoFile.path)[.size] as? Int) ?? 0
        let audioSize = (try? FileManager.default.attributesOfItem(atPath: audioFile.path)[.size] as? Int) ?? 0
        guard videoSize > 0, audioSize > 0 else {
            throw URLError(.zeroByteResource)
        }

        return try await mergeLocalFiles(
            videoFile: videoFile,
            audioFile: audioFile,
            videoId: videoId,
            onMerging: onMerging
        )
    }

    nonisolated static func mergeLocalFiles(
        videoFile: URL,
        audioFile: URL,
        videoId: String,
        onMerging: @Sendable () -> Void
    ) async throws -> URL {

        onMerging()

        let destURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(videoId)-off-merged.mp4")
        try? FileManager.default.removeItem(at: destURL)

        let videoAsset = AVURLAsset(url: videoFile)
        let audioAsset = AVURLAsset(url: audioFile)

        let videoTrackSrc = try await videoAsset.loadTracks(withMediaType: .video).first
        let audioTrackSrc = try await audioAsset.loadTracks(withMediaType: .audio).first
        guard let videoTrackSrc, let audioTrackSrc else {
            throw URLError(.badServerResponse)
        }

        let videoFmt = try await videoTrackSrc.load(.formatDescriptions).first!
        let audioFmt = try await audioTrackSrc.load(.formatDescriptions).first!

        let writer = try AVAssetWriter(outputURL: destURL, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFmt)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFmt)
        videoInput.expectsMediaDataInRealTime = false
        audioInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)
        writer.add(audioInput)

        let videoReader = try AVAssetReader(asset: videoAsset)
        let audioReader = try AVAssetReader(asset: audioAsset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrackSrc, outputSettings: nil)
        let audioOut = AVAssetReaderTrackOutput(track: audioTrackSrc, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        audioOut.alwaysCopiesSampleData = false
        videoReader.add(videoOut)
        audioReader.add(audioOut)

        writer.startWriting()
        videoReader.startReading()
        audioReader.startReading()
        writer.startSession(atSourceTime: .zero)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "com.smarttube.offline.merge", qos: .userInitiated)
            nonisolated(unsafe) let videoInput = videoInput
            nonisolated(unsafe) let videoOut = videoOut
            nonisolated(unsafe) let audioInput = audioInput
            nonisolated(unsafe) let audioOut = audioOut
            nonisolated(unsafe) let writer = writer

            group.enter()
            videoInput.requestMediaDataWhenReady(on: queue) {
                while videoInput.isReadyForMoreMediaData {
                    if let buf = videoOut.copyNextSampleBuffer() {
                        videoInput.append(buf)
                    } else {
                        videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            group.enter()
            audioInput.requestMediaDataWhenReady(on: queue) {
                while audioInput.isReadyForMoreMediaData {
                    if let buf = audioOut.copyNextSampleBuffer() {
                        audioInput.append(buf)
                    } else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }

            group.notify(queue: queue) {
                writer.finishWriting {
                    if let err = writer.error {
                        cont.resume(throwing: err)
                    } else {
                        cont.resume()
                    }
                }
            }
        }

        return destURL
    }
}
