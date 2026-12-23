#if !os(tvOS)
import Foundation
import SmartTubeIOSCore
import os
#if os(iOS)
import PythonKit
import SmartTubePythonBridge
#endif

private let ytDlpLog = Logger(subsystem: appSubsystem, category: "YtDlpPython")

// MARK: - YtDlpPythonExtractor

/// Extracts MP3 (audio) and MP4 (video) download options using Python + `yt-dlp`
/// (from https://github.com/yt-dlp/yt-dlp):
/// - On **iOS**: runs in-process via embedded Python 3.13 (`Python.xcframework` + `SmartTubePythonBridge`)
///   with the bundled `yt-dlp.zip` archive.
/// - On **macOS**: runs `yt-dlp` / `python3 -m yt_dlp` (or auto-downloads the latest release binary).
/// Returns `nil` on failure so `OfflineDownloadService` can fall back to `InnerTubeAPI`.
enum YtDlpPythonExtractor {

    static func fetchOptions(
        videoId: String
    ) async -> (audio: [OfflineDownloadOption], video: [OfflineDownloadOption])? {
        #if os(iOS)
        guard let jsonData = await extractWithEmbeddedPython(videoId: videoId) else {
            return nil
        }
        return parseOptions(from: jsonData)
        #elseif os(macOS)
        let watchURL = "https://www.youtube.com/watch?v=\(videoId)"
        let args = [
            "--dump-single-json",
            "--no-warnings",
            "--no-playlist",
            "--extractor-args",
            "youtube:player_client=android_vr,android_sdkless,ios",
            watchURL,
        ]
        if let jsonData = await runYtDlpProcess(arguments: args) {
            return parseOptions(from: jsonData)
        }
        return nil
        #endif
    }

    static func download(
        videoId: String,
        option: OfflineDownloadOption,
        destinationURL: URL,
        onMerging: @Sendable () -> Void
    ) async -> Bool {
        guard let formatId = option.formatId else { return false }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytdlp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        if option.mediaType == .mp3 || option.isMuxed || option.audioFormatId == nil {
            let outTemplate = tempDir.appendingPathComponent("output.%(ext)s").path
            guard await downloadSingleFormat(videoId: videoId, formatId: formatId, outputTemplate: outTemplate) else {
                return false
            }
            guard let downloaded = findDownloadedFile(in: tempDir) else { return false }
            do {
                try? FileManager.default.removeItem(at: destinationURL)
                try FileManager.default.moveItem(at: downloaded, to: destinationURL)
                return true
            } catch {
                ytDlpLog.error("[yt-dlp] Failed to move downloaded file: \(error.localizedDescription)")
                return false
            }
        } else if let audioFormatId = option.audioFormatId {
            let videoTemplate = tempDir.appendingPathComponent("video.%(ext)s").path
            let audioTemplate = tempDir.appendingPathComponent("audio.%(ext)s").path

            async let videoOK = downloadSingleFormat(
                videoId: videoId, formatId: formatId, outputTemplate: videoTemplate
            )
            async let audioOK = downloadSingleFormat(
                videoId: videoId, formatId: audioFormatId, outputTemplate: audioTemplate
            )
            let (vOk, aOk) = await (videoOK, audioOK)
            guard vOk, aOk,
                let videoFile = findDownloadedFile(in: tempDir, prefix: "video"),
                let audioFile = findDownloadedFile(in: tempDir, prefix: "audio")
            else {
                return false
            }

            do {
                let mergedTemp = try await OfflineDownloadService.mergeLocalFiles(
                    videoFile: videoFile,
                    audioFile: audioFile,
                    videoId: videoId,
                    onMerging: onMerging
                )
                defer { try? FileManager.default.removeItem(at: mergedTemp) }
                try? FileManager.default.removeItem(at: destinationURL)
                try FileManager.default.moveItem(at: mergedTemp, to: destinationURL)
                return true
            } catch {
                ytDlpLog.error("[yt-dlp] Adaptive merge failed: \(error.localizedDescription)")
                return false
            }
        }

        return false
    }

    private static func findDownloadedFile(in directory: URL, prefix: String? = nil) -> URL? {
        let contents =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.fileSizeKey]
            )) ?? []
        return contents.first { url in
            let name = url.lastPathComponent
            if let prefix, !name.hasPrefix(prefix) { return false }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return size > 0 && !name.hasSuffix(".part")
        }
    }

    private static func downloadSingleFormat(
        videoId: String,
        formatId: String,
        outputTemplate: String
    ) async -> Bool {
        #if os(iOS)
        return await downloadWithEmbeddedPython(
            videoId: videoId, formatId: formatId, outputTemplate: outputTemplate
        )
        #elseif os(macOS)
        let watchURL = "https://www.youtube.com/watch?v=\(videoId)"
        let args = [
            "-f", formatId,
            "-o", outputTemplate,
            "--no-warnings",
            "--no-playlist",
            "--extractor-args", "youtube:player_client=android_vr,android_sdkless,ios",
            watchURL,
        ]
        return await runYtDlpProcess(arguments: args) != nil
        #endif
    }

    // MARK: - iOS Embedded Python 3.13

    #if os(iOS)
    private static func extractWithEmbeddedPython(videoId: String) async -> Data? {
        guard let pythonHome = Bundle.module.path(forResource: "python3.13", ofType: nil),
            let ytdlpZip = Bundle.module.path(forResource: "yt-dlp", ofType: "zip"),
            let dynloadRoot = Bundle.module.path(forResource: "python-dynload", ofType: nil)
        else {
            ytDlpLog.error("[yt-dlp iOS] Missing bundled python3.13 / python-dynload / yt-dlp.zip resources")
            return nil
        }

        #if targetEnvironment(simulator)
        let dynloadPath = (dynloadRoot as NSString).appendingPathComponent("iphonesimulator")
        #else
        let dynloadPath = (dynloadRoot as NSString).appendingPathComponent("iphoneos")
        #endif

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard st_init_python(pythonHome, dynloadPath, ytdlpZip) == 1 else {
                    ytDlpLog.error("[yt-dlp iOS] Failed to initialize Python 3.13")
                    continuation.resume(returning: nil)
                    return
                }

                let gil = st_python_gil_enter()
                defer { st_python_gil_exit(gil) }

                guard let ytdlp = try? Python.attemptImport("yt_dlp"),
                    let json = try? Python.attemptImport("json")
                else {
                    ytDlpLog.error("[yt-dlp iOS] Failed to import yt_dlp via PythonKit")
                    continuation.resume(returning: nil)
                    return
                }

                let opts: PythonObject = [
                    "quiet": true,
                    "no_warnings": true,
                    "noplaylist": true,
                    "skip_download": true,
                    "nocheckcertificate": true,
                    "extractor_args": [
                        "youtube": [
                            "player_client": ["android_vr", "android_sdkless", "ios", "tv_embedded", "web"]
                        ]
                    ],
                ]

                do {
                    let ydl = try ytdlp.YoutubeDL.throwing.dynamicallyCall(withArguments: [opts])
                    let info = try ydl.extract_info.throwing.dynamicallyCall(
                        withKeywordArguments: ["": "https://www.youtube.com/watch?v=\(videoId)", "download": false]
                    )
                    let formats = info.checking["formats"] ?? PythonObject([])
                    let payload: PythonObject = ["formats": formats]
                    let dumped = try json.dumps.throwing.dynamicallyCall(withArguments: [payload])
                    guard let jsonString = String(dumped),
                        let data = jsonString.data(using: .utf8)
                    else {
                        ytDlpLog.notice(
                            "[yt-dlp iOS] PythonKit extraction returned empty JSON for \(videoId, privacy: .public)")
                        continuation.resume(returning: nil)
                        return
                    }

                    ytDlpLog.notice("[yt-dlp iOS] ✅ PythonKit extracted JSON bytes=\(data.count)")
                    continuation.resume(returning: data)
                } catch {
                    ytDlpLog.error(
                        "[yt-dlp iOS] PythonKit exception for \(videoId, privacy: .public): \(String(describing: error), privacy: .public)"
                    )
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func downloadWithEmbeddedPython(
        videoId: String,
        formatId: String,
        outputTemplate: String
    ) async -> Bool {
        guard let pythonHome = Bundle.module.path(forResource: "python3.13", ofType: nil),
            let ytdlpZip = Bundle.module.path(forResource: "yt-dlp", ofType: "zip"),
            let dynloadRoot = Bundle.module.path(forResource: "python-dynload", ofType: nil)
        else {
            return false
        }

        #if targetEnvironment(simulator)
        let dynloadPath = (dynloadRoot as NSString).appendingPathComponent("iphonesimulator")
        #else
        let dynloadPath = (dynloadRoot as NSString).appendingPathComponent("iphoneos")
        #endif

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard st_init_python(pythonHome, dynloadPath, ytdlpZip) == 1 else {
                    continuation.resume(returning: false)
                    return
                }

                let gil = st_python_gil_enter()
                defer { st_python_gil_exit(gil) }

                guard let ytdlp = try? Python.attemptImport("yt_dlp") else {
                    continuation.resume(returning: false)
                    return
                }

                let opts: PythonObject = [
                    "quiet": true,
                    "no_warnings": true,
                    "noplaylist": true,
                    "nocheckcertificate": true,
                    "format": PythonObject(formatId),
                    "outtmpl": PythonObject(outputTemplate),
                    "extractor_args": [
                        "youtube": [
                            "player_client": ["android_vr", "android_sdkless", "ios", "tv_embedded", "web"]
                        ]
                    ],
                ]

                do {
                    let ydl = try ytdlp.YoutubeDL.throwing.dynamicallyCall(withArguments: [opts])
                    _ = try ydl.download.throwing.dynamicallyCall(
                        withArguments: [["https://www.youtube.com/watch?v=\(videoId)"]]
                    )
                    ytDlpLog.notice("[yt-dlp iOS] ✅ PythonKit downloaded format=\(formatId, privacy: .public)")
                    continuation.resume(returning: true)
                } catch {
                    ytDlpLog.error(
                        "[yt-dlp iOS] PythonKit download failed: \(String(describing: error), privacy: .public)"
                    )
                    continuation.resume(returning: false)
                }
            }
        }
    }
    #endif

    // MARK: - macOS Process Execution

    #if os(macOS)
    private static let latestReleaseURL = URL(
        string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp"
    )!

    private static let pythonCandidates = [
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3",
        "/usr/bin/python3",
    ]

    private static let ytDlpBinaryCandidates = [
        "/opt/homebrew/bin/yt-dlp",
        "/usr/local/bin/yt-dlp",
    ]

    private static var managedBinaryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return
            appSupport
            .appendingPathComponent("SmartTube", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("yt-dlp")
    }

    private static func ensureManagedBinary() async -> URL? {
        let dest = managedBinaryURL
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: dest.path) {
            return dest
        }

        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let (tempURL, response) = try await URLSession.shared.download(from: latestReleaseURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                try? fm.removeItem(at: tempURL)
                ytDlpLog.error("[yt-dlp] Failed to download release binary status=\(status)")
                return nil
            }
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tempURL, to: dest)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
            ytDlpLog.notice("[yt-dlp] ✅ downloaded latest yt-dlp to \(dest.path, privacy: .public)")
            return dest
        } catch {
            ytDlpLog.error("[yt-dlp] Failed to download yt-dlp release: \(error.localizedDescription)")
            return nil
        }
    }

    private static func runYtDlpProcess(arguments: [String]) async -> Data? {
        let fm = FileManager.default
        let pythonPath = pythonCandidates.first(where: { fm.isExecutableFile(atPath: $0) })
        let systemBinary = ytDlpBinaryCandidates.first(where: { fm.isExecutableFile(atPath: $0) })

        if let binary = systemBinary, let data = await execute(executablePath: binary, arguments: arguments) {
            return data
        }
        if let python = pythonPath,
            let data = await execute(executablePath: python, arguments: ["-m", "yt_dlp"] + arguments)
        {
            return data
        }
        if let managed = await ensureManagedBinary() {
            if let python = pythonPath {
                return await execute(executablePath: python, arguments: [managed.path] + arguments)
            }
            return await execute(executablePath: managed.path, arguments: arguments)
        }
        return nil
    }

    private static func execute(executablePath: String, arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr

                do {
                    try process.run()
                } catch {
                    ytDlpLog.error("[yt-dlp] Failed to launch \(executablePath): \(error.localizedDescription)")
                    continuation.resume(returning: nil)
                    return
                }

                let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
                let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                guard process.terminationStatus == 0, !outputData.isEmpty else {
                    let errMsg = String(data: errorData, encoding: .utf8) ?? ""
                    ytDlpLog.notice(
                        "[yt-dlp] exited status=\(process.terminationStatus) err=\(errMsg.prefix(200), privacy: .public)"
                    )
                    continuation.resume(returning: nil)
                    return
                }

                ytDlpLog.notice("[yt-dlp] ✅ extracted JSON bytes=\(outputData.count)")
                continuation.resume(returning: outputData)
            }
        }
    }
    #endif

    // MARK: - JSON Parsing

    static func parseOptions(
        from jsonData: Data
    ) -> (audio: [OfflineDownloadOption], video: [OfflineDownloadOption])? {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            let rawFormats = root["formats"] as? [[String: Any]]
        else {
            return nil
        }

        // 1. Audio options (MP3 / M4A)
        struct ParsedAudio {
            let formatId: String?
            let url: URL
            let abr: Int
            let userAgent: String
        }

        var audioList: [ParsedAudio] = []
        for fmt in rawFormats {
            let acodec = fmt["acodec"] as? String ?? "none"
            let vcodec = fmt["vcodec"] as? String ?? "none"
            let ext = fmt["ext"] as? String ?? ""
            guard vcodec == "none", acodec != "none",
                ext == "m4a" || ext == "mp3" || acodec.hasPrefix("mp4a"),
                let urlStr = fmt["url"] as? String,
                let url = URL(string: urlStr)
            else { continue }

            let formatId = fmt["format_id"] as? String
            let abrDouble = (fmt["abr"] as? Double) ?? (fmt["tbr"] as? Double) ?? 128
            let abr = max(1, Int(abrDouble.rounded()))
            let headers = fmt["http_headers"] as? [String: Any]
            let ua = (headers?["User-Agent"] as? String) ?? InnerTubeClients.Web.userAgent
            audioList.append(ParsedAudio(formatId: formatId, url: url, abr: abr, userAgent: ua))
        }

        audioList.sort { $0.abr > $1.abr }
        var seenAudioBuckets = Set<Int>()
        var audioOptions: [OfflineDownloadOption] = []
        for item in audioList {
            let bucket = (item.abr / 16) * 16
            guard seenAudioBuckets.insert(bucket).inserted else { continue }
            let tier: String
            if item.abr >= 120 {
                tier = "yt-dlp • High (\(item.abr) kbps)"
            } else if item.abr >= 64 {
                tier = "yt-dlp • Medium (\(item.abr) kbps)"
            } else {
                tier = "yt-dlp • Low (\(item.abr) kbps)"
            }
            audioOptions.append(
                OfflineDownloadOption(
                    id: "ytdlp-mp3-\(item.abr)",
                    mediaType: .mp3,
                    qualityLabel: "\(item.abr) kbps",
                    detailLabel: tier,
                    primaryURL: item.url,
                    audioURL: nil,
                    isMuxed: true,
                    userAgent: item.userAgent,
                    bitrate: item.abr * 1000,
                    height: 0,
                    formatId: item.formatId,
                    audioFormatId: nil
                )
            )
        }

        // 2. Video options (MP4)
        let bestAudio = audioList.first
        var byHeight: [Int: OfflineDownloadOption] = [:]

        for fmt in rawFormats {
            let ext = fmt["ext"] as? String ?? ""
            let vcodec = fmt["vcodec"] as? String ?? "none"
            let acodec = fmt["acodec"] as? String ?? "none"
            let height = fmt["height"] as? Int ?? 0
            guard ext == "mp4", vcodec != "none", height > 0,
                let urlStr = fmt["url"] as? String,
                let url = URL(string: urlStr)
            else { continue }

            let isMuxed = acodec != "none"
            guard isMuxed || bestAudio != nil else { continue }

            let formatId = fmt["format_id"] as? String
            let fps = Int((fmt["fps"] as? Double) ?? 30)
            let tbr = Int(((fmt["tbr"] as? Double) ?? 0) * 1000)
            let headers = fmt["http_headers"] as? [String: Any]
            let ua = (headers?["User-Agent"] as? String) ?? InnerTubeClients.Web.userAgent
            let qualityLabel = "\(height)p\(fps > 30 ? "\(fps)" : "")"

            // Prefer muxed over adaptive, and H.264 (avc1) over other codecs at same height.
            if let existing = byHeight[height] {
                if existing.isMuxed && !isMuxed { continue }
                if existing.isMuxed == isMuxed && !vcodec.contains("avc1") { continue }
            }

            let codecLabel = vcodec.contains("avc1") ? "H.264" : "MP4"
            byHeight[height] = OfflineDownloadOption(
                id: "ytdlp-mp4-\(height)",
                mediaType: .mp4,
                qualityLabel: qualityLabel,
                detailLabel: isMuxed ? "yt-dlp • \(codecLabel) Direct" : "yt-dlp • \(codecLabel) HD",
                primaryURL: url,
                audioURL: isMuxed ? nil : bestAudio?.url,
                isMuxed: isMuxed,
                userAgent: ua,
                bitrate: tbr,
                height: height,
                formatId: formatId,
                audioFormatId: isMuxed ? nil : bestAudio?.formatId
            )
        }

        let videoOptions = byHeight.values.sorted { $0.height > $1.height }
        guard !audioOptions.isEmpty || !videoOptions.isEmpty else { return nil }
        return (audioOptions, videoOptions)
    }
}
#endif  // !os(tvOS)
