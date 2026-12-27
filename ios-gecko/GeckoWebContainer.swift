import UIKit

// EXPERIMENTAL SCAFFOLD — not part of the ArenaAI target yet.
// Written against the `GeckoView` Swift wrapper API verified in Reynard's
// source (browser/GeckoView: GeckoSession / GeckoView / NavigationDelegate /
// PromptDelegate / PromptResponse). It has NOT been compiled: the GeckoView
// module and Gecko frameworks must first be produced per ios-gecko/README.md.
// Expect first-build fixes; send build errors back for correction.
//
// Lifecycle mirrors Reynard: create session, set delegates, open(),
// attach to GeckoView (embedding needs the session window, so open() must
// come first), then load(). GeckoRuntime.main(argc:argv:) must already have
// been called from the app's top-level main.swift (see README checklist).
import GeckoView

final class GeckoWebContainerView: UIView {
    private let session = GeckoSession()
    private let geckoView = GeckoView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        session.navigationDelegate = self
        session.promptDelegate = self
        session.open()

        geckoView.session = session
        geckoView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(geckoView)
        NSLayoutConstraint.activate([
            geckoView.topAnchor.constraint(equalTo: topAnchor),
            geckoView.leadingAnchor.constraint(equalTo: leadingAnchor),
            geckoView.trailingAnchor.constraint(equalTo: trailingAnchor),
            geckoView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        session.load("https://arena.ai")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        session.close()
    }
}

// MARK: - Navigation policy

extension GeckoWebContainerView: NavigationDelegate {
    func onLoadRequest(session: GeckoSession, request: LoadRequest) async -> AllowOrDeny {
        guard let url = URL(string: request.uri),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            // TODO(embed): hand non-web schemes to UIApplication.open,
            // mirroring the WKWebView container's external-link handling.
            return .deny
        }
        // TODO(embed): reuse HostPolicy from ios/ArenaAI/WebViewContainer.swift
        // (allowed hosts stay in-app, everything else goes external) and
        // implement onNewSession for OAuth/login popups — the default
        // implementation denies new sessions, which breaks SSO popups.
        return .allow
    }
}

// MARK: - JavaScript prompts (alert / confirm / prompt)

extension GeckoWebContainerView: PromptDelegate {
    @MainActor
    func onPrompt(session: GeckoSession, request: PromptRequest) async -> PromptResponse? {
        switch request {
        case .alert(let alert):
            await presentAlert(title: alert.title, message: alert.message)
            return .button(0)
        case .text(let text):
            let value = await presentTextPrompt(
                title: text.title, message: text.message, initial: text.value
            )
            return value.map { PromptResponse.text($0) }
        case .button(let button):
            let titles = button.buttonTitles + button.customButtonTitles
            let index = await presentButtonPrompt(
                title: button.title, message: button.message, buttons: titles
            )
            return index.map { PromptResponse.button($0) }
        default:
            // TODO(embed): auth, file picker, choice, color, dateTime,
            // share, beforeUnload. Returning nil cancels the prompt.
            return nil
        }
    }
}

private extension GeckoWebContainerView {
    func topPresenter() -> UIViewController? {
        var presenter = window?.rootViewController
        while let presented = presenter?.presentedViewController {
            presenter = presented
        }
        return presenter
    }

    @MainActor
    func presentAlert(title: String, message: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guard let presenter = topPresenter() else {
                continuation.resume()
                return
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .default) { _ in
                continuation.resume()
            })
            presenter.present(alert, animated: true)
        }
    }

    @MainActor
    func presentTextPrompt(title: String, message: String, initial: String) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            guard let presenter = topPresenter() else {
                continuation.resume(returning: nil)
                return
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addTextField { $0.text = initial }
            alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .default) { _ in
                continuation.resume(returning: alert.textFields?.first?.text ?? "")
            })
            alert.addAction(UIAlertAction(title: String.l10n("dialog.cancel"), style: .cancel) { _ in
                continuation.resume(returning: nil)
            })
            presenter.present(alert, animated: true)
        }
    }

    @MainActor
    func presentButtonPrompt(title: String, message: String, buttons: [String]) async -> Int? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            guard let presenter = topPresenter() else {
                continuation.resume(returning: nil)
                return
            }
            let titles = buttons.isEmpty ? [String.l10n("dialog.ok")] : buttons
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (index, buttonTitle) in titles.enumerated() {
                alert.addAction(UIAlertAction(title: buttonTitle, style: .default) { _ in
                    continuation.resume(returning: index)
                })
            }
            presenter.present(alert, animated: true)
        }
    }
}
