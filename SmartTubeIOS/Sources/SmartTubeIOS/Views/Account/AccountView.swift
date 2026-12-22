import SmartTubeIOSCore
import SwiftUI

// MARK: - AccountView
//
// Root view for the Account tab. Displays:
// 1. Account card group (avatar/icon, name, channel switcher, sign-in/out, and Settings button)
// 2. Watch History card right below the Account card group.

public struct AccountView: View {
    @Environment(AuthService.self) private var auth
    @Environment(SettingsStore.self) private var store
    @Environment(\.innerTubeAPI) private var api
    #if os(iOS)
    @Environment(PlayerRouter.self) private var playerRouter
    #endif

    @State private var showSignIn = false
    @State private var remoteHistoryVideos: [Video] = []
    @State private var isLoadingHistory = false
    @State private var selectedVideo: Video?
    @State private var channelDestination: ChannelDestination?

    public init() {}

    private var historyVideos: [Video] {
        guard store.settings.historyState == .enabled else { return [] }
        let local = LocalWatchHistoryStore.shared.videos
        let localIDs = Set(local.map(\.id))
        return local + remoteHistoryVideos.filter { !localIDs.contains($0.id) }
    }

    public var body: some View {
        Form {
            accountSection
            historySection
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        #if os(tvOS)
        // Hide the blank navigation bar on tvOS — a visible nav bar conflicts
        // with the TabView tab bar scroll-hide animation (issue #102 / gh-34).
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle("Account")
        #endif
        .sheet(isPresented: $showSignIn) { SignInView() }
        #if !os(iOS)
        .navigationDestination(item: $selectedVideo) { video in
            PlayerView(video: video, api: api)
        }
        #endif
        .navigationDestination(item: $channelDestination) { dest in
            ChannelView(channelId: dest.channelId)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openChannel)) { note in
            guard let channelId = note.userInfo?["channelId"] as? String, !channelId.isEmpty else { return }
            channelDestination = ChannelDestination(channelId: channelId)
        }
        .task(id: HistoryFetchKey(isSignedIn: auth.isSignedIn, historyState: store.settings.historyState)) {
            await loadRemoteHistory()
        }
    }

    // MARK: - Account Card Group

    private var accountSection: some View {
        Section("Account") {
            if auth.isSignedIn {
                HStack(spacing: 12) {
                    accountAvatar
                    VStack(alignment: .leading, spacing: 2) {
                        Text(auth.accountName ?? "Unknown")
                            .font(.headline)
                        if let channelName = auth.activeChannel?.name, !channelName.isEmpty {
                            Text(channelName)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)

                NavigationLink {
                    ChannelSwitcherView()
                } label: {
                    LabeledContent {
                        Text(auth.activeChannel?.name ?? "")
                    } label: {
                        Label("Channel", systemImage: AppSymbol.personRectangle)
                    }
                }
                .accessibilityIdentifier("account.channelLink")

                settingsNavigationLink

                Button(role: .destructive) {
                    auth.signOut()
                } label: {
                    Label("Sign Out", systemImage: AppSymbol.signOut)
                }
                .accessibilityIdentifier("account.signOutButton")
            } else {
                HStack(spacing: 12) {
                    #if os(tvOS)
                    let iconSize: CGFloat = 56
                    #else
                    let iconSize: CGFloat = 44
                    #endif
                    Image(systemName: AppSymbol.personCircle)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not Signed In")
                            .font(.headline)
                        Text("Sign in to sync your channels and watch history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    showSignIn = true
                } label: {
                    Label("Sign in with Google", systemImage: AppSymbol.signIn)
                }
                .accessibilityIdentifier("account.signInButton")

                settingsNavigationLink
            }
        }
    }

    private var settingsNavigationLink: some View {
        NavigationLink {
            SettingsView()
        } label: {
            Label("Settings", systemImage: AppSymbol.settings)
        }
        .accessibilityIdentifier("account.settingsButton")
    }

    private var accountAvatar: some View {
        #if os(tvOS)
        let avatarSize: CGFloat = 64
        #else
        let avatarSize: CGFloat = 44
        #endif
        return AsyncImage(url: auth.accountAvatarURL ?? auth.activeChannel?.avatarURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            case .failure, .empty:
                Image(systemName: AppSymbol.personCircle)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            @unknown default:
                Image(systemName: AppSymbol.personCircle)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: avatarSize, height: avatarSize)
        .clipShape(Circle())
    }

    // MARK: - History Card

    private var historySection: some View {
        Section {
            if store.settings.historyState == .disabled {
                Label("Watch history is disabled", systemImage: AppSymbol.clock)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("account.historyDisabled")
            } else if isLoadingHistory && historyVideos.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            } else if historyVideos.isEmpty {
                Label("No watch history yet", systemImage: AppSymbol.clock)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("account.historyEmpty")
            } else {
                historyCarousel
                NavigationLink {
                    AccountWatchHistoryView(videos: historyVideos)
                } label: {
                    LabeledContent {
                        Text("\(historyVideos.count)")
                    } label: {
                        Label("View All", systemImage: AppSymbol.clock)
                    }
                }
                .accessibilityIdentifier("account.viewAllHistoryButton")
            }
        } header: {
            Text("History")
        }
    }

    @ViewBuilder
    private var historyCarousel: some View {
        let previewVideos = Array(historyVideos.prefix(15))
        #if os(tvOS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 20) {
                ForEach(previewVideos.prefix(6)) { video in
                    VideoCardView(video: video, compact: false) {
                        selectedVideo = video
                    }
                    .frame(width: 280)
                    .accessibilityIdentifier("account.history.card.\(video.id)")
                }
            }
            .padding(.vertical, 8)
        }
        .focusSection()
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(previewVideos) { video in
                    VideoCardView(video: video, compact: false)
                        .frame(width: 200)
                        .accessibilityIdentifier("account.history.card.\(video.id)")
                        .onTapGesture {
                            openVideo(video)
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("account.historyCarousel")
        #endif
    }

    // MARK: - Helpers

    private func openVideo(_ video: Video) {
        #if os(iOS)
        playerRouter.open(video: video, api: api)
        #else
        selectedVideo = video
        #endif
    }

    private func loadRemoteHistory() async {
        guard auth.isSignedIn, store.settings.historyState == .enabled else {
            remoteHistoryVideos = []
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        if let group = try? await api.fetchHistory() {
            remoteHistoryVideos = group.videos
        }
    }
}

private struct HistoryFetchKey: Equatable {
    let isSignedIn: Bool
    let historyState: AppSettings.HistoryState
}

// MARK: - AccountWatchHistoryView

private struct AccountWatchHistoryView: View {
    let videos: [Video]

    @Environment(\.innerTubeAPI) private var api
    @Environment(SettingsStore.self) private var store
    @Environment(\.isLandscapeLayout) private var isLandscapeLayout
    #if os(iOS)
    @Environment(PlayerRouter.self) private var playerRouter
    #endif
    @State private var selectedVideo: Video?

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: videoGridColumns(store.settings, landscape: isLandscapeLayout),
                spacing: videoGridRowSpacing
            ) {
                ForEach(videos) { video in
                    #if os(tvOS)
                    VideoCardView(video: video, compact: false) {
                        selectedVideo = video
                    }
                    .accessibilityIdentifier("video.card.\(video.id)")
                    #else
                    VideoCardView(video: video, compact: false)
                        .accessibilityIdentifier("video.card.\(video.id)")
                        .onTapGesture {
                            #if os(iOS)
                            playerRouter.open(video: video, api: api)
                            #else
                            selectedVideo = video
                            #endif
                        }
                    #endif
                }
            }
            .padding()
        }
        .navigationTitle("History")
        #if !os(iOS)
        .navigationDestination(item: $selectedVideo) { video in
            PlayerView(video: video, api: api)
        }
        #endif
    }
}
