import UIKit

/// Root screen: hosts the native chat UI plus the toast overlay.
///
/// Pure UIKit by design (see the note in `ArenaAIApp.swift`): no SwiftUI
/// anywhere in the target, so nothing links `SwiftUICore` and the app
/// launches on iOS 16.x. The chat UI is native now (`NativeChatViewController`
/// over Arena's official API) instead of the WKWebView shell, so no web
/// engine version can break it; the web container files remain in the target
/// for a possible future browser mode.
final class RootViewController: UIViewController {
    private let chatViewController = NativeChatViewController()
    private let toastLabel = UILabel()
    private var toastObserver: NSObjectProtocol?
    private var toastDismissWorkItem: DispatchWorkItem?

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        CrashLogger.log("RootVC viewDidLoad start")
        view.backgroundColor = .black

        addChild(chatViewController)
        chatViewController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(chatViewController.view)
        NSLayoutConstraint.activate([
            chatViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            chatViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            chatViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chatViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        chatViewController.didMove(toParent: self)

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
        CrashLogger.log("RootVC viewDidLoad done")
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
