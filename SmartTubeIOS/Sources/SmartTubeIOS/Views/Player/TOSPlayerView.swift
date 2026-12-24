#if !os(tvOS)
import SwiftUI
import WebKit
import SmartTubeIOSCore
import os
#if os(iOS)
import UIKit
import AVFoundation
import AVKit
#endif

private let tosViewLog = Logger(subsystem: "com.void.smarttube.app", category: "TOSPlayer")

// MARK: - TOSPlayerView
//
// YouTube IFrame embed player (macOS + iOS). Renders YouTube's own player
// chrome (controls:1) with a SponsorBlock skip toast overlaid on top.
//
// Dismissal:
//   macOS — Esc key (.onExitCommand). No on-screen button: every placement
//            attempt collided with macOS's OS-level titlebar chrome (traffic
//            lights, sidebar-toggle) which floats above the content view's
//            z-order — SwiftUI layout cannot steer clear of it from inside.
//   iOS   — Back button (top-left). Safe on iOS: full-screen modal has no
//            OS chrome above it. Back → TOSPlayerStateStore.minimize() so
//            audio continues in TOSMiniPlayerView.
//
// Entry path (macOS):
//   MainSidebarView (RootView.swift)
//     └─ store.settings.useTOSPlayerOnMac == true
//          └─ TOSPlayerView(video:api:)
//
// Entry path (iOS):
//   PlayerRouter.open(video:api:)
//     └─ store.useTOSPlayerOnIOS == true (always, by default — no user setting)
//          └─ TOSPlayerStateStore.play(video:api:) → .landscapePlayerCover
//               └─ TOSPlayerView(video:api:)
//
// When the IFrame player returns error 101/150 (embedding disabled) or 100
// (not found), `playerError.isFatal` is true and this view calls `onFallback`
// so the caller can show the standard PlayerView instead.

public struct TOSPlayerView: View {
    public let video: Video
    /// Called when the IFrame player hits a fatal error and we must fall back
    /// to the standard AVPlayer-based PlayerView.
    public var onFallback: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(SettingsStore.self) private var store
    @Environment(AuthService.self) private var authService
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(BrowseViewModel.self) private var browseVM
    /// On macOS, the view owns the view model directly (no store — the player
    /// is a full-window overlay that is released when dismissed).
    @State private var vm: TOSPlayerViewModel
    #else
    /// On iOS, the view model is owned by TOSPlayerStateStore so it survives
    /// dismissal to mini-player. The view reads it from the environment.
    /// `tosState.vm` is optional — `stop()` sets it to nil while this view
    /// may still be mounted during a dismiss animation. `body` guards on it
    /// below and passes the unwrapped vm to all helper view-builders, so
    /// there is no force-unwrap anywhere in this file.
    @Environment(TOSPlayerStateStore.self) private var tosState
    @Environment(PlayerStateStore.self) private var playerState
    #endif

    #if os(macOS)
    /// Drives `commentsOverlay` (see moreButton's Comments row). Plain view state —
    /// mirrors PlayerView.showCommentsSheet, but doesn't need to survive
    /// minimize-to-mini-player like the vm-owned properties above.
    @State private var showCommentsSheet = false
    /// Drives `chaptersOverlay` (see moreButton's Chapters row) — same rationale as
    /// showCommentsSheet above (#10).
    @State private var showChaptersSheet = false
    /// Drives the macOS Download options sheet.
    @State private var showDownloadSheet = false
    #else
    /// Drives the iOS bottom sheet opened by `moreButton` (`tosPlayer.moreButton`).
    @State private var showMoreSheet = false
    #endif
    /// Feedback alert for "Report Incorrect Segment" (#67) on either SponsorBlock toast.
    @State private var reportSegmentAlert: DownloadAlertItem?
    /// Drives the Save to Local Favorites sheet (mix playlist or common single list).
    @State private var showFavoriteSheet = false

    #if os(iOS)
    // MARK: - Brightness/volume drag gesture state (#19)
    /// Screen brightness (left half) captured once at the start of a vertical drag,
    /// so the drag adjusts *relative* to where it began rather than jumping to an
    /// absolute value on the first touch. Reset to nil when the drag ends.
    @State private var brightnessDragStart: Float?
    /// Same idea for volume (right half) — captured from AVAudioSession.outputVolume.
    @State private var volumeDragStart: Float?
    /// One-shot request consumed by SystemVolumeControl's hidden MPVolumeView slider.
    @State private var pendingVolume: Float?
    /// Drives GestureAdjustmentHUD — nil hides it. Cleared shortly after the drag ends
    /// rather than immediately, so the final value is visible for a moment.
    @State private var gestureHUD: GestureAdjustmentInfo?
    @State private var hudDismissTask: Task<Void, Never>?
    #endif

    #if os(iOS)
    /// Controls (speed, more, transport) are hidden on initial load and auto-hide
    /// after `controlsHideDelay` seconds when shown. Video-surface taps toggle
    /// them together with the embedded player controls without changing playback.
    /// `backButtonVisible` is tracked separately so the back button is only
    /// revealed on initial appear and video-layer taps (plus auto-hide), unaffected
    /// by loading/waiting overlays or other control interactions.
    @State private var controlsVisible = false
    @State private var controlsHideTask: Task<Void, Never>? = nil
    @State private var backButtonVisible = false
    @State private var backButtonHideTask: Task<Void, Never>? = nil
    @State private var hasHiddenInitialBackButton = false
    @State private var showSuggestionsPanel = true
    private let controlsHideDelay: Double = 4

    private enum SeekPanelDirection {
        case backward
        case forward
    }

    @State private var seekPanelDirection: SeekPanelDirection?
    @State private var seekPanelSeconds: Int = 0
    @State private var seekPanelResetTask: Task<Void, Never>?

    private func handleSeekPanelTap(direction: SeekPanelDirection, vm: TOSPlayerViewModel) {
        seekPanelResetTask?.cancel()
        if seekPanelDirection != direction {
            seekPanelDirection = direction
            seekPanelSeconds = 10
        } else {
            seekPanelSeconds += 10
        }
        vm.seekRelative(direction == .forward ? 10 : -10)
        seekPanelResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                seekPanelDirection = nil
                seekPanelSeconds = 0
            }
        }
    }

    private func resetSeekPanel() {
        seekPanelResetTask?.cancel()
        seekPanelResetTask = nil
        seekPanelDirection = nil
        seekPanelSeconds = 0
    }

    private func showControls() {
        controlsHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = true }
        controlsHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(controlsHideDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) { controlsVisible = false }
        }
    }

    private func hideControls() {
        controlsHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
    }

    private func showBackButton() {
        backButtonHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { backButtonVisible = true }
        backButtonHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(controlsHideDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) { backButtonVisible = false }
        }
    }

    private func hideBackButton() {
        backButtonHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { backButtonVisible = false }
    }

    private func hideInitialBackButtonIfReadyAndPlaying(vm: TOSPlayerViewModel) {
        guard !hasHiddenInitialBackButton, vm.isReady, vm.playerState == .playing else { return }
        hasHiddenInitialBackButton = true
        hideBackButton()
    }

    private func toggleControls() {
        if controlsVisible {
            hideControls()
        } else {
            showControls()
        }
    }

    // MARK: - Brightness/volume gesture (#19)
    //
    // Left half of the screen adjusts brightness (UIScreen.main.brightness — a
    // direct, app-settable property, no special API needed); right half adjusts
    // system volume (via SystemVolumeControl's hidden MPVolumeView, the only
    // sanctioned mechanism). Both are relative to a value captured once per
    // gesture (brightnessDragStart/volumeDragStart) so a drag adjusts from
    // wherever the value currently is, rather than snapping to an absolute
    // position derived from touch coordinates.
    private func handleVerticalDrag(isLeftHalf: Bool, translationY: CGFloat, viewHeight: CGFloat) {
        if isLeftHalf {
            let start = brightnessDragStart ?? Float(UIScreen.main.brightness)
            if brightnessDragStart == nil { brightnessDragStart = start }
            let newValue = GestureAdjustmentInfo.adjustedValue(
                start: start, translationY: translationY, viewHeight: viewHeight)
            UIScreen.main.brightness = CGFloat(newValue)
            gestureHUD = GestureAdjustmentInfo(kind: .brightness, value: newValue)
        } else {
            let start = volumeDragStart ?? AVAudioSession.sharedInstance().outputVolume
            if volumeDragStart == nil { volumeDragStart = start }
            let newValue = GestureAdjustmentInfo.adjustedValue(
                start: start, translationY: translationY, viewHeight: viewHeight)
            pendingVolume = newValue
            gestureHUD = GestureAdjustmentInfo(kind: .volume, value: newValue)
        }
        hudDismissTask?.cancel()
    }

    private func endVerticalDrag() {
        brightnessDragStart = nil
        volumeDragStart = nil
        hudDismissTask?.cancel()
        hudDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { gestureHUD = nil }
        }
    }
    #endif

    public init(video: Video, api: InnerTubeAPI, onFallback: @escaping () -> Void = {}) {
        self.video = video
        self.onFallback = onFallback
        #if os(macOS)
        // startTime defaults to 0; saved position is restored asynchronously
        // in .task once the view has appeared (see body below).
        // `api` is threaded through so TOSPlayerViewModel can drive a WatchtimeTracker
        // (history/position-checkpoint parity with the standard PlayerView — see
        // TOSPlayerViewModel.saveProgress()).
        _vm = State(
            initialValue: TOSPlayerViewModel(
                videoId: video.id, title: video.title, channelId: video.channelId, channelTitle: video.channelTitle,
                thumbnailURL: video.thumbnailURL, startTime: 0, api: api))
        #endif
        // On iOS, TOSPlayerStateStore.play(video:api:) already created the vm
        // before presenting this view. Nothing to do here.
    }

    public var body: some View {
        // IMPORTANT: `.ignoresSafeArea()` must NOT be applied to this GeometryReader
        // (or anywhere in its modifier chain) — doing so makes `geo.safeAreaInsets`
        // report all-zero insets, which previously caused tosPlayer.backButton to
        // render under the status bar / Dynamic Island where XCUITest taps (and
        // real touches) never reach the SwiftUI view hierarchy. Instead, the
        // full-bleed black background and the WKWebView layer each call
        // `.ignoresSafeArea()` on themselves individually inside the ZStack below.
        // This keeps `geo.safeAreaInsets` reporting the real device insets — same
        // pattern as PlayerView+Lifecycle.swift's playerContentView and
        // PlayerControlsOverlay's `.padding(.top, max(safeAreaInsets.top, 20))`
        // (PlayerView+ControlElements).
        //
        // Why this matters here specifically: TOSPlayerView is presented as a
        // full-window ZStack overlay *inside* RootView's content view (see
        // RootView.body — `if let video = browseVM.deepLinkedVideo { TOSPlayerView(...) }`),
        // sitting alongside (not replacing) the NavigationSplitView. macOS draws the
        // window's titlebar/toolbar (traffic lights, sidebar toggle, back chevron,
        // "SmartTube" title) as OS-level chrome ABOVE the content view's z-order —
        // no amount of SwiftUI overlay/zIndex/.ignoresSafeArea() can cover it, because
        // it isn't part of the content view's layer at all. `safeAreaInsets.top` is
        // exactly the height SwiftUI reserves to avoid drawing under that chrome, so
        // anchoring topRightControls below it (instead of a flat offset that lands
        // those controls under/behind the sidebar-toggle and back-chevron controls)
        // keeps them clear of it.
        //
        // On iOS, `tosState.vm` can become nil (TOSPlayerStateStore.stop()) while
        // this view is still mounted during a dismiss-animation. Guard here and
        // render a black placeholder in that case — avoids a force-unwrap crash
        // (Crashlytics #259) in the AX-label overlay and everywhere else below.
        //
        // NOTE: there is intentionally NO on-screen back/close button here anymore —
        // every attempt at one (an "X" close button, then a back-chevron button)
        // ended up rendered in/near the OS-level titlebar chrome (traffic lights,
        // sidebar toggle) — the "strange position" complaint that kept resurfacing
        // no matter how the anchoring math was tuned, because that chrome floats
        // above the content view's z-order and isn't something SwiftUI layout can
        // reliably steer clear of from inside this view. Esc (.onExitCommand below)
        // is the dismissal path now — see its doc comment.
        #if os(iOS)
        guard let vm = tosState.vm else {
            return AnyView(Color.black.ignoresSafeArea())
        }
        #endif
        let baseContent =
            GeometryReader { geo in
                playerContent(geo: geo, vm: vm)
            }
            // Invisible AX label exposing player state for UI tests.
            // Mirrors player.titleLabel / player.probeStreamResult on PlayerView.
            // foregroundColor(.clear) keeps the text in the AX tree with a readable
            // label while being visually transparent. opacity(0/0.001) and frame(1,1)
            // both cause macOS 26 AX to return an empty label.
            .overlay(alignment: .topTrailing) {
                Text(
                    vm.playerState == .playing || vm.playerState == .buffering
                        ? "playing"
                        : vm.playerState == .paused
                            ? "paused"
                            : vm.playerState == .ended ? "ended" : "unstarted"
                )
                .foregroundColor(.clear)  // visually invisible; AX still reads text
                .font(.caption2)
                .allowsHitTesting(false)
                .accessibilityIdentifier("tosPlayer.stateLabel")
                .accessibilityHidden(false)
            }
            .onAppear {
                vm.updateSettings(store.settings)
                // #51/#78: without this, WatchtimeTracker's pings carry no auth
                // header even for signed-in users, so playback through the TOS
                // player (the iOS default since 4.6) never registers in YouTube's
                // watch history — same root cause already fixed for PlaybackViewModel
                // in PlayerView+Lifecycle.swift, never ported to TOS.
                let accessToken = authService.accessToken
                let sapisid = authService.sapisid
                Task { @MainActor in
                    await vm.prepareAuthentication(token: accessToken, sapisid: sapisid)
                    vm.startIfNeeded()
                }
                // The IFrame load is deferred to YouTubeWebPlayerView's window-ready
                // callback (see UIViewRepresentable Coordinator in this file), which
                // fires once the WKWebView is in a key window after the cover-present
                // animation has finished. Calling startIfNeededWhenWindowReady from
                // a Task @MainActor here was unreliable — the Task was being
                // cancelled by SwiftUI's re-render cycle before the sleep
                // completed. The window callback uses DispatchQueue.main.asyncAfter
                // inside the view model, which isn't subject to view-lifecycle
                // cancellation. startIfNeeded() (without "WhenWindowReady") is a
                // no-op fallback kept for safety in case the callback is missed.
                #if os(iOS)
                // Always show the back button until the video is both ready and playing;
                // once ready + playing, it hides. When expanding an already-playing
                // player, show it briefly with auto-hide.
                showControls()
                if vm.isReady && vm.playerState == .playing {
                    hasHiddenInitialBackButton = true
                    showBackButton()
                } else {
                    hasHiddenInitialBackButton = false
                    backButtonHideTask?.cancel()
                    backButtonVisible = true
                }
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
                let physicallyLandscape = UIDevice.current.orientation.isLandscape
                OrientationManager.shared.playerIsActive =
                    tosState.isLandscapeLocked || store.settings.landscapeAlwaysPlay || physicallyLandscape
                #endif
            }
            // Pause the embedded <video> element when this view leaves the hierarchy.
            //
            // On macOS: fires on Esc or fallback — always pause + checkpoint.
            //
            // On iOS: fires both on minimize (→ mini-player, audio SHOULD continue)
            // and on full stop (TOSPlayerStateStore.stop() was called). We only pause
            // when the store says we're fully stopped (.hidden); TOSPlayerStateStore
            // .minimize() intentionally does NOT pause so audio keeps playing.
            // TOSPlayerStateStore.stop() calls vm.pause() itself before releasing the vm.
            //
            // saveProgress() mirrors the standard PlayerView's vm.suspend()/vm.stop() —
            // both of which checkpoint the watch position from the same onDisappear hook
            // (see PlayerView+Lifecycle.swift). Without it, closing a TOS-played video
            // silently lost the watch position (resume-from-last-position and "continue
            // watching"/history never worked for TOS sessions — see WatchtimeTracker).
            .onDisappear {
                #if os(iOS)
                controlsHideTask?.cancel()
                backButtonHideTask?.cancel()
                resetSeekPanel()
                UIDevice.current.endGeneratingDeviceOrientationNotifications()
                OrientationManager.shared.playerIsActive = false
                // On iOS, only pause when fully stopped — not when minimizing to mini-player.
                // TOSPlayerStateStore.stop() already calls vm.pause() + vm.saveProgress()
                // before releasing the vm, so we only log here in that case.
                guard tosState.presentation == .hidden else {
                    tosViewLog.notice(
                        "[TOSPlayerView] onDisappear — minimizing to mini-player, audio continues (videoId=\(self.video.id, privacy: .public))"
                    )
                    return
                }
                vm.cancel()
                tosViewLog.notice(
                    "[TOSPlayerView] onDisappear — fully stopped (videoId=\(self.video.id, privacy: .public)) — stop() already paused & checkpointed"
                )
                #else
                tosViewLog.notice(
                    "[TOSPlayerView] onDisappear — videoId=\(self.video.id, privacy: .public) playerState=\(String(describing: vm.playerState), privacy: .public) currentTime=\(vm.currentTime, format: .fixed(precision: 1))s — pausing & checkpointing"
                )
                vm.pause()
                vm.saveProgress()
                #endif
            }
            #if os(macOS)
        // Esc key closes the player. This is the ONLY dismissal path on macOS — every
        // on-screen back/close button tried so far ("X", then a back-chevron)
        // ended up rendered on/near the OS-level titlebar chrome (traffic lights,
        // sidebar toggle, native back chevron) no matter how its position was
        // anchored, because that chrome floats above the content view's z-order —
        // SwiftUI layout from inside this view simply can't steer reliably clear
        // of it. TOSPlayerView is presented as a conditional full-window overlay
        // (RootView: `if let video = browseVM.deepLinkedVideo`), not pushed onto a
        // NavigationStack, so the window's own titlebar "Back" chevron belongs to
        // the browse content underneath and does not affect this overlay at all —
        // Esc is genuinely the only way in.
        .onExitCommand {
            browseVM.deepLinkedVideo = nil
            dismiss()
        }
        #endif
        // Restore saved watch position asynchronously.
        // We seek once the player reports .playing or .paused (i.e. after onReady fires)
        // so the IFrame API is ready to accept seekTo() calls.
        .task {
            let saved = await VideoStateStore.shared.state(for: video.id)?.position ?? 0
            guard saved > 1 else { return }
            // Poll briefly for player readiness before seeking.
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard vm.isReady else { continue }
                vm.seekTo(saved)
                return
            }
        }
        // Watch for fatal IFrame errors → fall back to standard player.
        // Do NOT clear deepLinkedVideo here — RootView uses tosPlayerFallbackVideoId
        // (set by onFallback()) to switch from TOSPlayerView to PlayerView while
        // keeping deepLinkedVideo set so the standard player can open the same video.
        .onChange(of: vm.playerError) { _, error in
            guard let error else { return }
            tosViewLog.notice("[TOSPlayerView] playerError=\(String(describing: error)) isFatal=\(error.isFatal)")
            guard error.isFatal else { return }
            tosViewLog.notice("[TOSPlayerView] ⚠️ fatal error — triggering fallback to standard player")
            onFallback()
        }
        .onChange(of: vm.videoId) { _, _ in
            handleVideoChange()
        }
        #if os(iOS)
        .onChange(of: vm.isReady) { _, _ in
            hideInitialBackButtonIfReadyAndPlaying(vm: vm)
        }
        .onChange(of: vm.playerState) { _, _ in
            hideInitialBackButtonIfReadyAndPlaying(vm: vm)
        }
        .onChange(of: vm.surfaceTapRevision) { _, _ in
            if vm.surfaceTapControlsVisible {
                showControls()
                showBackButton()
            } else {
                hideControls()
                hideBackButton()
            }
        }
        .onChange(of: vm.openSettingsSheetRevision) { _, _ in
            showMoreSheet = true
        }
        .onChange(of: vm.toggleFullscreenRevision) { _, _ in
            tosState.isLandscapeLocked.toggle()
        }
        // Keep landscape advertised to UIKit in sync with physical rotation, the
        // shared "Landscape Always Play" setting, and the lock button — mirrors
        // PlayerView+Lifecycle.swift's identical orientation-sync modifiers.
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            let orientation = UIDevice.current.orientation
            guard orientation.isValidInterfaceOrientation else { return }
            OrientationManager.shared.playerIsActive =
                tosState.isLandscapeLocked || store.settings.landscapeAlwaysPlay || orientation.isLandscape
        }
        .onChange(of: store.settings.landscapeAlwaysPlay) { _, alwaysLandscape in
            OrientationManager.shared.playerIsActive = tosState.isLandscapeLocked || alwaysLandscape
        }
        .onChange(of: tosState.isLandscapeLocked) { _, isLocked in
            OrientationManager.shared.playerIsActive = isLocked || store.settings.landscapeAlwaysPlay
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            vm.handleForeground()
        }
        #endif
        let withSheets = withPresentedSheets(baseContent, vm: vm)
        return AnyView(
            withSheets
                .onReceive(NotificationCenter.default.publisher(for: .pauseAllOnlinePlayers)) { _ in
                    vm.pause()
                }
                #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: .openChannel)) { _ in
                tosState.minimize()
            }
                #endif
                .tint(store.settings.accentColor.color)
                .preferredColorScheme(store.settings.themeName.colorScheme)
        )
    }

    @ViewBuilder
    private func withPresentedSheets<Content: View>(_ content: Content, vm: TOSPlayerViewModel) -> some View {
        content
            #if os(iOS)
        .sheet(isPresented: $showMoreSheet) {
            moreSheet(vm: vm)
            .tint(store.settings.accentColor.color)
            .preferredColorScheme(store.settings.themeName.colorScheme)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
            #else
        .sheet(isPresented: $showDownloadSheet) {
            NavigationStack {
                TOSDownloadOptionsView(video: video, api: vm.api)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showDownloadSheet = false }
                    }
                }
            }
            .frame(minWidth: 420, minHeight: 480)
            .tint(store.settings.accentColor.color)
            .preferredColorScheme(store.settings.themeName.colorScheme)
        }
            #endif
            .alert(item: $reportSegmentAlert) { item in
                Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("OK")))
            }
            .sheet(isPresented: $showFavoriteSheet) {
                SaveLocalFavoriteSheet(
                    video: currentPlayingVideo(vm: vm),
                    relatedVideos: vm.relatedVideos
                )
                .tint(store.settings.accentColor.color)
                .preferredColorScheme(store.settings.themeName.colorScheme)
                #if os(iOS)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                #else
                .frame(minWidth: 420, minHeight: 440)
                #endif
            }
    }

    @ViewBuilder
    private func playerContent(geo: GeometryProxy, vm: TOSPlayerViewModel) -> some View {
        #if os(iOS)
        let isPortrait = geo.size.height > geo.size.width
        let showPanel = isPortrait || showSuggestionsPanel
        let playerWidth = (!isPortrait && showPanel) ? geo.size.width * 2 / 3 : geo.size.width
        let containerLayout =
            isPortrait
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        #else
        let isPortrait = false
        let containerLayout = AnyLayout(VStackLayout(spacing: 0))
        #endif
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            containerLayout {
                playerSurface(
                    geo: geo,
                    isPortrait: isPortrait,
                    playerWidth: {
                        #if os(iOS)
                        return playerWidth
                        #else
                        return geo.size.width
                        #endif
                    }(),
                    vm: vm
                )
                #if os(iOS)
                .frame(
                    width: isPortrait ? nil : playerWidth,
                    height: isPortrait ? geo.size.height / 3 : nil
                )
                .frame(
                    maxWidth: isPortrait ? .infinity : playerWidth,
                    maxHeight: isPortrait ? geo.size.height / 3 : .infinity
                )
                #else
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
                .clipped()

                #if os(iOS)
                if showPanel {
                    suggestionsSection(vm: vm, isPortrait: isPortrait)
                        .frame(width: isPortrait ? nil : geo.size.width - playerWidth)
                        .frame(
                            maxWidth: isPortrait ? .infinity : geo.size.width - playerWidth,
                            maxHeight: .infinity
                        )
                }
                #endif
            }

            #if os(macOS)
            if showCommentsSheet {
                commentsOverlay(vm: vm)
                    .zIndex(100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.easeOut(duration: 0.2), value: showCommentsSheet)
            }

            if showChaptersSheet {
                chaptersOverlay(vm: vm)
                    .zIndex(100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.easeOut(duration: 0.2), value: showChaptersSheet)
            }
            #endif
        }
    }

    @ViewBuilder
    private func playerSurface(
        geo: GeometryProxy,
        isPortrait: Bool,
        playerWidth: CGFloat,
        vm: TOSPlayerViewModel
    ) -> some View {
        ZStack(alignment: .topLeading) {
            YouTubeWebPlayerView(
                webView: vm.webView,
                onWindowReady: { [weak vm] in
                    vm?.startIfNeededWhenWindowReady()
                }
            )
            .ignoresSafeArea(.all, edges: isPortrait ? [] : .vertical)

            #if os(iOS)
            if !vm.isReady {
                ZStack {
                    Color.black
                        .ignoresSafeArea(.all, edges: isPortrait ? [] : .vertical)
                    ProgressView()
                        .tint(.white)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleControls()
                }
                .accessibilityHidden(true)
            }
            #endif

            #if os(macOS)
            topRightControls(topInset: geo.safeAreaInsets.top, vm: vm)
            #endif

            #if os(iOS)
            TOSSwipeNavigationOverlay(
                onSwipeLeft: { vm.playNext() },
                onSwipeRight: { vm.playPrevious() },
                onVerticalDragChanged: { isLeftHalf, translationY, viewHeight in
                    handleVerticalDrag(
                        isLeftHalf: isLeftHalf, translationY: translationY, viewHeight: viewHeight)
                },
                onVerticalDragEnded: {
                    endVerticalDrag()
                },
                onEdgeSwipeExit: {
                    tosState.stop()
                },
                isEnabled: !showMoreSheet && !showFavoriteSheet,
                verticalActivationFraction: isPortrait ? 0.25 : 0.75
            )
            .ignoresSafeArea(.all, edges: isPortrait ? [] : .all)
            .accessibilityHidden(true)

            if let gestureHUD {
                GestureAdjustmentHUD(info: gestureHUD)
                    .transition(.opacity)
            }

            SystemVolumeControl(pendingVolume: $pendingVolume)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            seekPanelsOverlay(width: playerWidth, vm: vm)

            backButton(vm: vm)
                .opacity(backButtonVisible ? 1 : 0)
                .allowsHitTesting(backButtonVisible)

            if !isPortrait && !showSuggestionsPanel {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        showSuggestionsButton()
                    }
                }
                .padding(.bottom, 12)
                .padding(.trailing, 12)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
            }

            centerTransportControls(vm: vm)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
            #endif

            if let seg = vm.currentToastSegment {
                sponsorToast(for: seg, vm: vm)
            }

            if let seg = vm.recentAutoSkip {
                undoAutoSkipToast(for: seg, vm: vm)
            }
        }
    }

    #if os(iOS)
    // MARK: - Back button (iOS only)
    //
    // Calls tosState.minimize() so audio continues in TOSMiniPlayerView —
    // unlike macOS's Esc which fully stops.
    //
    // Positioning: this view is placed inside the GeometryReader/ZStack in
    // `body`, which does NOT call `.ignoresSafeArea()` on itself — only the
    // full-bleed background and WKWebView layers opt out individually. That
    // means SwiftUI already constrains this view's layout to the safe area:
    // its origin (0,0) starts AT the safe-area boundary (i.e. just below the
    // status bar / Dynamic Island), with the inset amount reported separately
    // via `geo.safeAreaInsets`. A plain `.padding(.top, 8)` therefore lands
    // 8pt below the status bar — adding `geo.safeAreaInsets.top` on top of
    // that (as a previous version of this code did) double-counts the inset
    // and pushes the button ~60pt further down than intended, into the row
    // where the IFrame player's own channel-info overlay sits — which is the
    // "back button is too low and doesn't work" regression reported on-device.
    private func backButton(vm: TOSPlayerViewModel) -> some View {
        VStack {
            // Tighter spacing/padding than usual (4pt gaps, 9pt circle padding) —
            // with 4 items in this row (back, speed, more, lock) the wider defaults
            // pushed far enough right to crowd into the IFrame's own native
            // top-right icons (volume/CC/settings gear), especially on narrower
            // screens. This keeps the whole cluster more compact so there's a
            // visible gap before YouTube's own controls start.
            HStack(spacing: 4) {
                Button {
                    tosState.minimize()
                } label: {
                    Image(systemName: AppSymbol.chevronLeft)
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.4))
                        .clipShape(Circle())
                }
                .accessibilityIdentifier("tosPlayer.backButton")

                Spacer()

                Button {
                    showMoreSheet = true
                } label: {
                    Image(systemName: AppSymbol.settings)
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(.black.opacity(0.4))
                        .clipShape(Circle())
                }
                .accessibilityIdentifier("tosPlayer.settingsButton")
                .accessibilityLabel("Settings")

                if store.settings.pipEnabled, AVPictureInPictureController.isPictureInPictureSupported() {
                    Button {
                        switchToAVPlayerForPiP(vm: vm)
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .padding(9)
                            .background(.black.opacity(0.4))
                            .clipShape(Circle())
                    }
                    .accessibilityIdentifier("tosPlayer.pipButton")
                    .accessibilityLabel("Picture in Picture")
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)

            // Skip ±seconds + prev/next — a second row rather than crowding them into
            // the row above (already at 4 items, see its own comment), and kept in the
            // upper portion of the screen so it can never overlap YouTube's own bottom
            // scrubber/controls (#140, #141). The underlying seek/navigation logic
            // already existed (double-tap-seek via the standard player's seekRelative
            // pattern, and playNext()/playPrevious() already backing the swipe gesture
            // below) — these are just a discoverable, tappable equivalent.
            Spacer()
        }
    }

    private func switchToAVPlayerForPiP(vm: TOSPlayerViewModel) {
        let targetVideo = video
        vm.pause()
        vm.saveProgress()
        playerState.pendingAutoStartPiP = true
        tosState.stop()
        Task { @MainActor in
            // Wait for LandscapePresenter's fullScreen dismiss animation to finish
            // before presenting PlayerView's cover so UIKit's presentation guard succeeds.
            try? await Task.sleep(for: .milliseconds(450))
            playerState.play(video: targetVideo)
        }
    }

    private func showSuggestionsButton() -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showSuggestionsPanel = true
            }
            showControls()
        } label: {
            Image(systemName: AppSymbol.listBullet)
                .font(.title2)
                .foregroundStyle(.white)
                .padding(9)
                .background(.black.opacity(0.4))
                .clipShape(Circle())
        }
        .accessibilityIdentifier("tosPlayer.showSuggestionsButton")
        .accessibilityLabel("Show list")
    }

    private func centerTransportControls(vm: TOSPlayerViewModel) -> some View {
        let isPlayingOrBuffering = vm.playerState == .playing || vm.playerState == .buffering
        return HStack(spacing: 48) {
            secondaryControlButton(symbol: "backward.end.fill", isEnabled: vm.hasPrevious) {
                vm.playPrevious()
                showControls()
            }
            .accessibilityIdentifier("tosPlayer.previousButton")

            if vm.isReady {
                Button {
                    if isPlayingOrBuffering {
                        vm.pause()
                    } else {
                        vm.play()
                    }
                    showControls()
                } label: {
                    Image(systemName: isPlayingOrBuffering ? "pause.fill" : "play.fill")
                        .font(.title)
                        .foregroundStyle(.white)
                        .padding(14)
                        .background(.black.opacity(0.4))
                        .clipShape(Circle())
                }
                .accessibilityIdentifier("tosPlayer.playPauseButton")
                .accessibilityLabel(isPlayingOrBuffering ? "Pause" : "Play")
            }

            secondaryControlButton(symbol: "forward.end.fill", isEnabled: vm.hasNext) {
                vm.playNext()
                showControls()
            }
            .accessibilityIdentifier("tosPlayer.nextButton")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func seekPanelsOverlay(width: CGFloat, vm: TOSPlayerViewModel) -> some View {
        let panelWidth = max(width * 0.28, 72)
        return HStack(spacing: 0) {
            seekPanel(
                direction: .backward,
                symbol: "gobackward",
                prefix: "-",
                panelWidth: panelWidth,
                vm: vm
            )
            .accessibilityIdentifier("tosPlayer.leftSeekPanel")

            Spacer(minLength: 0)

            seekPanel(
                direction: .forward,
                symbol: "goforward",
                prefix: "+",
                panelWidth: panelWidth,
                vm: vm
            )
            .accessibilityIdentifier("tosPlayer.rightSeekPanel")
        }
        .padding(.top, 56)
        .padding(.bottom, 52)
    }

    private func seekPanel(
        direction: SeekPanelDirection,
        symbol: String,
        prefix: String,
        panelWidth: CGFloat,
        vm: TOSPlayerViewModel
    ) -> some View {
        let isActive = seekPanelDirection == direction && seekPanelSeconds > 0
        return DoubleTapPassthroughOverlay(isEnabled: !showMoreSheet && !showFavoriteSheet) {
            handleSeekPanelTap(direction: direction, vm: vm)
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .overlay {
            if isActive {
                VStack(spacing: 4) {
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                    Text("\(prefix)\(seekPanelSeconds)s")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private func secondaryControlButton(
        symbol: String, isEnabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.white)
                .padding(9)
                .background(.black.opacity(0.4))
                .clipShape(Circle())
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }

    // MARK: - Suggestions list (iOS only)

    private func suggestionsSection(vm: TOSPlayerViewModel, isPortrait: Bool) -> some View {
        let effectiveColorScheme = store.settings.themeName.colorScheme ?? colorScheme
        return VStack(alignment: .leading, spacing: 0) {
            if !vm.videoTitle.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    if !isPortrait {
                        closeSuggestionsButton()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.videoTitle)
                            .font(.headline)
                            .lineLimit(2)
                        if !vm.channelTitle.isEmpty {
                            Button {
                                guard let cid = vm.channelId, !cid.isEmpty else { return }
                                NotificationCenter.default.post(
                                    name: .openChannel,
                                    object: nil,
                                    userInfo: ["channelId": cid, "channelTitle": vm.channelTitle]
                                )
                            } label: {
                                Text(vm.channelTitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .disabled(vm.channelId == nil || vm.channelId?.isEmpty == true)
                            .accessibilityIdentifier("tosPlayer.channelName")
                        }
                    }
                    Spacer(minLength: 0)
                    favoriteButton(vm: vm, compact: true)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                Divider()
            }

            HStack(spacing: 8) {
                if !isPortrait && vm.videoTitle.isEmpty {
                    closeSuggestionsButton()
                }
                Text("Up Next")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if vm.relatedVideos.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                RelatedVideosView(videos: vm.relatedVideos, currentVideoId: vm.videoId) { selected in
                    tosState.play(video: selected, api: vm.api, preservedRelatedVideos: vm.relatedVideos)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            (effectiveColorScheme == .dark ? Color.black : Color.white)
                .ignoresSafeArea(edges: isPortrait ? .bottom : [.top, .bottom, .trailing])
        }
        .accessibilityIdentifier("tosPlayer.suggestionsList")
    }

    private func closeSuggestionsButton() -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showSuggestionsPanel = false
            }
        } label: {
            Image(systemName: AppSymbol.xmark)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(6)
                .background(.secondary.opacity(0.15), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tosPlayer.closeSuggestionsButton")
        .accessibilityLabel("Close list")
    }
    #endif

    // MARK: - Top-right control cluster (speed + more)
    //
    // Both rendered as native macOS `Menu`s rather than the standard player's custom
    // overlay+backdrop pickers / more-menu sheet: controls:1 leaves no "more menu"
    // affordance to anchor a picker sheet from, and a Menu needs no new
    // dismissal/animation/focus state of its own — it's the idiomatic macOS control
    // for "pick one of a short list", and a `Menu`-of-`Menu`s is itself a minimal,
    // zero-new-state stand-in for the "more menu" the architecture analysis flagged
    // as a prerequisite for richer transfers (queue, captions, description, etc.) —
    // this is the lightest possible version of that affordance, available today
    // without waiting on the controls:0 fork.
    #if os(macOS)
    private func topRightControls(topInset: CGFloat, vm: TOSPlayerViewModel) -> some View {
        HStack(spacing: 8) {
            Spacer()
            favoriteButton(vm: vm)
            moreButton(vm: vm)
            speedButton(vm: vm)
        }
        .padding(.top, max(topInset, 16))
        .padding(.trailing, 16)
    }
    #endif

    private func favoriteButton(vm: TOSPlayerViewModel, compact: Bool = false) -> some View {
        let isFavorite = LocalFavoritePlaylistStore.shared.isFavorite(vm.videoId)
        return Button {
            showFavoriteSheet = true
        } label: {
            Image(systemName: isFavorite ? AppSymbol.heartFill : AppSymbol.heart)
                #if os(iOS)
            .font(compact ? .title3.weight(.semibold) : .title2)
            .foregroundStyle(isFavorite ? .red : (compact ? .secondary : .white))
            .padding(compact ? 10 : 9)
            .frame(minWidth: compact ? 40 : nil, minHeight: compact ? 40 : nil)
            .background(compact ? AnyShapeStyle(.secondary.opacity(0.15)) : AnyShapeStyle(.black.opacity(0.4)))
            .clipShape(Circle())
                #else
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isFavorite ? .red : .white)
            .padding(9)
            .background(.ultraThinMaterial, in: Circle())
                #endif
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("tosPlayer.favoriteButton")
        .accessibilityLabel(isFavorite ? "Saved in Favorites" : "Save to Favorites")
    }

    private func handleVideoChange() {
        dismissPresentedUI()
        #if os(iOS)
        resetSeekPanel()
        showControls()
        let physicallyLandscape = UIDevice.current.orientation.isLandscape
        OrientationManager.shared.playerIsActive =
            tosState.isLandscapeLocked || store.settings.landscapeAlwaysPlay || physicallyLandscape
        #endif
    }

    private func dismissPresentedUI() {
        showFavoriteSheet = false
        reportSegmentAlert = nil
        #if os(iOS)
        showMoreSheet = false
        #else
        showCommentsSheet = false
        showChaptersSheet = false
        showDownloadSheet = false
        #endif
    }

    private func currentPlayingVideo(vm: TOSPlayerViewModel) -> Video {
        Video(
            id: vm.videoId,
            title: vm.videoTitle.isEmpty ? video.title : vm.videoTitle,
            channelTitle: vm.channelTitle.isEmpty ? video.channelTitle : vm.channelTitle,
            channelId: vm.channelId ?? video.channelId,
            thumbnailURL: vm.thumbnailURL ?? video.thumbnailURL,
            duration: vm.duration > 0 ? vm.duration : video.duration,
            isLive: video.isLive,
            isShort: video.isShort
        )
    }

    /// Transferred from PlayerView+PickerOverlays.speedPickerOverlay — same source of
    /// truth (`AppSettings.availableSpeeds` / `store.settings.playbackSpeed`) and the
    /// same JS-bridge call (`vm.setPlaybackRate`). The displayed speed is
    /// `store.settings.playbackSpeed` (the user's selection) — `stateDetectionJS` has
    /// no `ratechange` listener, so there is no live rate to read back from the player.
    private func speedButton(vm: TOSPlayerViewModel) -> some View {
        Menu {
            ForEach(AppSettings.availableSpeeds, id: \.self) { speed in
                Button {
                    store.settings.playbackSpeed = speed
                    vm.setPlaybackRate(speed)
                } label: {
                    if abs(store.settings.playbackSpeed - speed) < 0.01 {
                        Label(speedLabel(for: speed), systemImage: "checkmark")
                    } else {
                        Text(speedLabel(for: speed))
                    }
                }
            }
        } label: {
            Text(speedLabel(for: store.settings.playbackSpeed))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("tosPlayer.speedButton")
        .accessibilityLabel("Playback speed")
    }

    private func speedLabel(for speed: Double) -> String {
        speed == 1.0 ? "Normal (1\u{d7})" : String(format: "%.2g\u{d7}", speed)
    }

    // MARK: - More menu (Like/Dislike, Sleep Timer, Share, Comments)
    //
    // Transfer of self-contained, AVPlayer-independent standard-player features
    // that previously had zero presence in TOS:
    //   • Like/Dislike  — PlaybackViewModel+LikeDislike.swift: pure InnerTubeAPI calls
    //                     with optimistic update + rollback. Gated on sign-in, mirroring
    //                     moreMenuLikeDislikeRow's `if authService.isSignedIn` guard.
    //   • Sleep Timer   — PlaybackViewModel+SleepTimer.swift: schedules a Task that
    //                     calls player.pause(); TOS only needed vm.pause() to slot in.
    //   • Share         — pure metadata (no player dependency at all).
    //   • Comments      — PlayerView+Overlays.swift's commentsOverlay/loadComments:
    //                     pure InnerTubeAPI fetch, rendered via the shared
    //                     CommentRowView (PlayerView+AuxViews.swift).
    private func moreButton(vm: TOSPlayerViewModel) -> some View {
        #if os(iOS)
        Button {
            showMoreSheet = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(9)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("tosPlayer.moreButton")
        .accessibilityLabel("More")
        #else
        Menu {
            if authService.isSignedIn {
                Button {
                    vm.like()
                } label: {
                    Label(
                        vm.likeStatus == .like ? "Liked" : "Like",
                        systemImage: vm.likeStatus == .like ? "hand.thumbsup.fill" : "hand.thumbsup")
                }
                .accessibilityIdentifier("tosPlayer.moreMenu.likeRow")

                Button {
                    vm.dislike()
                } label: {
                    Label(
                        vm.likeStatus == .dislike ? "Disliked" : "Dislike",
                        systemImage: vm.likeStatus == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                }
                .accessibilityIdentifier("tosPlayer.moreMenu.dislikeRow")

                Divider()
            }

            Menu {
                Button {
                    vm.setSleepTimer(minutes: nil)
                } label: {
                    if vm.sleepTimerMinutes == nil {
                        Label("Off", systemImage: "checkmark")
                    } else {
                        Text("Off")
                    }
                }
                ForEach(PlaybackViewModel.sleepTimerOptions, id: \.self) { mins in
                    Button {
                        vm.setSleepTimer(minutes: mins)
                    } label: {
                        if vm.sleepTimerMinutes == mins {
                            Label("\(mins) minutes", systemImage: "checkmark")
                        } else {
                            Text("\(mins) minutes")
                        }
                    }
                }
            } label: {
                Label(sleepTimerLabel(vm: vm), systemImage: "moon.zzz")
            }
            .accessibilityIdentifier("tosPlayer.moreMenu.sleepTimerRow")

            if let url = video.shareURL {
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("tosPlayer.moreMenu.shareRow")
            }

            Button {
                showDownloadSheet = true
            } label: {
                Label("Download", systemImage: AppSymbol.download)
            }
            .accessibilityIdentifier("tosPlayer.moreMenu.downloadRow")

            Button {
                showCommentsSheet = true
                vm.loadComments()
            } label: {
                Label("Comments", systemImage: "bubble.left.and.bubble.right")
            }
            .accessibilityIdentifier("tosPlayer.moreMenu.commentsRow")

            if !vm.chapters.isEmpty {
                Button {
                    showChaptersSheet = true
                } label: {
                    Label("Chapters", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("tosPlayer.moreMenu.chaptersRow")
            }

            Button {
                store.settings.loopEnabled.toggle()
            } label: {
                if store.settings.loopEnabled {
                    Label("Loop", systemImage: "checkmark")
                } else {
                    Text("Loop")
                }
            }
            .accessibilityIdentifier("tosPlayer.moreMenu.loopRow")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(9)
                .background(.ultraThinMaterial, in: Circle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityIdentifier("tosPlayer.moreButton")
        .accessibilityLabel("More")
        #endif
    }

    #if os(iOS)
    private func moreSheet(vm: TOSPlayerViewModel) -> some View {
        NavigationStack {
            List {
                if authService.isSignedIn {
                    Section {
                        Button {
                            vm.like()
                        } label: {
                            Label(
                                vm.likeStatus == .like ? "Liked" : "Like",
                                systemImage: vm.likeStatus == .like ? "hand.thumbsup.fill" : "hand.thumbsup")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.likeRow")

                        Button {
                            vm.dislike()
                        } label: {
                            Label(
                                vm.likeStatus == .dislike ? "Disliked" : "Dislike",
                                systemImage: vm.likeStatus == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.dislikeRow")
                    }
                }

                Section {
                    if !vm.availableQualities.isEmpty {
                        Picker(
                            selection: Binding(
                                get: { vm.selectedQuality },
                                set: { vm.setQuality($0) }
                            )
                        ) {
                            ForEach(vm.availableQualities, id: \.self) { quality in
                                Text(qualityLabel(for: quality)).tag(quality)
                            }
                        } label: {
                            Label("Quality", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.qualityRow")
                    }

                    if !vm.availableCaptions.isEmpty {
                        Picker(
                            selection: Binding(
                                get: { vm.selectedCaptionCode },
                                set: { vm.setCaption(languageCode: $0) }
                            )
                        ) {
                            Text("Off").tag("")
                            ForEach(vm.availableCaptions) { track in
                                Text(track.displayName).tag(track.languageCode)
                            }
                        } label: {
                            Label("Captions", systemImage: "captions.bubble")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.captionsRow")
                    }

                    Picker(
                        selection: Binding(
                            get: { store.settings.playbackSpeed },
                            set: { newSpeed in
                                store.settings.playbackSpeed = newSpeed
                                vm.setPlaybackRate(newSpeed)
                            }
                        )
                    ) {
                        ForEach(AppSettings.availableSpeeds, id: \.self) { speed in
                            Text(speedLabel(for: speed)).tag(speed)
                        }
                    } label: {
                        Label("Playback Speed", systemImage: "gauge.with.needle")
                    }
                    .accessibilityIdentifier("tosPlayer.speedButton")

                    Picker(
                        selection: Binding(
                            get: { vm.sleepTimerMinutes },
                            set: { vm.setSleepTimer(minutes: $0) }
                        )
                    ) {
                        Text("Off").tag(Int?.none)
                        ForEach(PlaybackViewModel.sleepTimerOptions, id: \.self) { mins in
                            Text("\(mins) minutes").tag(Int?.some(mins))
                        }
                    } label: {
                        Label(sleepTimerLabel(vm: vm), systemImage: "moon.zzz")
                    }
                    .accessibilityIdentifier("tosPlayer.moreMenu.sleepTimerRow")

                    Toggle(
                        isOn: Binding(
                            get: { store.settings.loopEnabled },
                            set: { store.settings.loopEnabled = $0 }
                        )
                    ) {
                        Label("Loop", systemImage: "repeat")
                    }
                    .accessibilityIdentifier("tosPlayer.moreMenu.loopRow")
                }

                Section {
                    NavigationLink {
                        Group {
                            if vm.comments.isLoading {
                                ProgressView()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if vm.comments.comments.isEmpty {
                                ContentUnavailableView(
                                    "No Comments",
                                    systemImage: "bubble.left.and.bubble.right",
                                    description: Text("No comments available.")
                                )
                            } else {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 12) {
                                        ForEach(vm.comments.comments) { comment in
                                            CommentRowView(comment: comment)
                                        }
                                    }
                                    .padding()
                                }
                            }
                        }
                        .navigationTitle("Comments")
                        .navigationBarTitleDisplayMode(.inline)
                        .onAppear { vm.loadComments() }
                    } label: {
                        Label("Comments", systemImage: "bubble.left.and.bubble.right")
                    }
                    .accessibilityIdentifier("tosPlayer.moreMenu.commentsRow")

                    if !vm.chapters.isEmpty {
                        NavigationLink {
                            List(vm.chapters) { chapter in
                                Button {
                                    vm.seekTo(chapter.startTime)
                                    showMoreSheet = false
                                } label: {
                                    HStack {
                                        Text(chapter.title)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(formatDuration(chapter.startTime))
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                .accessibilityIdentifier("tosPlayer.chaptersOverlay.chapter.\(chapter.id)")
                            }
                            .navigationTitle("Chapters")
                            .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            Label("Chapters", systemImage: "list.bullet.rectangle")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.chaptersRow")
                    }

                    if let url = video.shareURL {
                        ShareLink(item: url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("tosPlayer.moreMenu.shareRow")
                    }

                    NavigationLink {
                        TOSDownloadOptionsView(video: video, api: vm.api)
                    } label: {
                        Label("Download", systemImage: AppSymbol.download)
                    }
                    .accessibilityIdentifier("tosPlayer.moreMenu.downloadRow")
                }
            }
            .navigationTitle("Options")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { vm.refreshPlayerOptions() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showMoreSheet = false }
                }
            }
        }
    }

    private func qualityLabel(for quality: String) -> String {
        switch quality {
        case "highres": return "4320p"
        case "hd2160": return "2160p"
        case "hd1440": return "1440p"
        case "hd1080": return "1080p"
        case "hd720": return "720p"
        case "large": return "480p"
        case "medium": return "360p"
        case "small": return "240p"
        case "tiny": return "144p"
        case "auto", "default": return "Auto"
        default: return quality
        }
    }
    #endif

    private func sleepTimerLabel(vm: TOSPlayerViewModel) -> String {
        guard let minutes = vm.sleepTimerMinutes else { return "Sleep Timer" }
        return "Sleep Timer (\(minutes)m)"
    }

    #if os(macOS)
    // MARK: - Comments overlay
    //
    // Transferred from PlayerView+Overlays.commentsOverlay — same dim-backdrop +
    // bottom-sheet layout and the same shared CommentRowView. tvOS-only bits
    // (focusScope/.onExitCommand) are dropped: TOSPlayerView is `!os(tvOS)`.
    private func commentsOverlay(vm: TOSPlayerViewModel) -> some View {
        CommentsOverlayView(
            comments: vm.comments.comments,
            isLoading: vm.comments.isLoading,
            onDismiss: { showCommentsSheet = false },
            accessibilityId: "tosPlayer.commentsOverlay"
        )
    }

    // MARK: - Chapters overlay
    //
    // #10 (closes #68, #105): the TOS player embeds YouTube's own IFrame page
    // directly rather than the IFrame JS API, so SmartTube has no control over —
    // and can't add markers to — the embed's own scrub bar. This overlay is the
    // native equivalent: a tap-to-jump list, seeking via vm.seekTo (a plain
    // `video.currentTime = X` JS assignment, not a user-activation-gated API).
    private func chaptersOverlay(vm: TOSPlayerViewModel) -> some View {
        ChaptersOverlayView(
            chapters: vm.chapters,
            onSelect: { chapter in
                vm.seekTo(chapter.startTime)
                showChaptersSheet = false
            },
            onDismiss: { showChaptersSheet = false },
            accessibilityId: "tosPlayer.chaptersOverlay"
        )
    }
    #endif

    // MARK: - SponsorBlock toast

    private func sponsorToast(for segment: SponsorSegment, vm: TOSPlayerViewModel) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Spacer()
                reportSegmentButton(segment, vm: vm)
                Button {
                    vm.seekTo(segment.end)
                    vm.currentToastSegment = nil
                } label: {
                    Label(skipLabel(for: segment.category), systemImage: "forward.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.trailing, 20)
            .padding(.bottom, 60)
        }
        .accessibilityIdentifier("tosPlayer.skipToast")
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(.easeInOut(duration: 0.2), value: vm.currentToastSegment?.start)
    }

    /// #20: shown briefly after an auto-skip (as opposed to `sponsorToast`, which is
    /// the manual tap-to-skip prompt for showToast-configured categories). Tapping
    /// seeks back into the segment via `vm.undoAutoSkip()`.
    private func undoAutoSkipToast(for segment: SponsorSegment, vm: TOSPlayerViewModel) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Spacer()
                reportSegmentButton(segment, vm: vm)
                Button {
                    vm.undoAutoSkip()
                } label: {
                    Label("\(skippedLabel(for: segment.category)) — Undo", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.trailing, 20)
            .padding(.bottom, 60)
        }
        .accessibilityIdentifier("tosPlayer.undoAutoSkipToast")
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(.easeInOut(duration: 0.2), value: vm.recentAutoSkip?.start)
    }

    /// Small "flag" icon button shared by both SponsorBlock toasts (#67).
    private func reportSegmentButton(_ segment: SponsorSegment, vm: TOSPlayerViewModel) -> some View {
        Button {
            reportSegment(segment, vm: vm)
        } label: {
            Image(systemName: "flag")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(8)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Report Incorrect Segment", bundle: .module))
        .accessibilityIdentifier("tosPlayer.reportSegmentButton")
    }

    /// #67: submits a downvote to SponsorBlock for this segment and shows a brief
    /// confirmation. Wired from both sponsorToast and undoAutoSkipToast's report button.
    private func reportSegment(_ segment: SponsorSegment, vm: TOSPlayerViewModel) {
        Task {
            let ok = await vm.reportIncorrectSegment(segment)
            reportSegmentAlert = DownloadAlertItem(
                title: ok
                    ? String(localized: "Reported", bundle: .module)
                    : String(localized: "Could Not Report", bundle: .module),
                message: ok
                    ? String(
                        localized: "Thanks for the feedback — this segment has been reported to SponsorBlock.",
                        bundle: .module)
                    : String(localized: "The report couldn't be sent. Please try again later.", bundle: .module)
            )
        }
    }

    private func skippedLabel(for category: SponsorSegment.Category) -> String {
        switch category {
        case .sponsor: return "Skipped Sponsor"
        case .selfPromo: return "Skipped Self-Promo"
        case .interaction: return "Skipped Interaction"
        case .intro: return "Skipped Intro"
        case .outro: return "Skipped Outro"
        case .preview: return "Skipped Preview"
        case .filler: return "Skipped Filler"
        case .musicOfftopic: return "Skipped Music"
        case .poiHighlight: return "Skipped to Highlight"
        }
    }

    private func skipLabel(for category: SponsorSegment.Category) -> String {
        switch category {
        case .sponsor: return "Skip Sponsor"
        case .selfPromo: return "Skip Self-Promo"
        case .interaction: return "Skip Interaction"
        case .intro: return "Skip Intro"
        case .outro: return "Skip Outro"
        case .preview: return "Skip Preview"
        case .filler: return "Skip Filler"
        case .musicOfftopic: return "Skip Music"
        case .poiHighlight: return "Skip to Highlight"
        }
    }
}

// MARK: - YouTubeWebPlayerView (NSViewRepresentable)

/// Wraps the `WKWebView` owned by `TOSPlayerViewModel` in a platform view
/// so SwiftUI can host it. The view model owns the WKWebView instance;
/// this representable just displays it.
#if os(macOS)
private struct YouTubeWebPlayerView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView.autoresizingMask = [.width, .height]
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
/// Hosts the WKWebView inside a container with Auto Layout constraints, mirroring
/// FullScreenPlayerLayerView's transplant pattern for PersistentPlayerHostView.
/// The webView is owned by TOSPlayerViewModel (which outlives this representable's
/// lifecycle), so when this view is dismissed and TOSMiniPlayerLayerView's container
/// calls addSubview(webView), UIKit automatically removes it from this container —
/// no explicit removeFromSuperview needed on dismiss. updateUIView re-attaches the
/// webView here if it was transplanted away and is now expanding back to full screen.
private struct YouTubeWebPlayerView: UIViewRepresentable {
    let webView: WKWebView
    /// Fires when the container view is added to a visible window (i.e. the
    /// cover-present animation has finished and the WKWebView is actually
    /// on-screen). TOSPlayerView passes a closure that calls
    /// `vm.startIfNeededWhenWindowReady()` from here instead of from
    /// `.onAppear` — the .onAppear fires during the cover-present animation
    /// (while the WKWebView is still hidden), and YouTube's IFrame refuses
    /// to start its 5s player-config check against a hidden document (error
    /// 153 every time). Waiting for window-ready ensures the IFrame loads
    /// against a visible page.
    let onWindowReady: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onWindowReady: onWindowReady) }

    final class Coordinator: NSObject, @unchecked Sendable {
        let onWindowReady: (() -> Void)?
        private var observer: NSObjectProtocol?
        private let stateLock = NSLock()
        fileprivate var hasFired: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _hasFired
        }
        fileprivate func setHasFired(_ v: Bool) {
            stateLock.lock()
            _hasFired = v
            stateLock.unlock()
        }
        private var _hasFired = false
        init(onWindowReady: (() -> Void)?) {
            self.onWindowReady = onWindowReady
        }
        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
        /// Called by the container view when it gets added to a window that
        /// is on-screen. The notification approach beats overriding
        /// `didMoveToWindow` because the container's own override would
        /// otherwise have to forward the call up the responder chain.
        func attach(to view: UIView) {
            guard observer == nil else { return }
            observer = NotificationCenter.default.addObserver(
                forName: UIWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak view] _ in
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view else { return }
                    // Only fire if the view is actually in the key window.
                    guard view.window?.isKeyWindow == true else { return }
                    if self.hasFired { return }
                    self.setHasFired(true)
                    self.onWindowReady?()
                }
            }
        }
    }

    func makeUIView(context: Context) -> UIView {
        tosViewLog.notice("[TOSView] YouTubeWebPlayerView.makeUIView called")
        let container = UIView()
        container.backgroundColor = .black
        attach(to: container)
        // No window-key notification observation here — the window is
        // already key when the WKWebView is added to it (the cover-present
        // animation runs in a key window, not a window that's about to
        // become key), so `UIWindow.didBecomeKeyNotification` never fires.
        // The 1.5s asyncAfter inside TOSPlayerViewModel.startIfNeededWhenWindowReady
        // is the actual delay that lets the cover-present complete before
        // loadEmbed runs.
        if let cb = onWindowReady {
            DispatchQueue.main.async { cb() }
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if webView.superview !== uiView {
            attach(to: uiView)
        }
        // No fire-from-here — the makeUIView async already schedules the
        // load, and updateUIView can fire before the view is actually visible
        // (the view is in a window but the cover-present animation is still
        // running, so document.hidden=true).
    }

    private func attach(to container: UIView) {
        webView.scrollView.isScrollEnabled = false
        webView.isUserInteractionEnabled = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}
#endif

#if os(iOS)
private struct DoubleTapPassthroughOverlay: UIViewRepresentable {
    var isEnabled: Bool = true
    var onDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDoubleTap: onDoubleTap) }

    func makeUIView(context: Context) -> PassthroughGestureView {
        let view = PassthroughGestureView()
        view.backgroundColor = .clear

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap))
        tap.numberOfTapsRequired = 2
        tap.cancelsTouchesInView = false
        tap.isEnabled = isEnabled
        tap.delegate = context.coordinator

        context.coordinator.hostView = view
        context.coordinator.tap = tap
        view.managedGestureRecognizers = [tap]
        return view
    }

    func updateUIView(_ uiView: PassthroughGestureView, context: Context) {
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.hostView = uiView
        context.coordinator.tap?.isEnabled = isEnabled
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDoubleTap: () -> Void
        weak var hostView: UIView?
        weak var tap: UITapGestureRecognizer?

        init(onDoubleTap: @escaping () -> Void) {
            self.onDoubleTap = onDoubleTap
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let hostView else { return false }
            let location = touch.location(in: hostView)
            return hostView.bounds.contains(location)
        }

        @MainActor @objc func handleDoubleTap() {
            onDoubleTap()
        }
    }
}
#endif

#endif  // !os(tvOS)
