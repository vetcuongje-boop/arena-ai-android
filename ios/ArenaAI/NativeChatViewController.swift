import UIKit

/// Native Arena chat screen (no WKWebView): the UI is plain UIKit and the
/// conversation runs over Arena's official API (`ArenaAPIClient`), so it
/// works identically on every iOS version we support — including iOS 16.3,
/// whose WebKit cannot even parse arena.ai's web bundle. Requires the user's
/// own Arena API key (platform.arena.ai → API Keys), entered via the gear
/// button and stored in UserDefaults (TODO: move to Keychain).
///
/// v1 scope: text chat with streaming, model picker. Not included: battle
/// (anonymous A/B voting — not part of the official API), image/file uploads,
/// web conversation history sync, markdown rendering (plain text for now).
final class NativeChatViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let inputTextView = UITextView()
    private let sendButton = UIButton(type: .system)
    private let modelButton = UIButton(type: .system)
    private let keyButton = UIButton(type: .system)
    private let hintLabel = UILabel()

    private var modelID = "arena-auto"
    private var models: [String] = ["arena-auto"]
    private var history: [(role: String, content: String)] = []
    private var streamingLabel: UILabel?
    private var isStreaming = false

    private var apiKey: String {
        get { UserDefaults.standard.string(forKey: "arena.apiKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "arena.apiKey") }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        CrashLogger.log("NativeChat viewDidLoad")
        view.backgroundColor = .black

        let header = UIView()
        header.backgroundColor = .black
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        modelButton.setTitle(modelID, for: .normal)
        modelButton.setTitleColor(.white, for: .normal)
        modelButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        modelButton.translatesAutoresizingMaskIntoConstraints = false
        modelButton.addTarget(self, action: #selector(modelButtonTapped), for: .touchUpInside)
        header.addSubview(modelButton)

        keyButton.setImage(UIImage(systemName: "gearshape"), for: .normal)
        keyButton.tintColor = .white
        keyButton.translatesAutoresizingMaskIntoConstraints = false
        keyButton.addTarget(self, action: #selector(keyButtonTapped), for: .touchUpInside)
        header.addSubview(keyButton)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            modelButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            modelButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            keyButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            keyButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            keyButton.widthAnchor.constraint(equalToConstant: 40),
            keyButton.heightAnchor.constraint(equalToConstant: 40),
        ])

        let inputBar = UIView()
        inputBar.backgroundColor = .black
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inputBar)

        inputTextView.backgroundColor = UIColor(white: 0.15, alpha: 1)
        inputTextView.textColor = .white
        inputTextView.tintColor = .white
        inputTextView.font = .systemFont(ofSize: 16)
        inputTextView.layer.cornerRadius = 10
        inputTextView.translatesAutoresizingMaskIntoConstraints = false
        inputBar.addSubview(inputTextView)

        sendButton.setTitle(String.l10n("chat.send"), for: .normal)
        sendButton.setTitleColor(.white, for: .normal)
        sendButton.backgroundColor = .systemBlue
        sendButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        sendButton.layer.cornerRadius = 10
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        inputBar.addSubview(sendButton)

        NSLayoutConstraint.activate([
            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            inputBar.topAnchor.constraint(equalTo: inputTextView.topAnchor, constant: -8),
            inputTextView.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor, constant: 12),
            inputTextView.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -8),
            inputTextView.heightAnchor.constraint(equalToConstant: 44),
            sendButton.leadingAnchor.constraint(equalTo: inputTextView.trailingAnchor, constant: 8),
            sendButton.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor, constant: -12),
            sendButton.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -8),
            sendButton.heightAnchor.constraint(equalToConstant: 44),
            sendButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        stackView.axis = .vertical
        stackView.spacing = 10
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        hintLabel.text = apiKey.isEmpty ? String.l10n("chat.no_key") : String.l10n("chat.placeholder")
        hintLabel.textColor = UIColor(white: 0.65, alpha: 1)
        hintLabel.font = .systemFont(ofSize: 14)
        hintLabel.numberOfLines = 0
        hintLabel.textAlignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(hintLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            stackView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 12),
            stackView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -12),
        ])

        if !apiKey.isEmpty {
            refreshModels()
        }
    }

    // MARK: - Header actions

    @objc private func keyButtonTapped() {
        let alert = UIAlertController(
            title: String.l10n("chat.key_title"),
            message: String.l10n("chat.key_message"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = "sk-…"
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: String.l10n("dialog.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String.l10n("chat.save"), style: .default) { [weak self] _ in
            guard let self else { return }
            let value = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            self.apiKey = value
            CrashLogger.log(value.isEmpty ? "API key cleared" : "API key saved (len \(value.count))")
            if !value.isEmpty {
                self.refreshModels()
            }
            if self.history.isEmpty {
                self.hintLabel.text = value.isEmpty
                    ? String.l10n("chat.no_key")
                    : String.l10n("chat.placeholder")
            }
        })
        present(alert, animated: true)
    }

    @objc private func modelButtonTapped() {
        if apiKey.isEmpty {
            keyButtonTapped()
            return
        }
        let picker = ModelPickerViewController(models: models, selectedID: modelID)
        picker.onSelect = { [weak self] id in
            guard let self else { return }
            self.modelID = id
            self.modelButton.setTitle(id, for: .normal)
            CrashLogger.log("model selected: \(id)")
        }
        let nav = UINavigationController(rootViewController: picker)
        present(nav, animated: true)
    }

    private func refreshModels() {
        let key = apiKey
        guard !key.isEmpty else { return }
        Task { [weak self] in
            do {
                let ids = try await ArenaAPIClient.fetchModelIDs(apiKey: key)
                await MainActor.run {
                    guard let self else { return }
                    self.models = ids
                    if !ids.contains(self.modelID) {
                        self.modelID = ids.first ?? "arena-auto"
                        self.modelButton.setTitle(self.modelID, for: .normal)
                    }
                    CrashLogger.log("models fetched: \(ids.count)")
                }
            } catch {
                await MainActor.run {
                    self?.showError(error)
                }
            }
        }
    }

    // MARK: - Sending

    @objc private func sendTapped() {
        let text = inputTextView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        guard !apiKey.isEmpty else {
            keyButtonTapped()
            return
        }

        hintLabel.removeFromSuperview()
        history.append((role: "user", content: text))
        addBubble(text: text, isUser: true)
        inputTextView.text = ""
        scrollToBottom()

        let assistantLabel = addBubble(text: "", isUser: false)
        streamingLabel = assistantLabel
        isStreaming = true
        sendButton.isEnabled = false

        let key = apiKey
        let model = modelID
        let messages = history
        CrashLogger.log("chat send started (model \(model), \(messages.count) msgs)")
        Task { [weak self] in
            do {
                try await ArenaAPIClient.streamChat(
                    apiKey: key, model: model, messages: messages
                ) { delta in
                    DispatchQueue.main.async {
                        assistantLabel.text = (assistantLabel.text ?? "") + delta
                        self?.scrollToBottom()
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    let finalText = assistantLabel.text ?? ""
                    if !finalText.isEmpty {
                        self.history.append((role: "assistant", content: finalText))
                    }
                    self.streamingLabel = nil
                    self.isStreaming = false
                    self.sendButton.isEnabled = true
                    CrashLogger.log("chat stream finished (\(finalText.count) chars)")
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.streamingLabel = nil
                    self.isStreaming = false
                    self.sendButton.isEnabled = true
                    self.showError(error)
                }
            }
        }
    }

    private func showError(_ error: Error) {
        let message: String
        if let apiError = error as? ArenaAPIError {
            switch apiError {
            case .http(let status, let body):
                let snippet = String(body.prefix(300))
                message = "HTTP \(status)\n\(snippet)"
            case .malformedResponse:
                message = String.l10n("chat.error_title")
            }
        } else {
            message = error.localizedDescription
        }
        CrashLogger.log("chat error: \(message.prefix(200))")
        if let streamingLabel, !(streamingLabel.text ?? "").isEmpty {
            streamingLabel.text = (streamingLabel.text ?? "") + "\n\n⚠️ " + message
        } else {
            let label = addBubble(text: "⚠️ " + message, isUser: false)
            streamingLabel = label
        }
        scrollToBottom()
    }

    // MARK: - Bubbles

    @discardableResult
    private func addBubble(text: String, isUser: Bool) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 16)
        label.textColor = .white
        label.text = text
        label.backgroundColor = isUser
            ? UIColor.systemBlue.withAlphaComponent(0.55)
            : UIColor(white: 0.18, alpha: 1)
        label.layer.cornerRadius = 12
        label.layer.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false

        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: row.topAnchor),
            label.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: isUser ? 48 : 0),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: isUser ? 0 : -48),
        ])
        // Text padding inside the bubble.
        label.text = text.isEmpty ? "" : " \(text) "
        stackView.addArrangedSubview(row)
        return label
    }

    private func scrollToBottom() {
        view.layoutIfNeeded()
        let targetY = max(
            0,
            scrollView.contentSize.height - scrollView.bounds.height
                + scrollView.contentInset.bottom
        )
        scrollView.setContentOffset(CGPoint(x: 0, y: targetY), animated: true)
    }
}

// MARK: - Model picker

private final class ModelPickerViewController: UITableViewController {
    private let models: [String]
    private let selectedID: String
    var onSelect: ((String) -> Void)?

    init(models: [String], selectedID: String) {
        self.models = models
        self.selectedID = selectedID
        super.init(style: .plain)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String.l10n("chat.pick_model")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped)
        )
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        models.count
    }

    override func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let id = models[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = id
        cell.contentConfiguration = content
        cell.accessoryType = id == selectedID ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = models[indexPath.row]
        dismiss(animated: true) { [weak self] in
            self?.onSelect?(id)
        }
    }
}
