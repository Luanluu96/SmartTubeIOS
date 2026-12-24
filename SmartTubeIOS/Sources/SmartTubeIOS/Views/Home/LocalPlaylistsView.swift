import SmartTubeIOSCore
import SwiftUI

// MARK: - LocalPlaylistsView
//
// Displays the two on-device favorite playlist types under Home's "Local Playlists" chip:
//   1. Favorite Mix Playlists — named playlists each containing a list of videos.
//   2. Common Favorites — a single shared list of individual favorite videos.

struct LocalPlaylistsView: View {
    let api: InnerTubeAPI
    let onSelectVideo: (Video, [Video]) -> Void

    @Environment(SettingsStore.self) private var store
    #if os(iOS)
    @Environment(PlayerRouter.self) private var playerRouter
    #endif

    private let favoriteStore = LocalFavoritePlaylistStore.shared

    @State private var selectedMixPlaylist: LocalMixPlaylist?
    @State private var showNewMixAlert = false
    @State private var newMixTitle = ""
    @State private var renamingMix: LocalMixPlaylist?
    @State private var renameMixTitle = ""

    var body: some View {
        Group {
            if favoriteStore.mixPlaylists.isEmpty && favoriteStore.singleVideos.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        mixPlaylistsSection
                        Divider().padding(.horizontal).trailingSafeAreaPadding()
                        singleVideosSection
                    }
                    .padding(.vertical, 12)
                }
                .horizontalScrollEdgeToEdge()
            }
        }
        .navigationDestination(item: $selectedMixPlaylist) { mix in
            LocalMixPlaylistDetailView(playlistId: mix.id, api: api)
        }
        .alert("New Favorite Mix", isPresented: $showNewMixAlert) {
            TextField("Mix name", text: $newMixTitle)
            Button("Create") {
                favoriteStore.createMixPlaylist(title: newMixTitle)
                newMixTitle = ""
            }
            Button("Cancel", role: .cancel) {
                newMixTitle = ""
            }
        } message: {
            Text("Enter a name for your favorite mix playlist.")
        }
        .alert(
            "Rename Mix",
            isPresented: Binding(
                get: { renamingMix != nil },
                set: { if !$0 { renamingMix = nil } }
            )
        ) {
            TextField("Mix name", text: $renameMixTitle)
            Button("Save") {
                if let mix = renamingMix {
                    favoriteStore.renameMixPlaylist(id: mix.id, title: renameMixTitle)
                }
                renamingMix = nil
                renameMixTitle = ""
            }
            Button("Cancel", role: .cancel) {
                renamingMix = nil
                renameMixTitle = ""
            }
        }
    }

    // MARK: - Type 1: Favorite Mix Playlists

    @ViewBuilder
    private var mixPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: AppSymbol.stack3d)
                    .foregroundStyle(.secondary)
                Text("Favorite Mix Playlists")
                    .font(.headline)
                Text("\(favoriteStore.mixPlaylists.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                Spacer()
                Button {
                    newMixTitle = ""
                    showNewMixAlert = true
                } label: {
                    Label("New Mix", systemImage: AppSymbol.plusCircle)
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("localPlaylists.newMixButton")
            }
            .padding(.horizontal)
            .trailingSafeAreaPadding()

            if favoriteStore.mixPlaylists.isEmpty {
                Text("No mix playlists yet. Tap ♥ in the player or create one here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .trailingSafeAreaPadding()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(favoriteStore.mixPlaylists) { mix in
                            mixCard(mix)
                        }
                    }
                    .horizontalScrollContentPadding()
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                }
                .horizontalScrollEdgeToEdge()
                .accessibilityIdentifier("localPlaylists.mixRow")
            }
        }
    }

    private func mixCard(_ mix: LocalMixPlaylist) -> some View {
        #if os(tvOS)
        let cardWidth: CGFloat = 300
        let thumbHeight: CGFloat = 168
        #else
        let cardWidth: CGFloat = 210
        let thumbHeight: CGFloat = 118
        #endif

        return Button {
            selectedMixPlaylist = mix
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.secondary.opacity(0.18))
                        .frame(width: cardWidth - 18, height: 14)
                        .offset(y: -7)
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.secondary.opacity(0.28))
                        .frame(width: cardWidth - 8, height: 14)
                        .offset(y: -3.5)

                    ZStack(alignment: .bottomTrailing) {
                        Group {
                            if let url = mix.thumbnailURL {
                                AsyncImage(url: url) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                    default:
                                        mixPlaceholder
                                    }
                                }
                            } else {
                                mixPlaceholder
                            }
                        }
                        .frame(width: cardWidth, height: thumbHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        HStack(spacing: 4) {
                            Image(systemName: AppSymbol.stack3d)
                            Text("\(mix.videos.count)")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(6)
                    }
                }

                Text(mix.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(mix.videos.count) video\(mix.videos.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: cardWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !mix.videos.isEmpty {
                Button {
                    playMix(mix, startingAt: 0)
                } label: {
                    Label("Play All", systemImage: AppSymbol.playFill)
                }
            }
            Button {
                renameMixTitle = mix.title
                renamingMix = mix
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button(role: .destructive) {
                favoriteStore.deleteMixPlaylist(id: mix.id)
            } label: {
                Label("Delete Mix", systemImage: AppSymbol.trash)
            }
        }
        .accessibilityIdentifier("localPlaylists.mixCard.\(mix.id)")
    }

    private var mixPlaceholder: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .overlay {
                Image(systemName: AppSymbol.stack3d)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
    }

    // MARK: - Type 2: Common Single Videos

    @ViewBuilder
    private var singleVideosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: AppSymbol.heartFill)
                    .foregroundStyle(.red)
                Text("Common Favorites")
                    .font(.headline)
                Text("\(favoriteStore.singleVideos.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                Spacer()
                if !favoriteStore.singleVideos.isEmpty {
                    Button {
                        playVideosInQueue(favoriteStore.singleVideos, startingAt: 0)
                    } label: {
                        Label("Play All", systemImage: AppSymbol.playFill)
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("localPlaylists.playAllSingleButton")
                }
            }
            .padding(.horizontal)
            .trailingSafeAreaPadding()

            if favoriteStore.singleVideos.isEmpty {
                Text("No favorite single videos yet. Tap ♥ in the player to save a video here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .trailingSafeAreaPadding()
            } else {
                VideoGridSection(
                    videos: favoriteStore.singleVideos,
                    onSelect: { video in
                        onSelectVideo(video, favoriteStore.singleVideos)
                    }
                )
                .trailingSafeAreaPadding()
            }
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: AppSymbol.heart)
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("No Local Playlists Yet")
                .font(.title3.weight(.semibold))
            Text("Tap ♥ while watching a video to save it to Common Favorites or a Favorite Mix Playlist.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                newMixTitle = ""
                showNewMixAlert = true
            } label: {
                Label("Create Favorite Mix", systemImage: AppSymbol.plusCircle)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Playback Helpers

    private func playMix(_ mix: LocalMixPlaylist, startingAt index: Int) {
        playVideosInQueue(mix.videos, startingAt: index)
    }

    private func playVideosInQueue(_ videos: [Video], startingAt index: Int) {
        guard videos.indices.contains(index) else { return }
        Task { @MainActor in
            await CurrentQueueStore.shared.replaceAll(with: videos)
            let toPlay = await CurrentQueueStore.shared.videoAt(index: index) ?? videos[index]
            #if os(iOS)
            playerRouter.open(video: toPlay, api: api)
            #else
            onSelectVideo(toPlay, videos)
            #endif
        }
    }
}

// MARK: - LocalMixPlaylistDetailView

struct LocalMixPlaylistDetailView: View {
    let playlistId: String
    let api: InnerTubeAPI

    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var store
    #if os(iOS)
    @Environment(PlayerRouter.self) private var playerRouter
    #else
    @State private var selectedVideo: Video?
    #endif

    private let favoriteStore = LocalFavoritePlaylistStore.shared
    @State private var showRenameAlert = false
    @State private var renameTitle = ""

    private var playlist: LocalMixPlaylist? {
        favoriteStore.mixPlaylists.first { $0.id == playlistId }
    }

    var body: some View {
        Group {
            if let playlist {
                if playlist.videos.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: AppSymbol.stack3d)
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)
                        Text("This mix is empty")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(Array(playlist.videos.enumerated()), id: \.element.id) { index, video in
                            HStack(spacing: 12) {
                                VideoCardView(video: video, compact: true)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        playFromMix(playlist.videos, at: index)
                                    }
                                Button(role: .destructive) {
                                    favoriteStore.removeVideo(videoId: video.id, fromMixPlaylist: playlistId)
                                } label: {
                                    Image(systemName: AppSymbol.trash)
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove from mix")
                            }
                        }
                    }
                    #if !os(tvOS)
                    .listStyle(.plain)
                    #endif
                }
            } else {
                Text("Mix playlist not found")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(playlist?.title ?? "Favorite Mix")
        #if os(macOS)
        .navigationDestination(item: $selectedVideo) { video in
            if store.settings.useTOSPlayerOnMac {
                TOSPlayerView(video: video, api: api)
                .environment(store)
            } else {
                PlayerView(video: video, api: api)
            }
        }
        #elseif os(tvOS)
        .navigationDestination(item: $selectedVideo) { video in
            PlayerView(video: video, api: api)
        }
        #endif
        .toolbar {
            if let playlist, !playlist.videos.isEmpty {
                ToolbarItem {
                    Button {
                        playFromMix(playlist.videos, at: 0)
                    } label: {
                        Label("Play All", systemImage: AppSymbol.playFill)
                    }
                }
            }
            if let playlist {
                ToolbarItem {
                    Menu {
                        Button {
                            renameTitle = playlist.title
                            showRenameAlert = true
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            favoriteStore.deleteMixPlaylist(id: playlistId)
                            dismiss()
                        } label: {
                            Label("Delete Mix", systemImage: AppSymbol.trash)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Rename Mix", isPresented: $showRenameAlert) {
            TextField("Mix name", text: $renameTitle)
            Button("Save") {
                favoriteStore.renameMixPlaylist(id: playlistId, title: renameTitle)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func playFromMix(_ videos: [Video], at index: Int) {
        guard videos.indices.contains(index) else { return }
        Task { @MainActor in
            await CurrentQueueStore.shared.replaceAll(with: videos)
            let toPlay = await CurrentQueueStore.shared.videoAt(index: index) ?? videos[index]
            #if os(iOS)
            playerRouter.open(video: toPlay, api: api)
            #else
            selectedVideo = toPlay
            #endif
        }
    }
}
