import Foundation
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Turns `WKWebView` download requests into files the user can keep.
///
/// The Arena web app produces three kinds of downloads, mirroring Android's
/// `DownloadHandler`:
///
/// - ordinary HTTPS links (attachments, exports) — handled by `WKDownload`,
///   which automatically carries the page's cookies because it shares the
///   default `WKWebsiteDataStore`;
/// - `blob:` URLs created by client-side JavaScript — intercepted by the blob
///   shim, resolved through the page's own Blob store, posted back as a data
///   URL and written to disk;
/// - `data:` URLs — decoded and written to disk.
///
/// iOS sandboxes apps away from the public Downloads folder, so finished files
/// are handed to `UIDocumentPickerViewController` (Files app) for the user to
/// pick a destination — the platform-standard equivalent of Android writing
/// straight to `Downloads/`.
final class DownloadHandler: NSObject, WKDownloadDelegate, UIDocumentPickerDelegate {
    /// Presents a view controller (the export picker) from the topmost screen.
    /// Wired by the coordinator; captures it weakly to avoid a cycle.
    var presenter: ((UIViewController) -> Void)?

    /// Blob data-URL ceiling (chars), same budget as Android's
    /// `MAX_BLOB_DATA_URL_LENGTH` (~48 MB of binary payload).
    private static let maxBlobDataURLLength = 64 * 1024 * 1024

    private var blobInProgress = false

    /// In-flight `WKDownload` → destination temp URL.
    private var destinations: [ObjectIdentifier: URL] = [:]

    /// Finished files waiting to be exported through the picker, in order.
    private var exportQueue: [URL] = []
    private var isExporting = false

    // MARK: - WKDownload (HTTPS downloads)

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        var fileName = Self.sanitizeFileName(suggestedFilename)
        if !fileName.contains("."), let mimeType = response.mimeType {
            fileName += "." + Self.extension(forMime: mimeType)
        }
        let url = Self.uniqueTemporaryURL(fileName: fileName)
        destinations[ObjectIdentifier(download)] = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = destinations.removeValue(forKey: ObjectIdentifier(download)) else {
            return
        }
        enqueueExport(url)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let url = destinations.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: url)
        }
        ToastCenter.shared.show(String.l10n("toast.download_failed"))
    }

    // MARK: - blob:/data: downloads (from the blob shim)

    func handleBlobStart() {
        if blobInProgress {
            ToastCenter.shared.show(String.l10n("toast.download_in_progress"))
            return
        }
        blobInProgress = true
    }

    func handleBlobError() {
        blobInProgress = false
        ToastCenter.shared.show(String.l10n("toast.download_failed"))
    }

    func handleBlobDownload(dataURL: String, filename: String, mime: String) {
        blobInProgress = false
        save(dataURL: dataURL, suggestedFilename: filename, mimeHint: mime)
    }

    func handleDataDownload(url: String, filename: String) {
        save(dataURL: url, suggestedFilename: filename, mimeHint: "")
    }

    private func save(dataURL: String, suggestedFilename: String, mimeHint: String) {
        guard dataURL.count <= Self.maxBlobDataURLLength else {
            ToastCenter.shared.show(String.l10n("toast.download_too_large"))
            return
        }
        guard let comma = dataURL.firstIndex(of: ",") else {
            ToastCenter.shared.show(String.l10n("toast.download_failed"))
            return
        }

        let header = String(dataURL[..<comma])
        let payload = String(dataURL[dataURL.index(after: comma)...])
        let isBase64 = header.lowercased().contains(";base64")
        let declaredMime: String
        if header.hasPrefix("data:") {
            declaredMime = String(
                header.dropFirst(5).split(separator: ";").first ?? ""
            )
        } else {
            declaredMime = ""
        }

        let effectiveMime = !mimeHint.isEmpty
            ? mimeHint
            : (!declaredMime.isEmpty ? declaredMime : "application/octet-stream")

        let bytes: Data?
        if isBase64 {
            bytes = Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
        } else {
            bytes = (payload.removingPercentEncoding ?? payload).data(using: .utf8)
        }

        guard let bytes, !bytes.isEmpty else {
            ToastCenter.shared.show(String.l10n("toast.download_failed"))
            return
        }

        var fileName = Self.sanitizeFileName(suggestedFilename)
        if !fileName.contains(".") {
            fileName += "." + Self.extension(forMime: effectiveMime)
        }

        let url = Self.uniqueTemporaryURL(fileName: fileName)
        do {
            try bytes.write(to: url, options: [.atomic])
            enqueueExport(url)
        } catch {
            ToastCenter.shared.show(String.l10n("toast.download_failed"))
        }
    }

    // MARK: - Export picker

    private func enqueueExport(_ fileURL: URL) {
        exportQueue.append(fileURL)
        presentNextExportIfNeeded()
    }

    private func presentNextExportIfNeeded() {
        guard !isExporting, let fileURL = exportQueue.first else { return }

        guard let presenter else {
            // Nowhere to present from: drop the queue rather than leak temps.
            exportQueue.removeAll()
            return
        }

        isExporting = true
        let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        presenter(picker)
        // If presentation silently failed (presenter mid-transition), don't
        // stall the queue forever: drop the temp file and move on.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak picker] in
            guard let self, let picker, self.isExporting,
                  self.exportQueue.first == fileURL,
                  picker.presentingViewController == nil
            else { return }
            self.finishCurrentExport(message: nil)
        }
    }

    private func finishCurrentExport(message: String?) {
        guard let fileURL = exportQueue.first else {
            isExporting = false
            return
        }
        exportQueue.removeFirst()
        isExporting = false
        try? FileManager.default.removeItem(at: fileURL)
        if let message {
            ToastCenter.shared.show(message)
        }
        presentNextExportIfNeeded()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finishCurrentExport(message: String.l10n("toast.download_saved"))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finishCurrentExport(message: nil)
    }

    // MARK: - Filename helpers (ported from Android's DownloadHandler)

    private static func extension(forMime mimeType: String) -> String {
        UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "bin"
    }

    private static func uniqueTemporaryURL(fileName: String) -> URL {
        let directory = FileManager.default.temporaryDirectory
        var candidate = directory.appendingPathComponent(fileName)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let nsName = fileName as NSString
            let base = nsName.deletingPathExtension
            let ext = nsName.pathExtension
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }

    private static func sanitizeFileName(_ candidate: String) -> String {
        var name = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = "arena-download"
        }
        // Strip path separators and characters illegal on iOS/Finder volumes.
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.controlCharacters)
        name = name.components(separatedBy: illegal).joined(separator: "_")
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        if name.isEmpty {
            name = "arena-download"
        }
        if name.count > 120 {
            let nsName = name as NSString
            let ext = nsName.pathExtension
            if !ext.isEmpty && ext.count <= 11 {
                let keep = 120 - ext.count - 1
                name = String(name.prefix(keep)) + "." + ext
            } else {
                name = String(name.prefix(120))
            }
        }
        return name
    }
}
