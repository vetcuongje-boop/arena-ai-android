import Network
import UIKit
import WebKit

// MARK: - Host policy (mirrors MainActivity.java)

/// Host allow-lists, identical to the Android client's `MainActivity`.
///
/// Anything rendered in-app must match `allowed`; the auth hosts are the ones
/// whose `window.open` popups stay in a secondary window, and the internal
/// hosts are Arena's own properties where the JavaScript shims are injected.
enum HostPolicy {
    static let allowedSuffixes = [
        "arena.ai",
        "lmarena.ai",
        "lmsys.org",
        "huggingface.co",
        "accounts.google.com",
        "github.com",
        "appleid.apple.com",
        "auth0.com",
        "login.microsoftonline.com",
        "login.live.com",
        "discord.com",
    ]

    static let authSuffixes = [
        "accounts.google.com",
        "github.com",
        "appleid.apple.com",
        "auth0.com",
        "login.microsoftonline.com",
        "login.live.com",
        "discord.com",
        "huggingface.co",
    ]

    static let internalSuffixes = [
        "arena.ai",
        "lmarena.ai",
        "lmsys.org",
    ]

    static func isAllowed(_ host: String?) -> Bool {
        matches(host, allowedSuffixes)
    }

    static func isAuth(_ host: String?) -> Bool {
        matches(host, authSuffixes)
    }

    static func isInternal(_ host: String?) -> Bool {
        matches(host, internalSuffixes)
    }

    private static func matches(_ host: String?, _ suffixes: [String]) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

// MARK: - Weak script-message proxy

/// `WKUserContentController` retains its message handlers strongly, so routing
/// messages through this proxy (which holds the coordinator weakly) avoids a
/// coordinator → configuration → content controller → handler → coordinator cycle.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Popup container

/// Hosts an OAuth popup `WKWebView` full-screen inside its navigation controller.
private final class PopupViewController: UIViewController {
    private let contentView: WKWebView

    init(webView: WKWebView) {
        contentView = webView
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let view = UIView()
        view.backgroundColor = .black
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(contentView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        contentView.frame = view.bounds
    }
}

// MARK: - View-controller helpers

extension UIViewController {
    /// Deepest presented view controller in this chain.
    func topMostViewController() -> UIViewController {
        if let presentedViewController {
            return presentedViewController.topMostViewController()
        }
        if let navigationController = self as? UINavigationController,
           let visible = navigationController.visibleViewController {
            return visible.topMostViewController()
        }
        if let tabBarController = self as? UITabBarController,
           let selected = tabBarController.selectedViewController {
            return selected.topMostViewController()
        }
        return self
    }
}

// MARK: - Container view

/// Hosts the `WKWebView` full-screen inside the root view controller.
///
/// Pure UIKit (no SwiftUI representable): keeps `SwiftUICore` out of the
/// binary so the app launches on iOS 16.x — see `ArenaAIApp.swift`.
final class WebViewContainerView: UIView {
    let coordinator = ArenaWebViewCoordinator()
    private(set) var webView: WKWebView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        let webView = WKWebView(frame: .zero, configuration: coordinator.configuration)
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        // Edge-swipe back/forward navigation (iOS's answer to the Android
        // `OnBackPressedCallback` + predictive back).
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.scrollView.refreshControl = coordinator.refreshControl

        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        coordinator.attach(webView: webView)
        CrashLogger.log("WKWebView created; loading home")
        self.webView = webView
        webView.load(URLRequest(url: ArenaWebViewCoordinator.homeURL))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        coordinator.teardown()
    }
}

// MARK: - Coordinator

/// Owns the web view configuration and implements every delegate: navigation
/// policy, downloads handoff, JavaScript dialogs, OAuth popups, the share /
/// viewport / blob script-message bridge, pull-to-refresh gating, renderer
/// recovery and the offline reconnect engine with exponential-backoff probing.
final class ArenaWebViewCoordinator: NSObject,
    WKNavigationDelegate,
    WKUIDelegate,
    WKScriptMessageHandler
{
    static let homeURL = URL(string: "https://arena.ai")!
    /// Document URL of the local reconnect page; deliberately distinct from the
    /// real Arena URL (same trick as Android's `OFFLINE_BASE_URL`).
    static let offlineBaseURL = URL(string: "https://arena.ai/__offline__")!
    private static let offlineBaseURLString = "https://arena.ai/__offline__"

    private static let initialRetryDelay: TimeInterval = 5
    private static let maxRetryDelay: TimeInterval = 30

    let configuration: WKWebViewConfiguration
    let downloadHandler = DownloadHandler()

    lazy var refreshControl: UIRefreshControl = {
        let control = UIRefreshControl()
        control.tintColor = .white
        control.backgroundColor = .black
        control.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        return control
    }()

    private weak var webView: WKWebView?
    private var popupWebView: WKWebView?
    private var popupNavigationController: UINavigationController?
    private var popupFirstMainFrameNavigation = true

    private var isOfflineState = false
    private var retryDelay: TimeInterval = Self.initialRetryDelay
    private var retryWorkItem: DispatchWorkItem?

    /// True only while the page itself reports (via the viewport shim) that
    /// neither the document nor any visible nested scroller is scrolled away
    /// from its top. Pull-to-refresh is armed only in that state, so scrolling
    /// up through a chat never reloads the page — same contract as Android.
    private var pageAtTop = false
    private var pageLoading = true
    /// Cap on JS-error log lines per page load (error storms are useless).
    private var jsErrorCount = 0

    private let pathMonitor = NWPathMonitor()

    override init() {
        let contentController = WKUserContentController()

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        // Document-start error capture (see WebShims.errorCapture).
        contentController.addUserScript(
            WKUserScript(
                source: WebShims.errorCapture,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        // Missing-API polyfills for older WebKit (see WebShims.polyfills).
        contentController.addUserScript(
            WKUserScript(
                source: WebShims.polyfills,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        // Persistent store: session cookies survive relaunches (Android keeps
        // the default CookieManager store too), and OAuth popups share the
        // same store so sign-in completes in either window.
        config.websiteDataStore = .default()
        // OAuth popups must be allowed to open without a user gesture chain.
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.allowsInlineMediaPlayback = true
        // Mirror Android's `setMediaPlaybackRequiresUserGesture(true)`.
        config.mediaTypesRequiringUserActionForPlayback = [.audio, .video]
        configuration = config

        super.init()

        // Registered only now that initialization has completed: handing out
        // `self` during phase-1 init (before every stored property is set) is
        // fragile across toolchain versions. The controller is retained by
        // `config`, so registering after super.init() is equally effective.
        config.userContentController.add(WeakScriptMessageHandler(delegate: self), name: "arenaNative")

        downloadHandler.presenter = { [weak self] viewController in
            DispatchQueue.main.async { [weak self] in
                self?.presentTopmost(viewController)
            }
        }

        // Retry immediately when connectivity comes back instead of waiting
        // for the next backoff tick.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOfflineState else { return }
                self.retryWorkItem?.cancel()
                self.probeAndRetry()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "ai.arena.mobile.pathmonitor"))
    }

    deinit {
        retryWorkItem?.cancel()
        pathMonitor.cancel()
    }

    func attach(webView: WKWebView) {
        CrashLogger.log("Coordinator attach")
        self.webView = webView
    }

    func teardown() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        pathMonitor.cancel()
    }

    // MARK: Offline page

    private var offlineHTML: String {
        // Vietnamese reconnect screen when the system language is Vietnamese.
        let isVietnamese = Locale.preferredLanguages.first?.hasPrefix("vi") ?? false
        let candidates = isVietnamese ? ["OfflinePage.vi", "OfflinePage"] : ["OfflinePage"]
        for name in candidates {
            if let url = Bundle.main.url(forResource: name, withExtension: "html"),
               let data = try? Data(contentsOf: url),
               let html = String(data: data, encoding: .utf8) {
                return html
            }
        }
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            + "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
            + "<title>Arena.ai</title></head><body style=\"background:#000;color:#fff;"
            + "font-family:-apple-system,sans-serif;text-align:center;padding-top:40vh\">"
            + "Connecting to Arena…</body></html>"
    }

    private var isShowingOfflinePage: Bool {
        webView?.url?.absoluteString.hasPrefix(Self.offlineBaseURLString) ?? false
    }

    // MARK: Pull-to-refresh

    @objc private func handlePullToRefresh() {
        guard let webView else {
            refreshControl.endRefreshing()
            return
        }
        if isOfflineState {
            cancelScheduledRetry()
            isOfflineState = false
            retryDelay = Self.initialRetryDelay
            webView.load(URLRequest(url: Self.homeURL))
            return
        }
        if pageAtTop && !pageLoading {
            webView.reload()
        } else {
            // The page is scrolled (or still loading): swallow the gesture
            // instead of reloading the conversation out from under the user.
            refreshControl.endRefreshing()
        }
    }

    // MARK: WKNavigationDelegate — policy

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Attachment downloads bypass the host allow-list, mirroring Android
        // where the DownloadListener (not shouldOverrideUrlLoading) sees them.
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }

        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let isMainWebView = webView === self.webView
        let isMainFrameNavigation = navigationAction.targetFrame?.isMainFrame ?? true

        // Popup hand-off, mirroring Android's first-navigation rule: a normal
        // "open in new window" link to an Arena page (not an auth flow) loads
        // in the main web view and closes the popup instead of stacking UI.
        if !isMainWebView, popupFirstMainFrameNavigation, isMainFrameNavigation {
            popupFirstMainFrameNavigation = false
            if let host = url.host, HostPolicy.isInternal(host), !HostPolicy.isAuth(host) {
                self.webView?.load(URLRequest(url: url))
                closePopup()
                decisionHandler(.cancel)
                return
            }
        }

        let scheme = url.scheme?.lowercased() ?? ""

        if scheme == "http" || scheme == "https" {
            if HostPolicy.isAllowed(url.host) {
                decisionHandler(.allow)
            } else {
                if !isMainWebView { closePopup() }
                openExternal(url)
                decisionHandler(.cancel)
            }
            return
        }

        if scheme == "about" || scheme == "javascript" {
            decisionHandler(.allow)
            return
        }

        if scheme == "data" || scheme == "blob" {
            // Clicked blob:/data: downloads are intercepted by the blob shim
            // before navigation. Anything still reaching policy as a main-frame
            // navigation would only fail in WebKit, so cancel it quietly
            // instead of letting it topple the page into the offline screen.
            decisionHandler(isMainFrameNavigation ? .cancel : .allow)
            return
        }

        // tel:, mailto:, maps, app-specific schemes, intent://, …
        if !isMainWebView { closePopup() }
        openExternal(url)
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let response = navigationResponse.response
        let disposition = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased() ?? ""
        if !response.canShowMIMEType || disposition.hasPrefix("attachment") {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didStart download: WKDownload) {
        download.delegate = downloadHandler
    }

    // MARK: WKNavigationDelegate — lifecycle

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation) {
        guard webView === self.webView else { return }
        pageLoading = true
        jsErrorCount = 0
        // Until the freshly loaded page reports its own scroll position,
        // pulling down must not reload anything.
        pageAtTop = false
    }

    func
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation) {
        guard let url = webView.url else { return }

        if webView === self.webView {
            refreshControl.endRefreshing()
            pageLoading = false
            CrashLogger.log("didFinish \(url.absoluteString)")
            if url.absoluteString.hasPrefix(Self.offlineBaseURLString) {
                // The reconnect screen finished loading: keep the retry loop
                // alive and allow pull-to-refresh as "retry now".
                pageAtTop = true
                return
            }
            if url.scheme?.lowercased() == "https" {
                onPageSuccess()
            }
        }

        injectPageShims(into: webView, url: url)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation,
        withError error: Error
    ) {
        handleLoadFailure(error, for: webView)
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation,
        withError error: Error
    ) {
        handleLoadFailure(error, for: webView)
    }

    /// Only main-frame failures reach these delegate methods (subresource
    /// failures never do), so — like Android — a broken thumbnail can never
    /// replace the chat with the reconnect screen.
    private func handleLoadFailure(_ error: Error, for webView: WKWebView) {
        let nsError = error as NSError
        CrashLogger.log("loadFailure domain=\(nsError.domain) code=\(nsError.code)")
        let isMainWebView = webView === self.webView

        if isMainWebView {
            refreshControl.endRefreshing()
            pageLoading = false
            pageAtTop = false
        }

        guard nsError.domain == NSURLErrorDomain else {
            if !isMainWebView { closePopup() }
            return
        }

        switch nsError.code {
        case NSURLErrorCancelled:
            return
        case NSURLErrorSecureConnectionFailed,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRequired:
            // Android cancels the load and toasts; WKWebView already fails
            // closed on certificate errors (no delegate override needed).
            ToastCenter.shared.show(String.l10n("toast.ssl_error"))
            if !isMainWebView { closePopup() }
            return
        default:
            break
        }

        if isMainWebView {
            handleNetworkError()
        } else {
            closePopup()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        CrashLogger.log("webContentProcessDidTerminate")
        if webView === popupWebView {
            closePopup()
            return
        }
        guard webView === self.webView else { return }
        ToastCenter.shared.show(String.l10n("toast.renderer_restarted"))
        let target: URL
        if let current = webView.url, !current.absoluteString.hasPrefix(Self.offlineBaseURLString) {
            target = current
        } else {
            target = Self.homeURL
        }
        webView.load(URLRequest(url: target))
    }

    // MARK: Offline engine (mirrors the Android reconnect loop)

    private func handleNetworkError() {
        isOfflineState = true
        if !isShowingOfflinePage {
            webView?.loadHTMLString(offlineHTML, baseURL: Self.offlineBaseURL)
        }
        scheduleNetworkRetry()
    }

    private func onPageSuccess() {
        isOfflineState = false
        retryDelay = Self.initialRetryDelay
        cancelScheduledRetry()
    }

    private func cancelScheduledRetry() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
    }

    private func scheduleNetworkRetry() {
        guard isOfflineState else { return }
        cancelScheduledRetry()
        let item = DispatchWorkItem { [weak self] in
            self?.probeAndRetry()
        }
        retryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: item)
    }

    private func probeAndRetry() {
        guard isOfflineState else { return }
        probeReachable { [weak self] reachable in
            guard let self, self.isOfflineState else { return }
            if reachable {
                self.retryDelay = Self.initialRetryDelay
                self.isOfflineState = false
                self.webView?.load(URLRequest(url: Self.homeURL))
            } else {
                self.retryDelay = min(self.retryDelay * 2, Self.maxRetryDelay)
                self.scheduleNetworkRetry()
            }
        }
    }

    /// HEAD probe, same idea as Android's `HttpURLConnection` check: any HTTP
    /// response at all counts as reachable.
    private func probeReachable(completion: @escaping (Bool) -> Void) {
        var request = URLRequest(url: Self.homeURL)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 2.5
        URLSession.shared.dataTask(with: request) { _, response, error in
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let reachable = error == nil && statusCode > 0
            DispatchQueue.main.async { completion(reachable) }
        }.resume()
    }

    // MARK: WKUIDelegate — OAuth popups

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // No nested popups (Android returns false for popup windows too).
        guard webView !== popupWebView else { return nil }

        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.backgroundColor = .black
        popup.navigationDelegate = self
        popup.uiDelegate = self
        popupWebView = popup
        popupFirstMainFrameNavigation = true
        presentPopup(popup)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popupWebView {
            closePopup()
        }
    }

    private func presentPopup(_ popup: WKWebView) {
        let content = PopupViewController(webView: popup)
        content.navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closePopup)
        )
        let navigationController = UINavigationController(rootViewController: content)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .black
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationController.navigationBar.standardAppearance = appearance
        navigationController.navigationBar.scrollEdgeAppearance = appearance
        navigationController.navigationBar.tintColor = .white
        navigationController.modalPresentationStyle = .fullScreen
        popupNavigationController = navigationController
        presentTopmost(navigationController)
    }

    @objc private func closePopup() {
        popupNavigationController?.dismiss(animated: true)
        popupWebView?.stopLoading()
        popupWebView = nil
        popupNavigationController = nil
    }

    // MARK: WKUIDelegate — JavaScript dialogs (native, transient UI only)

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let once = Once()
        let alert = UIAlertController(
            title: String.l10n("dialog.title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .default) { _ in
            once.run { completionHandler() }
        })
        present(alert, on: webView) {
            once.run { completionHandler() }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let once = Once()
        let alert = UIAlertController(
            title: String.l10n("dialog.title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .default) { _ in
            once.run { completionHandler(true) }
        })
        alert.addAction(UIAlertAction(title: String.l10n("dialog.cancel"), style: .cancel) { _ in
            once.run { completionHandler(false) }
        })
        present(alert, on: webView) {
            once.run { completionHandler(false) }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let once = Once()
        let alert = UIAlertController(
            title: String.l10n("dialog.title"),
            message: prompt,
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.text = defaultText
        }
        alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .default) { _ in
            let text = alert.textFields?.first?.text
            once.run { completionHandler(text) }
        })
        alert.addAction(UIAlertAction(title: String.l10n("dialog.cancel"), style: .cancel) { _ in
            once.run { completionHandler(nil) }
        })
        present(alert, on: webView) {
            once.run { completionHandler(nil) }
        }
    }

    // Geolocation and camera/mic stay denied, mirroring the Android client's
    // hardened posture (`setGeolocationEnabled(false)`, no permission grants).
    func webView(
        _ webView: WKWebView,
        requestGeolocationAuthorizationFor frame: WKFrameInfo,
        decisionHandler: @escaping (WKGeolocationAuthorizationStatus) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCaptureAuthorizationFor frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKMediaCaptureAuthorizationStatus) -> Void
    ) {
        decisionHandler(.deny)
    }

    // MARK: WKScriptMessageHandler — share / viewport / blob bridge

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // Origin-locked to Arena hosts, like Android's WebMessageListener
        // allow-list: no other page can reach the native handlers.
        guard HostPolicy.isInternal(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return }

        switch type {
        case "share":
            presentShare(
                title: body["title"] as? String ?? "",
                text: body["text"] as? String ?? "",
                url: body["url"] as? String ?? ""
            )
        case "viewport":
            pageAtTop = body["atTop"] as? Bool ?? false
        case "blobStart":
            downloadHandler.handleBlobStart()
        case "blobDownload":
            downloadHandler.handleBlobDownload(
                dataURL: body["dataUrl"] as? String ?? "",
                filename: body["filename"] as? String ?? "",
                mime: body["mime"] as? String ?? ""
            )
        case "blobError":
            downloadHandler.handleBlobError()
        case "dataDownload":
            downloadHandler.handleDataDownload(
                url: body["url"] as? String ?? "",
                filename: body["filename"] as? String ?? ""
            )
        case "jserror":
            handleJSError(body)
        default:
            break
        }
    }

    /// Logs page JavaScript errors (throttled; origin-checked by the caller).
    /// This is how unsupported-WebKit failures surface on older iOS versions:
    /// the page renders but hydration dies, leaving an interactive-looking
    /// shell whose taps do nothing.
    private func handleJSError(_ body: [String: Any]) {
        guard jsErrorCount < 20 else { return }
        jsErrorCount += 1
        let message = body["message"] as? String ?? "(unknown)"
        let source = body["source"] as? String ?? ""
        let line = body["line"] as? Int ?? 0
        let col = body["col"] as? Int ?? 0
        let stack = body["error"] as? String ?? ""
        let suffix = stack.isEmpty ? "" : " | " + String(stack.prefix(600))
        CrashLogger.log("jserror[\(jsErrorCount)]: \(message) @ \(source):\(line):\(col)\(suffix)")
    }

    private func injectPageShims(into webView: WKWebView, url: URL) {
        guard HostPolicy.isInternal(url.host) else { return }
        webView.evaluateJavaScript(WebShims.share, completionHandler: nil)
        webView.evaluateJavaScript(WebShims.viewport, completionHandler: nil)
        webView.evaluateJavaScript(WebShims.blobDownload, completionHandler: nil)
    }

    private func presentShare(title: String, text: String, url: String) {
        // Same body composition as Android's share():
        // text, then URL on a new line, then the title as a last resort.
        var body = text
        if !url.isEmpty {
            if !body.isEmpty { body += "\n" }
            body += url
        }
        if body.isEmpty { body = title }

        let activityViewController = UIActivityViewController(
            activityItems: [body],
            applicationActivities: nil
        )
        if let popover = activityViewController.popoverPresentationController,
           let webView {
            popover.sourceView = webView
            popover.sourceRect = CGRect(
                x: webView.bounds.midX,
                y: webView.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        presentTopmost(activityViewController)
    }

    // MARK: External navigation

    /// Opens a URI in the corresponding system app (mail, dialer, maps, app
    /// schemes, `intent://` deep links, …), falling back to the link's
    /// `browser_fallback_url` for `intent://` links nothing can handle.
    private func openExternal(_ url: URL) {
        if url.scheme?.lowercased() == "intent" {
            if let fallback = intentFallbackURL(url) {
                openExternalURL(fallback)
                return
            }
            ToastCenter.shared.show(String.l10n("toast.external_link_unavailable"))
            return
        }
        openExternalURL(url)
    }

    private func openExternalURL(_ url: URL) {
        UIApplication.shared.open(url, options: [:]) { success in
            if !success {
                ToastCenter.shared.show(String.l10n("toast.external_link_unavailable"))
            }
        }
    }

    private func intentFallbackURL(_ url: URL) -> URL? {
        let raw = url.absoluteString
        guard let range = raw.range(of: "browser_fallback_url=") else { return nil }
        var value = String(raw[range.upperBound...])
        if let separator = value.firstIndex(of: ";") {
            value = String(value[..<separator])
        }
        let decoded = value.removingPercentEncoding ?? value
        return URL(string: decoded)
    }

    // MARK: Presentation helpers

    private func topViewController(from view: UIView?) -> UIViewController? {
        if let root = view?.window?.rootViewController {
            return root.topMostViewController()
        }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first { $0.isKeyWindow } ?? windows.first
        return window?.rootViewController?.topMostViewController()
    }

    private func presentTopmost(_ viewController: UIViewController) {
        guard let presenter = topViewController(from: webView) else { return }
        presenter.present(viewController, animated: true)
    }

    /// Presents a dialog over the web view's window. If presentation silently
    /// fails (e.g. the presenter is mid-dismissal), `onFailure` runs the JS
    /// completion handler so the page can never hang forever.
    private func present(
        _ viewController: UIViewController,
        on webView: WKWebView,
        onFailure: @escaping () -> Void
    ) {
        guard let presenter = topViewController(from: webView) else {
            onFailure()
            return
        }
        presenter.present(viewController, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak viewController] in
            if viewController?.presentingViewController == nil {
                onFailure()
            }
        }
    }
}

/// One-shot completion guard for the JavaScript dialog delegates: the alert
/// button, the cancel path and the presentation-failure fallback all race to
/// answer the page, and exactly one of them must win.
private final class Once {
    private var fired = false

    func run(_ block: () -> Void) {
        guard !fired else { return }
        fired = true
        block()
    }
}
