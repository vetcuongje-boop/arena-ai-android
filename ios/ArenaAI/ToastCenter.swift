import Combine
import Foundation

/// Minimal transient-message center, the iOS counterpart of Android's `Toast`s
/// ("Download started", "Secure connection failed…", …).
///
/// `show` is safe to call from any thread: the publication hops to the main
/// queue, which is also the only place `@Published` state is mutated.
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    @Published private(set) var message: String?

    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.publish(message)
        }
    }

    private func publish(_ message: String) {
        dismissTask?.cancel()
        self.message = message
        dismissTask = Task { [weak self] in
            // `Task.sleep(nanoseconds:)` keeps this compiling on the iOS 15
            // deployment target; the Duration-based overload needs iOS 16.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}

extension String {
    /// Localized-string lookup against `Localizable.strings`
    /// (English `en.lproj` + Vietnamese `vi.lproj`). Returns the key itself
    /// when no translation exists, so a missing entry degrades to readable UI.
    static func l10n(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }
}
