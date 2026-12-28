import Darwin
import Foundation
import UIKit

/// Crash + session logging for field diagnosis.
///
/// - Appends timestamped milestone lines to `Documents/CrashLogs/app.log`
///   (browsable in the Files app — the target enables UI file sharing).
/// - Records uncaught Objective-C exceptions and fatal signals
///   (SIGSEGV/SIGABRT/SIGILL/SIGBUS/SIGFPE) with stack traces, bracketed by
///   `=== CRASH ... ===` markers, written synchronously on the failing thread.
/// - On the next launch, rotates the previous session's log and, if it ended
///   in a crash, presents the newest crash report once (copiable).
///
/// A watchdog or `_exit` kill cannot be caught by design; the milestone trail
/// still shows exactly how far launch progressed before the process vanished.
/// Dyld failures before `main` never reach this code — use the device's
/// Analytics Data log for those (see ios/README.md).
enum CrashLogger {
    private static let queue = DispatchQueue(label: "ai.arena.mobile.crashlogger")
    private static let showedDefaultsKey = "crashLogger.lastShownMarker"
    private static var installed = false
    private static var logHandle: FileHandle?

    // MARK: Paths

    private static var directory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("CrashLogs", isDirectory: true)
    }

    private static var currentLogURL: URL {
        directory.appendingPathComponent("app.log")
    }

    private static var previousLogURL: URL {
        directory.appendingPathComponent("previous-session.log")
    }

    // MARK: Install

    static func install() {
        guard !installed else { return }
        installed = true

        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        // Rotate the previous session's log aside and start a fresh one.
        var pendingCrash: String?
        if fm.fileExists(atPath: currentLogURL.path) {
            try? fm.removeItem(at: previousLogURL)
            try? fm.moveItem(at: currentLogURL, to: previousLogURL)
            pendingCrash = lastCrashBlock(in: previousLogURL)
        }
        fm.createFile(atPath: currentLogURL.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: currentLogURL)
        try? logHandle?.seekToEnd()

        NSSetUncaughtExceptionHandler { exception in
            CrashLogger.recordCrash(
                title: "Uncaught exception \(exception.name.rawValue)",
                detail: exception.reason ?? "(no reason)",
                stack: exception.callStackSymbols.joined(separator: "\n")
            )
        }

        for signum in [SIGSEGV, SIGABRT, SIGILL, SIGBUS, SIGFPE] {
            signal(signum) { code in
                CrashLogger.recordSignal(code)
            }
        }

        log("launch pid=\(getpid())")

        if let pendingCrash {
            presentCrashReport(pendingCrash)
        }
    }

    // MARK: Milestone logging (synchronous on purpose)

    static func log(_ message: String) {
        // Synchronous (not async) so a line is on disk before the caller
        // proceeds — an async queue loses its tail when the process is
        // suspended (app switch) or killed right after launch, which made
        // early-launch deaths invisible in field logs (only the launch
        // line survived). log() is never called from the queue itself or
        // from the crash handlers, so queue.sync cannot deadlock.
        let line = "[\(timestamp())] \(message)\n"
        queue.sync { writeSynchronously(line) }
    }

    // MARK: Crash recording (synchronous, on the failing thread)

    private static func recordCrash(title: String, detail: String, stack: String) {
        let block = """

        === CRASH \(timestamp()) \(title) ===
        \(detail)
        \(stack)
        === END CRASH ===
        """
        writeSynchronously(block)
    }

    private static func recordSignal(_ signum: Int32) {
        let name: String
        switch signum {
        case SIGSEGV: name = "SIGSEGV (segmentation fault)"
        case SIGABRT: name = "SIGABRT (abort)"
        case SIGILL: name = "SIGILL (illegal instruction)"
        case SIGBUS: name = "SIGBUS (bus error)"
        case SIGFPE: name = "SIGFPE (floating-point exception)"
        default: name = "signal \(signum)"
        }
        recordCrash(
            title: name,
            detail: "Fatal signal \(signum) on thread \(Thread.current)",
            stack: Thread.callStackSymbols.joined(separator: "\n")
        )
        // Restore the default disposition and re-raise so the system still
        // produces its own crash report alongside ours.
        signal(signum, SIG_DFL)
        raise(signum)
    }

    private static func writeSynchronously(_ text: String) {
        guard let logHandle, let data = text.data(using: .utf8) else { return }
        try? logHandle.write(contentsOf: data)
    }

    // MARK: Previous-crash presentation

    private static func lastCrashBlock(in url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let tailData = data.count > 1_048_576 ? data.suffix(1_048_576) : data[...]
        guard let text = String(data: Data(tailData), encoding: .utf8),
              let markerRange = text.range(of: "=== CRASH ", options: .backwards)
        else { return nil }
        return String(text[markerRange.lowerBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func presentCrashReport(_ block: String) {
        let marker = String(block.prefix(48))
        guard UserDefaults.standard.string(forKey: showedDefaultsKey) != marker else { return }
        UserDefaults.standard.set(marker, forKey: showedDefaultsKey)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let presenter = keyWindowTopViewController() else { return }

            let cap = 3_500
            let message = block.count > cap
                ? String(block.prefix(cap)) + "\n…"
                : block
            let alert = UIAlertController(
                title: String.l10n("crash.title"),
                message: message + "\n\n" + String.l10n("crash.hint"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String.l10n("crash.copy"), style: .default) { _ in
                if let data = try? Data(contentsOf: previousLogURL),
                   let full = String(data: data, encoding: .utf8) {
                    UIPasteboard.general.string = full
                } else {
                    UIPasteboard.general.string = block
                }
            })
            alert.addAction(UIAlertAction(title: String.l10n("dialog.ok"), style: .cancel))
            presenter.present(alert, animated: true)
            log("presented previous crash report")
        }
    }

    private static func keyWindowTopViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first { $0.isKeyWindow } ?? windows.first
        return window?.rootViewController?.topMostViewController()
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
