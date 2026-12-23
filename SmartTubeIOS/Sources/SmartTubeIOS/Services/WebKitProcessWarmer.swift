#if canImport(WebKit)
import SmartTubeIOSCore
import WebKit
import os

private let warmupLog = Logger(subsystem: appSubsystem, category: "WebKitWarmup")

/// Pre-warms WebKit's `WebContent` and `GPU` XPC processes shortly after app launch
/// using `WKWebsiteDataStore.default()`, so the first `TOSPlayerView` /
/// `ShortsEmbedPlayerView` / `BotGuardWebViewRunner` open does not stall waiting
/// for WebKit processes to cold-launch.
@MainActor
public final class WebKitProcessWarmer: NSObject, WKNavigationDelegate {
    public static let shared = WebKitProcessWarmer()

    private var hasWarmed = false
    private var warmupWebView: WKWebView?

    private override init() {
        super.init()
    }

    public func warmUpIfNeeded() {
        guard !hasWarmed else { return }
        hasWarmed = true

        // Yield past initial launch/first-frame work so UI startup stays snappy.
        Task(priority: .utility) { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.warmupWebView == nil else { return }
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            #if os(iOS)
            config.allowsInlineMediaPlayback = true
            #endif
            let wv = WKWebView(frame: CGRect(x: -1, y: -1, width: 1, height: 1), configuration: config)
            wv.navigationDelegate = self
            self.warmupWebView = wv
            // Minimal HTML with a 1x1 canvas spawns both WebContent and GPU processes with zero network I/O.
            wv.loadHTMLString(
                "<!doctype html><html><body><canvas width=1 height=1></canvas></body></html>",
                baseURL: nil
            )
            warmupLog.notice("[WebKitWarmup] started WebContent/GPU process warm-up")
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        warmupLog.notice("[WebKitWarmup] WebContent/GPU processes warm")
        warmupWebView = nil
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        warmupWebView = nil
    }
}
#endif
