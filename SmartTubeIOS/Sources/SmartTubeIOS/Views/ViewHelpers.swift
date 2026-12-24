import SmartTubeIOSCore
import SwiftUI

// MARK: - ShortsPresentation
//
// Shared Identifiable wrapper used by BrowseView and ChannelView to present
// ShortsPlayerView via .fullScreenCover(item:).

struct ShortsPresentation: Identifiable {
    let id = UUID()
    let videos: [Video]
    let startIndex: Int
}

// MARK: - ChannelDestination
//
// Identifiable wrapper used to drive navigationDestination(item:) for channel navigation
// triggered by the .openChannel NotificationCenter event.

struct ChannelDestination: Identifiable, Hashable {
    let channelId: String
    var id: String { channelId }
}

// MARK: - Shared layout constants

/// tvOS: fixed 4 columns (flexible) — predictable across all TV sizes.
#if os(tvOS)
let videoGridColumns = [
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
]
let videoGridRowSpacing: CGFloat = 40
#else
let videoGridRowSpacing: CGFloat = 12

/// Fixed (not adaptive) columns avoid the rotation hit-test mismatch of issue #82.
func videoGridColumns(_ settings: AppSettings, landscape: Bool) -> [GridItem] {
    let count = landscape ? settings.gridColumnsLandscape : settings.gridColumnsPortrait
    return Array(repeating: GridItem(.flexible(), spacing: videoGridRowSpacing), count: count)
}
#endif

// MARK: - Layout orientation

private struct IsLandscapeLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

private struct TrailingSafeAreaInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// `true` when the root window is wider than tall; set by `RootView`.
    var isLandscapeLayout: Bool {
        get { self[IsLandscapeLayoutKey.self] }
        set { self[IsLandscapeLayoutKey.self] = newValue }
    }

    /// Trailing safe-area inset of the root window (e.g. Dynamic Island / notch in iPhone landscape).
    var trailingSafeAreaInset: CGFloat {
        get { self[TrailingSafeAreaInsetKey.self] }
        set { self[TrailingSafeAreaInsetKey.self] = newValue }
    }
}

private struct HorizontalScrollContentPaddingModifier: ViewModifier {
    let base: CGFloat
    @Environment(\.trailingSafeAreaInset) private var trailingSafeAreaInset

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .padding(.leading, base)
            .padding(.trailing, base + trailingSafeAreaInset)
        #else
        content.padding(.horizontal, base)
        #endif
    }
}

private struct TrailingSafeAreaPaddingModifier: ViewModifier {
    @Environment(\.trailingSafeAreaInset) private var trailingSafeAreaInset

    func body(content: Content) -> some View {
        #if os(iOS)
        content.padding(.trailing, trailingSafeAreaInset)
        #else
        content
        #endif
    }
}

extension View {
    /// Allows a horizontal `ScrollView` (or a vertical `ScrollView` containing one) to extend
    /// flush to the right screen edge on iPhone, including across landscape safe-area insets.
    @ViewBuilder
    func horizontalScrollEdgeToEdge() -> some View {
        #if os(iOS)
        self.ignoresSafeArea(.container, edges: .trailing)
        #else
        self
        #endif
    }

    /// Pads horizontal scroll content with `base` on the leading edge and `base + trailingSafeAreaInset`
    /// on the trailing edge on iOS so the last item clears the right safe area when scrolled to the end.
    func horizontalScrollContentPadding(_ base: CGFloat = 16) -> some View {
        modifier(HorizontalScrollContentPaddingModifier(base: base))
    }

    /// Restores trailing safe-area padding for non-carousel content inside a vertical `ScrollView`
    /// that uses `horizontalScrollEdgeToEdge()`.
    func trailingSafeAreaPadding() -> some View {
        modifier(TrailingSafeAreaPaddingModifier())
    }
}

// MARK: - Accent color

extension AppSettings.AccentColorChoice {
    /// `nil` falls back to the `AccentColor` asset.
    public var color: Color? {
        switch self {
        case .system: return nil
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        }
    }

    var displayName: String {
        switch self {
        case .system: return String(localized: "Default", bundle: .module)
        case .red: return String(localized: "Red", bundle: .module)
        case .orange: return String(localized: "Orange", bundle: .module)
        case .yellow: return String(localized: "Yellow", bundle: .module)
        case .green: return String(localized: "Green", bundle: .module)
        case .mint: return String(localized: "Mint", bundle: .module)
        case .teal: return String(localized: "Teal", bundle: .module)
        case .blue: return String(localized: "Blue", bundle: .module)
        case .indigo: return String(localized: "Indigo", bundle: .module)
        case .purple: return String(localized: "Purple", bundle: .module)
        case .pink: return String(localized: "Pink", bundle: .module)
        }
    }

    /// Pre-tinted, because Picker menus re-tint template images with the current accent.
    var swatch: Image {
        #if canImport(UIKit)
        let tint = color.map { UIColor($0) } ?? UIColor(named: "AccentColor") ?? .systemBlue
        let base = UIImage(systemName: AppSymbol.colorSwatch) ?? UIImage()
        return Image(uiImage: base.withTintColor(tint, renderingMode: .alwaysOriginal))
        #else
        let tint = color.map { NSColor($0) } ?? NSColor(named: "AccentColor") ?? .systemBlue
        let base = NSImage(systemSymbolName: AppSymbol.colorSwatch, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
        return Image(nsImage: base ?? NSImage())
        #endif
    }
}

// MARK: - DownloadAlertItem

/// Shared alert payload used by views that trigger video downloads.
struct DownloadAlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - AppSymbol
//
// Single source of truth for SF Symbol names used across the app.
// Use these constants instead of raw strings in Image(systemName:) and Label(..., systemImage:).

enum AppSymbol {
    // MARK: - Navigation tabs
    static let home = "house.fill"
    static let search = "magnifyingglass"
    static let library = "square.stack.fill"
    static let channel = "person.crop.circle.fill"
    static let settings = "gearshape.fill"

    // MARK: - Navigation / chevrons
    static let chevronLeft = "chevron.left"
    static let chevronUp = "chevron.up"
    static let chevronDown = "chevron.down"

    // MARK: - Playback controls
    static let previousTrack = "backward.end.fill"
    static let nextTrack = "forward.end.fill"
    static let previousChapter = "backward.end.alt.fill"
    static let nextChapter = "forward.end.alt.fill"
    static let thumbsUp = "hand.thumbsup"
    static let thumbsDown = "hand.thumbsdown"

    // MARK: - Actions
    static let checkmark = "checkmark"
    static let xmark = "xmark"
    static let xmarkCircle = "xmark.circle.fill"
    static let share = "square.and.arrow.up"
    static let copyDoc = "doc.on.doc"
    static let download = "arrow.down.to.line"
    static let downloadCircle = "arrow.down.circle"
    static let film = "film"
    static let musicNote = "music.note"
    static let watchLater = "clock.badge"
    static let audioOnly = "waveform.circle"
    static let heart = "heart"
    static let heartFill = "heart.fill"
    static let plusCircle = "plus.circle"
    static let trash = "trash"
    static let playFill = "play.fill"
    static let stack3d = "square.stack.3d.up.fill"

    // MARK: - Status / info
    static let warning = "exclamationmark.triangle.fill"
    static let clock = "clock"
    static let questionCircle = "questionmark.circle"
    static let qrcode = "qrcode"
    static let colorSwatch = "circle.fill"

    // MARK: - People / account
    static let personCircle = "person.crop.circle"
    static let personRectangle = "person.crop.rectangle"
    static let personCircleQuestion = "person.crop.circle.badge.questionmark"
    static let personCircleWarning = "person.crop.circle.badge.exclamationmark"
    static let signIn = "person.crop.circle.badge.plus"
    static let signOut = "rectangle.portrait.and.arrow.right"

    // MARK: - Content
    static let stackLayers = "square.stack"
    static let listBullet = "list.bullet"
    static let tvMediabox = "tv.and.mediabox"
    static let tvPlay = "play.tv"
}
