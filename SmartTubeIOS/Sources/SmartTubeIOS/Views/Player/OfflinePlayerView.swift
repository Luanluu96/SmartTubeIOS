#if !os(tvOS)
import AVFoundation
import AVKit
import SmartTubeIOSCore
import SwiftUI

// MARK: - OfflinePlayerView

/// Native AVKit-based offline video/audio player with the saved download list
/// displayed below so the user can switch between offline MP3 and MP4 items.
public struct OfflinePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(TOSPlayerStateStore.self) private var tosState
    @Environment(PlayerStateStore.self) private var playerState
    #endif

    @State private var downloadStore = OfflineDownloadStore.shared
    @State private var currentItem: OfflineDownloadItem
    @State private var player: AVPlayer

    public init(initialItem: OfflineDownloadItem) {
        _currentItem = State(initialValue: initialItem)
        let url = OfflineDownloadStore.shared.fileURL(for: initialItem)
        _player = State(initialValue: AVPlayer(url: url))
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                nativePlayerSection
                nowPlayingHeader
                Divider()
                savedListSection
            }
            .navigationTitle("Offline Player")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        player.pause()
                        dismiss()
                    }
                    .accessibilityIdentifier("offlinePlayer.closeButton")
                }
            }
        }
        .onAppear {
            pauseOnlinePlayers()
            configureAudioSessionIfNeeded()
            player.play()
        }
        .onDisappear {
            player.pause()
        }
    }

    // MARK: - Native Player

    private var nativePlayerSection: some View {
        ZStack {
            Color.black

            VideoPlayer(player: player)
                .accessibilityIdentifier("offlinePlayer.videoPlayer")

            if currentItem.mediaType == .mp3 {
                audioArtworkOverlay
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    private var audioArtworkOverlay: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.85), .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                AsyncImage(url: currentItem.thumbnailURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Image(systemName: AppSymbol.musicNote)
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .frame(width: 120, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Label("MP3 Audio • \(currentItem.qualityLabel)", systemImage: AppSymbol.musicNote)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(.bottom, 28)
        }
    }

    // MARK: - Now Playing Header

    private var nowPlayingHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(currentItem.title)
                    .font(.headline)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    if !currentItem.channelTitle.isEmpty {
                        Text(currentItem.channelTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text("\(currentItem.mediaType.displayName) • \(currentItem.qualityLabel)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 14) {
                Button {
                    playAdjacent(offset: -1)
                } label: {
                    Image(systemName: AppSymbol.previousTrack)
                        .font(.title3)
                }
                .disabled(!canMove(offset: -1))
                .accessibilityIdentifier("offlinePlayer.previousButton")

                Button {
                    playAdjacent(offset: 1)
                } label: {
                    Image(systemName: AppSymbol.nextTrack)
                        .font(.title3)
                }
                .disabled(!canMove(offset: 1))
                .accessibilityIdentifier("offlinePlayer.nextButton")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.background)
    }

    // MARK: - Saved List

    private var savedListSection: some View {
        List {
            Section("Saved List (\(downloadStore.entries.count))") {
                ForEach(downloadStore.entries) { item in
                    OfflineDownloadRow(item: item, isPlaying: item.id == currentItem.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectItem(item)
                        }
                        .accessibilityIdentifier("offlinePlayer.savedRow.\(item.id)")
                }
            }
        }
        .listStyle(.plain)
    }

    // MARK: - Playback Switching

    private func selectItem(_ item: OfflineDownloadItem) {
        guard item.id != currentItem.id else { return }
        pauseOnlinePlayers()
        currentItem = item
        let url = downloadStore.fileURL(for: item)
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
    }

    private func pauseOnlinePlayers() {
        #if os(iOS)
        tosState.vm?.pause()
        playerState.vm.player.pause()
        #endif
        NotificationCenter.default.post(name: .pauseAllOnlinePlayers, object: nil)
    }

    private func canMove(offset: Int) -> Bool {
        guard let idx = downloadStore.entries.firstIndex(where: { $0.id == currentItem.id }) else {
            return false
        }
        return downloadStore.entries.indices.contains(idx + offset)
    }

    private func playAdjacent(offset: Int) {
        guard let idx = downloadStore.entries.firstIndex(where: { $0.id == currentItem.id }) else {
            return
        }
        let nextIndex = idx + offset
        guard downloadStore.entries.indices.contains(nextIndex) else { return }
        selectItem(downloadStore.entries[nextIndex])
    }

    private func configureAudioSessionIfNeeded() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }
}
#endif  // !os(tvOS)
