import OSLog
import RiveRuntime
import SwiftUI

private let splashLog = Logger(subsystem: "com.void.smarttube.app", category: "SplashView")

/// Full-screen launch splash overlay rendering `splash.riv` via RiveRuntime.
struct SplashView: View {
    let onFinished: () -> Void

    @State private var isDismissed = false

    private enum Timing {
        static let displayDuration: Duration = .seconds(2.8)
        static let fadeDuration: Double = 0.35
    }

    var body: some View {
        ZStack {
            backgroundColor
                .ignoresSafeArea()

            AsyncRiveUIViewRepresentable {
                do {
                    let worker = try await Worker()
                    let file = try await File(source: .local("splash", .module), worker: worker)
                    let artboard = try await file.createArtboard()
                    let stateMachine = try await artboard.createStateMachine("machine")
                    return try await Rive(
                        file: file,
                        artboard: artboard,
                        stateMachine: stateMachine,
                        fit: .cover(alignment: .center)
                    )
                } catch {
                    splashLog.error("[SplashView] Failed to load splash.riv: \(error.localizedDescription)")
                    throw error
                }
            }
            .ignoresSafeArea()
        }
        #if !os(tvOS)
        .onTapGesture {
            dismiss()
        }
        #endif
        .task {
            try? await Task.sleep(for: Timing.displayDuration)
            dismiss()
        }
    }

    private var backgroundColor: SwiftUI.Color {
        #if os(tvOS)
        SwiftUI.Color.black
        #elseif os(macOS)
        SwiftUI.Color(nsColor: .windowBackgroundColor)
        #else
        SwiftUI.Color(uiColor: .systemBackground)
        #endif
    }

    private func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        withAnimation(.easeOut(duration: Timing.fadeDuration)) {
            onFinished()
        }
    }
}
