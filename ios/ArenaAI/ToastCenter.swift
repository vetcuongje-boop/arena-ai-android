import Foundation

extension Notification.Name {
    /// Posted by `ToastCenter` with the message string as `object`.
    static let arenaToast = Notification.Name("ai.arena.mobile.toast")
}

/// Minimal transient-message center, the iOS counterpart of Android's `Toast`s
/// ("Download started", "Secure connection failed…", …).
///
/// Deliberately free of Combine/SwiftUI (see `ArenaAIApp.swift`): `show` posts
/// a notification that the root view controller observes on the main queue and
/// renders as a capsule label, so the toast system has no framework baggage.
/// Safe to call from any thread.
final class ToastCenter {
    static let shared = ToastCenter()

    private init() {}

    func show(_ message: String) {
        NotificationCenter.default.post(name: .arenaToast, object: message)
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
