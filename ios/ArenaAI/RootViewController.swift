import UIKit

/// Root screen: hosts the full-screen web shell plus the toast overlay.
///
/// Pure UIKit by design (see the note in `ArenaAIApp.swift`): no SwiftUI
/// anywhere in the target, so nothing links `SwiftUICore` and the app
/// launches on iOS 16.x.
final class RootViewController: UIViewController {
    private let webViewContainer = WebViewContainerView()
    private let toastLabel = UILabel()
    private var toastObserver: NSObjectProtocol?
    private var toastDismissWorkItem: DispatchWorkItem?

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        CrashLogger.log("RootVC viewDidLoad start")
        view.backgroundColor = .black

        webViewContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webViewContainer)
        NSLayoutConstraint.activate([
            webViewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            webViewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webViewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webViewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 14, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        toastLabel.textAlignment = .center
        toastLabel.layer.cornerRadius = 18
        toastLabel.layer.masksToBounds = true
        toastLabel.alpha = 0
        toastLabel.isHidden = true
        view.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
        ])

        toastObserver = NotificationCenter.default.addObserver(
            forName: .arenaToast,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let text = notification.object as? String else { return }
            self?.presentToast(text)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        CrashLogger.log("RootVC viewDidAppear")
        guard !didAttemptBrowserHandoff else { return }
        didAttemptBrowserHandoff = true
        handOffToModernEngineIfNeeded()
    }

    /// On iOS < 16.4 the system WebKit cannot parse arena.ai's current
    /// bundle (class static blocks need Safari 16.4), so the page renders
    /// but no button responds. Hand the home page to Reynard — a Gecko
    /// browser registering the `reynard://` scheme — when installed; the
    /// in-app web view still loads behind the handoff, so returning to
    /// this app shows the rendered page. From iOS 16.4 the in-app web
    /// view hydrates normally and this does nothing. See the "Newer
    /// websites" note in ios/README.md.
    private func handOffToModernEngineIfNeeded() {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let preStaticBlocks = os.majorVersion < 16
            || (os.majorVersion == 16 && os.minorVersion < 4)
        guard preStaticBlocks else { return }

        var components = URLComponents()
        components.scheme = "reynard"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "url", value: ArenaWebViewCoordinator.homeURL.absoluteString),
        ]
        guard let reynardURL = components.url else { return }

        if UIApplication.shared.canOpenURL(reynardURL) {
            CrashLogger.log("iOS < 16.4: handing arena.ai to Reynard")
            UIApplication.shared.open(reynardURL, options: [.universalLinksOnly: false], completionHandler: nil)
        } else {
            CrashLogger.log("iOS < 16.4 and Reynard not installed; staying in-app")
            presentToast(String.l10n("toast.reynard_unavailable"))
        }
    }

    deinit {
        if let toastObserver {
            NotificationCenter.default.removeObserver(toastObserver)
        }
        toastDismissWorkItem?.cancel()
    }

    private func presentToast(_ text: String) {
        toastDismissWorkItem?.cancel()
        toastLabel.text = "  \(text)  "
        toastLabel.isHidden = false
        UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 1 }
        let item = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25) { self?.toastLabel.alpha = 0 }
        }
        toastDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }
}
