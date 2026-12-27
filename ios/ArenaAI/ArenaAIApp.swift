import SwiftUI

/// Arena.ai unofficial iOS client.
///
/// A deliberately chrome-free, full-screen WebView shell around Arena (arena.ai),
/// mirroring the Android client in `android/app/src/main/java/ai/arena/mobile/`.
/// Native code only fills capability gaps that `WKWebView` cannot provide on its
/// own (downloads, OAuth popups, JavaScript dialogs, share sheet handoff,
/// pull-to-refresh gating, renderer recovery and the offline reconnect screen).
@main
struct ArenaAIApp: App {
    init() {
        // Arm crash capture before any UI is built, so a launch-time crash
        // leaves a readable log that the next launch can surface.
        CrashLogger.install()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
