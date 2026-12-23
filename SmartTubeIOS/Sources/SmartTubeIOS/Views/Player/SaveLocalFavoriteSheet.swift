import SmartTubeIOSCore
import SwiftUI

// MARK: - SaveLocalFavoriteSheet
//
// Presented from TOSPlayerView's favorite button. Allows saving the currently
// playing video to:
//   1. A Favorite Mix Playlist (existing or newly created, optionally with Up Next videos)
//   2. Common Favorites (the shared single-video list)

struct SaveLocalFavoriteSheet: View {
    let video: Video
    let relatedVideos: [Video]

    @Environment(\.dismiss) private var dismiss
    private let favoriteStore = LocalFavoritePlaylistStore.shared
    @State private var newMixTitle = ""

    private var isSingleFavorite: Bool {
        favoriteStore.isSingleVideoFavorite(video.id)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: AppSymbol.film)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(video.title.isEmpty ? "Current Video" : video.title)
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
                }

                Section("Single Video (Common List)") {
                    Button {
                        favoriteStore.toggleSingleVideo(video)
                    } label: {
                        HStack {
                            Label(
                                isSingleFavorite ? "Remove from Common Favorites" : "Save to Common Favorites",
                                systemImage: isSingleFavorite ? AppSymbol.heartFill : AppSymbol.heart
                            )
                            .foregroundStyle(isSingleFavorite ? .red : .primary)
                            Spacer()
                            if isSingleFavorite {
                                Image(systemName: AppSymbol.checkmark)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .accessibilityIdentifier("saveFavorite.singleListButton")
                }

                if favoriteStore.isFavorite(video.id) {
                    Section {
                        Button(role: .destructive) {
                            favoriteStore.removeAllFavorites(videoId: video.id)
                            dismiss()
                        } label: {
                            Label("Unfavorite (Remove from All)", systemImage: AppSymbol.trash)
                        }
                        .accessibilityIdentifier("saveFavorite.unfavoriteAllButton")
                    }
                }

                Section("Favorite Mix Playlists") {
                    ForEach(favoriteStore.mixPlaylists) { mix in
                        let isIncluded = favoriteStore.isVideo(video.id, inMixPlaylist: mix.id)
                        Button {
                            favoriteStore.toggleVideo(video, inMixPlaylist: mix.id)
                        } label: {
                            HStack {
                                Label(mix.title, systemImage: AppSymbol.stack3d)
                                Spacer()
                                Text("\(mix.videos.count)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if isIncluded {
                                    Image(systemName: AppSymbol.checkmark)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .accessibilityIdentifier("saveFavorite.mix.\(mix.id)")
                    }

                    HStack(spacing: 8) {
                        TextField("New mix playlist name", text: $newMixTitle)
                            .accessibilityIdentifier("saveFavorite.newMixField")
                        Button("Create & Save") {
                            let title = newMixTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            let resolved =
                                title.isEmpty
                                ? (video.channelTitle.isEmpty ? "Favorite Mix" : "\(video.channelTitle) Mix")
                                : title
                            favoriteStore.createMixPlaylist(title: resolved, initialVideos: [video])
                            newMixTitle = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("saveFavorite.createMixButton")
                    }

                    if !relatedVideos.isEmpty {
                        let allMixVideos: [Video] = {
                            var seen = Set<String>([video.id])
                            var result = [video]
                            for item in relatedVideos where seen.insert(item.id).inserted {
                                result.append(item)
                            }
                            return result
                        }()
                        Button {
                            let title = newMixTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            let resolved =
                                title.isEmpty
                                ? (video.title.isEmpty ? "Up Next Mix" : "\(video.title) Mix")
                                : title
                            favoriteStore.createMixPlaylist(title: resolved, initialVideos: allMixVideos)
                            newMixTitle = ""
                        } label: {
                            Label(
                                "Save Full List (\(allMixVideos.count) videos) as Mix",
                                systemImage: AppSymbol.stack3d
                            )
                        }
                        .accessibilityIdentifier("saveFavorite.saveUpNextMixButton")
                    }
                }
            }
            .navigationTitle("Save to Favorites")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("saveFavorite.doneButton")
                }
            }
        }
    }
}
