#if canImport(AVFoundation) && !os(macOS)
import AVFoundation
import SmartTubeIOSCore
import os

private let audioSessionLog = Logger(subsystem: appSubsystem, category: "AudioSession")

/// Runs `AVAudioSession` category configuration and `setActive` off the main thread
/// so UIKit/SwiftUI never stalls on main-thread audio-session IPC (`AVAudioSession_iOS.mm`).
enum AudioSessionCoordinator {
    /// Activates or deactivates `AVAudioSession` on a background executor.
    nonisolated static func setActive(
        _ active: Bool,
        options: AVAudioSession.SetActiveOptions = [],
        configurePlaybackCategory: Bool = false
    ) async {
        await Task.detached(priority: .userInitiated) {
            do {
                let session = AVAudioSession.sharedInstance()
                if configurePlaybackCategory {
                    try session.setCategory(.playback, mode: .moviePlayback)
                }
                try session.setActive(active, options: options)
            } catch {
                audioSessionLog.error(
                    "AVAudioSession setActive(\(active)) failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }.value
    }

    /// Fire-and-forget variant for synchronous `@MainActor` callers.
    nonisolated static func setActiveDetached(
        _ active: Bool,
        options: AVAudioSession.SetActiveOptions = [],
        configurePlaybackCategory: Bool = false
    ) {
        Task.detached(priority: .userInitiated) {
            await setActive(active, options: options, configurePlaybackCategory: configurePlaybackCategory)
        }
    }
}
#endif
