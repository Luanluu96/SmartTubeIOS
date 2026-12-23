#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - OfflineDownloadsView

/// Shows MP3 and MP4 downloads persisted in MMKV (`OfflineDownloadStore`).
/// Each row displays the thumbnail, title, format badge, quality, file size, and date.
/// Tapping a row opens `OfflinePlayerView` for native offline playback alongside the saved list.
public struct OfflineDownloadsView: View {
    @State private var downloadStore = OfflineDownloadStore.shared
    @State private var activeItem: OfflineDownloadItem?
    @State private var deleteCandidate: OfflineDownloadItem?

    public init() {}

    public var body: some View {
        Group {
            if downloadStore.entries.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(downloadStore.entries) { item in
                        OfflineDownloadRow(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                activeItem = item
                            }
                            .accessibilityIdentifier("offlineDownloads.row.\(item.id)")
                    }
                    .onDelete { indexSet in
                        for index in indexSet where downloadStore.entries.indices.contains(index) {
                            deleteCandidate = downloadStore.entries[index]
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Downloads")
        .alert(
            "Delete Download",
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let item = deleteCandidate {
                    downloadStore.remove(id: item.id)
                }
                deleteCandidate = nil
            }
            Button("Cancel", role: .cancel) {
                deleteCandidate = nil
            }
        } message: {
            Text("This downloaded file will be removed from your device.")
        }
        #if os(iOS)
        .fullScreenCover(item: $activeItem) { item in
            OfflinePlayerView(initialItem: item)
        }
        #else
        .sheet(item: $activeItem) { item in
            OfflinePlayerView(initialItem: item)
            .frame(minWidth: 720, minHeight: 560)
        }
        #endif
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Downloads", systemImage: AppSymbol.downloadCircle)
        } description: {
            Text("Open a video and tap More → Download to save MP3 or MP4 for offline playback.")
        }
        .accessibilityIdentifier("offlineDownloads.emptyState")
    }
}

// MARK: - OfflineDownloadRow

struct OfflineDownloadRow: View {
    let item: OfflineDownloadItem
    var isPlaying: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private var fileSizeDescription: String {
        let mb = Double(item.fileSizeBytes) / 1_000_000
        if mb >= 1000 {
            return String(format: "%.1f GB", mb / 1000)
        }
        return String(format: "%.1f MB", max(0.1, mb))
    }

    private var durationDescription: String {
        guard item.duration > 0 else { return "" }
        let total = Int(item.duration)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                AsyncImage(url: item.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        ZStack {
                            Rectangle().foregroundStyle(.secondary.opacity(0.2))
                            Image(systemName: item.mediaType == .mp3 ? AppSymbol.musicNote : AppSymbol.film)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 112, height: 63)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Text(item.mediaType.displayName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(isPlaying ? .semibold : .medium))
                    .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                    .lineLimit(2)

                if !item.channelTitle.isEmpty {
                    Text(item.channelTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    Text(item.qualityLabel)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.15), in: Capsule())

                    if !durationDescription.isEmpty {
                        Text(durationDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text(fileSizeDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(Self.dateFormatter.string(from: item.downloadedAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            if isPlaying {
                Image(systemName: AppSymbol.audioOnly)
                    .foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 4)
    }
}
#endif  // !os(tvOS)
