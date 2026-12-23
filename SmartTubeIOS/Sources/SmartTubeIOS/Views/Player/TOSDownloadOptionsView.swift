#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - TOSDownloadOptionsView

/// Presented from `TOSPlayerView`'s bottom sheet when the user taps Download.
/// Fetches available MP3 (audio) and MP4 (video) quality options and saves
/// downloaded files + links to `OfflineDownloadStore` (MMKV).
struct TOSDownloadOptionsView: View {
    let video: Video
    let api: InnerTubeAPI

    @State private var downloadService: OfflineDownloadService
    @State private var downloadStore = OfflineDownloadStore.shared

    init(video: Video, api: InnerTubeAPI) {
        self.video = video
        self.api = api
        _downloadService = State(initialValue: OfflineDownloadService(api: api))
    }

    var body: some View {
        List {
            videoHeaderSection
            statusBannerSection

            if downloadService.isLoadingOptions {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading available MP3 & MP4 qualities…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            } else if let error = downloadService.optionsError {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error, systemImage: AppSymbol.warning)
                            .foregroundStyle(.secondary)
                        Button("Retry") {
                            Task { await downloadService.loadOptions(for: video.id) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                if !downloadService.audioOptions.isEmpty {
                    Section("MP3 (Audio)") {
                        ForEach(downloadService.audioOptions) { option in
                            optionRow(option)
                        }
                    }
                }

                if !downloadService.videoOptions.isEmpty {
                    Section("MP4 (Video)") {
                        ForEach(downloadService.videoOptions) { option in
                            optionRow(option)
                        }
                    }
                }
            }
        }
        .navigationTitle("Download")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: video.id) {
            await downloadService.loadOptions(for: video.id)
        }
    }

    private var videoHeaderSection: some View {
        Section {
            HStack(spacing: 12) {
                AsyncImage(url: video.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Rectangle().foregroundStyle(.secondary.opacity(0.25))
                    }
                }
                .frame(width: 88, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    if !video.channelTitle.isEmpty {
                        Text(video.channelTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var statusBannerSection: some View {
        switch downloadService.state {
        case .completed:
            Section {
                Label("Saved to Downloads", systemImage: AppSymbol.checkmark)
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("tosPlayer.download.completedBanner")
            }
        case .failed(let message):
            Section {
                Label(message, systemImage: AppSymbol.warning)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("tosPlayer.download.errorBanner")
            }
        default:
            EmptyView()
        }
    }

    private func isDownloaded(_ option: OfflineDownloadOption) -> Bool {
        downloadStore.entries.contains {
            $0.videoId == video.id
                && $0.mediaType == option.mediaType
                && $0.qualityLabel == option.qualityLabel
        }
    }

    @ViewBuilder
    private func optionRow(_ option: OfflineDownloadOption) -> some View {
        let downloaded = isDownloaded(option)
        Button {
            downloadService.download(video: video, option: option)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: option.mediaType == .mp3 ? AppSymbol.musicNote : AppSymbol.film)
                    .foregroundStyle(.tint)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(option.mediaType.displayName) • \(option.qualityLabel)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(option.detailLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                rowTrailingStatus(for: option, isDownloaded: downloaded)
            }
            .contentShape(Rectangle())
        }
        .disabled(downloadService.state.isActive)
        .accessibilityIdentifier("tosPlayer.download.option.\(option.id)")
    }

    @ViewBuilder
    private func rowTrailingStatus(for option: OfflineDownloadOption, isDownloaded: Bool) -> some View {
        switch downloadService.state {
        case .downloading(let activeId, _) where activeId == option.id:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .merging(let activeId) where activeId == option.id:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Merging")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        default:
            if isDownloaded {
                Image(systemName: AppSymbol.checkmark)
                    .foregroundStyle(.green)
            } else {
                Image(systemName: AppSymbol.download)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif  // !os(tvOS)
