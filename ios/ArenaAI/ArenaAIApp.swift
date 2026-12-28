import UIKit

/// Arena.ai unofficial iOS client — app entry point.
///
/// Deliberately pure UIKit (no SwiftUI): current SDKs link `SwiftUICore`
/// whenever SwiftUI is imported, and that framework does not exist before
/// iOS 17 — on iOS 16.x the process dies in dyld at launch ("Library
/// missing: SwiftUICore") before any app code runs (confirmed by a device
/// crash report, bug_type 309). The whole shell is a `WKWebView` managed
/// by `RootViewController`, mirroring the Android client's chrome-free
/// design, so the binary launches from iOS 16 through current versions.
@main
final class AppDelegate: NSObject, UIApplicationDelegate {
    private var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Arm crash capture before any UI is built, so a launch-time crash
        // leaves a readable log that the next launch can surface.
        CrashLogger.install()

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.backgroundColor = .black
        window.rootViewController = RootViewController()
        window.makeKeyAndVisible()
        CrashLogger.log("window visible; root=RootViewController")
        self.window = window
        return true
    }
}
