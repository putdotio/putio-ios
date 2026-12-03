import UIKit
import UniformTypeIdentifiers
import PutioSDK

/// Saves a file's original bytes, as put.io stores them, into a folder the
/// person picks in Files. The folder comes first, then the download runs while
/// they keep browsing, with progress on the file's row. This isn't an offline
/// download: the copy never shows in Downloads, and the app keeps nothing.
///
/// Exports outlive the screen that started them, so they live in `active`,
/// keyed by file ID, and announce changes through `didChange`.
@MainActor
final class OriginalFileExport: NSObject {
    enum Outcome {
        case downloaded(URL)
        case cancelled
        case transferFailed(Error)
        case saveFailed(Error)
    }

    struct HTTPStatusError: Error {
        let statusCode: Int
    }

    /// Posted on the main queue with the export as its object whenever one
    /// starts, makes progress, or ends.
    static let didChange = Notification.Name("PutioOriginalFileExportDidChange")

    private(set) static var active: [Int: OriginalFileExport] = [:]

    let fileID: Int
    /// Set once a folder is picked; until then the row shows nothing.
    private(set) var isDownloading = false
    private(set) var completedBytes: Int64 = 0
    private(set) var totalBytes: Int64

    var fractionCompleted: Float {
        guard totalBytes > 0 else { return 0 }
        return Float(min(Double(completedBytes) / Double(totalBytes), 1))
    }

    private let file: PutioFile
    private let request: URLRequest
    private let fileName: String
    private let stagingDirectory: URL
    private weak var presenter: UIViewController?

    private var folder: URL?
    private var isAccessingFolder = false
    private var task: URLSessionDownloadTask?
    private var progressObservation: NSKeyValueObservation?
    private var lastShownPermille = -1
    private var isFinished = false

    init(
        file: PutioFile,
        request: URLRequest,
        presenter: UIViewController,
        stagingDirectory: URL = FileManager.default.temporaryDirectory
            .appending(path: "OriginalExports")
            .appending(path: UUID().uuidString)
    ) {
        self.fileID = file.id
        self.file = file
        self.request = request
        self.totalBytes = file.size
        self.fileName = Self.exportFileName(name: file.name, id: file.id)
        self.stagingDirectory = stagingDirectory
        self.presenter = presenter
    }

    // MARK: - Pure helpers

    /// A name the file system accepts, keeping the original extension.
    nonisolated static func exportFileName(name: String, id: Int) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "." })
        return cleaned.isEmpty ? "putio-\(id)" : String(cleaned)
    }

    nonisolated static func hasRoom(for size: Int64, in directory: URL = FileManager.default.temporaryDirectory) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else { return true }
        return available >= size
    }

    /// The first of `Movie.mkv`, `Movie 2.mkv`, `Movie 3.mkv`… not already in
    /// `folder`, so saving never replaces something the person has.
    nonisolated static func availableDestination(
        for fileName: String,
        in folder: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let candidate = folder.appending(path: fileName)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }

        let base = (fileName as NSString).deletingPathExtension
        let pathExtension = (fileName as NSString).pathExtension
        var number = 2
        while true {
            let name = pathExtension.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(pathExtension)"
            let candidate = folder.appending(path: name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Runs on URLSession's queue: the downloaded file is gone once the
    /// completion handler returns, so it moves here before anything else.
    nonisolated static func outcome(
        location: URL?,
        response: URLResponse?,
        error: Error?,
        destination: URL,
        fileManager: FileManager = .default
    ) -> Outcome {
        if let error {
            if (error as? URLError)?.code == .cancelled { return .cancelled }
            return .transferFailed(error)
        }
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            return .transferFailed(HTTPStatusError(statusCode: status))
        }
        guard let location else { return .transferFailed(URLError(.badServerResponse)) }

        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: location, to: destination)
            return .downloaded(destination)
        } catch {
            return .saveFailed(error)
        }
    }

    /// Moves the staged download into the picked folder under a free name,
    /// coordinated so a file provider such as iCloud Drive sees the write.
    nonisolated static func moveIntoFolder(_ staged: URL, folder: URL, fileName: String) throws -> URL {
        let destination = availableDestination(for: fileName, in: folder)
        var coordinatorError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinatorError) { url in
            do {
                try FileManager.default.moveItem(at: staged, to: url)
            } catch {
                moveError = error
            }
        }
        if let error = coordinatorError ?? moveError { throw error }
        return destination
    }

    // MARK: - Flow

    /// Asks for a folder; the download starts once one is picked.
    func begin() {
        guard let presenter else { return }
        Self.active[fileID] = self

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func cancel() {
        task?.cancel()
    }

    /// `MediaPreviewSession` rather than `URLSession.shared`, so mocked e2e
    /// runs serve the original from fixtures like image and PDF previews do.
    private func download(into folder: URL, session: URLSession = MediaPreviewSession.shared) {
        self.folder = folder
        isAccessingFolder = folder.startAccessingSecurityScopedResource()
        isDownloading = true
        announce()

        let staged = stagingDirectory.appending(path: fileName)
        let task = session.downloadTask(with: request) { [weak self] location, response, error in
            let outcome = Self.outcome(location: location, response: response, error: error, destination: staged)
            DispatchQueue.main.async { self?.handle(outcome) }
        }
        self.task = task

        // Byte counts, not `task.progress`: that reports a placeholder 5 of 100
        // units until the response arrives, and stays there without a Content-Length.
        progressObservation = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
            let completed = task.countOfBytesReceived
            let total = task.countOfBytesExpectedToReceive
            DispatchQueue.main.async { self?.updateProgress(completed: completed, total: total) }
        }

        task.resume()
    }

    private func updateProgress(completed: Int64, total: Int64) {
        guard !isFinished else { return }
        if total > 0 { totalBytes = total }
        completedBytes = completed
        // Tenths of a percent keep the bar smooth without redrawing per packet.
        let permille = Int(fractionCompleted * 1000)
        guard permille != lastShownPermille else { return }
        lastShownPermille = permille
        announce()
    }

    private func handle(_ outcome: Outcome) {
        progressObservation = nil
        task = nil

        switch outcome {
        case .downloaded(let staged):
            guard let folder else { return finish() }
            let fileName = fileName
            Task.detached {
                let result = Result { try Self.moveIntoFolder(staged, folder: folder, fileName: fileName) }
                await MainActor.run { self.handleSave(result) }
            }

        case .cancelled:
            finish()

        case .transferFailed(let error):
            log.error("[OriginalFileExport] Download failed: \(error)")
            presentFailure(
                message: NSLocalizedString("The download didn't finish. Check your connection and try again.", comment: "")
            )
            finish()

        case .saveFailed(let error):
            InternalFailurePresenter.log(
                "Unable to keep downloaded original for export",
                context: "OriginalFileExport.saveFailed",
                error: error
            )
            InternalFailurePresenter.present(on: alertHost, screen: .files)
            finish()
        }
    }

    private func handleSave(_ result: Result<URL, Error>) {
        if case .failure(let error) = result {
            log.error("[OriginalFileExport] Couldn't write to the picked folder: \(error)")
            presentFailure(
                message: NSLocalizedString("The file couldn't be written to that folder. Pick another folder and try again.", comment: "")
            )
        }
        finish()
    }

    private func presentFailure(message: String) {
        let alert = UIAlertController(
            title: String(format: NSLocalizedString("Couldn't Save %@", comment: "Title when saving a file's original fails; the file name."), file.name),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Close", comment: ""), style: .cancel))
        alertHost?.present(alert, animated: true)
    }

    /// The screen that started the export may be gone by the time it fails, so
    /// alerts go on whatever is frontmost in its navigation stack.
    private var alertHost: UIViewController? {
        var host = presenter?.navigationController ?? presenter
        while let presented = host?.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }
        return host
    }

    private func announce() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        task?.cancel()
        progressObservation = nil
        if isAccessingFolder { folder?.stopAccessingSecurityScopedResource() }
        try? FileManager.default.removeItem(at: stagingDirectory)
        Self.active[fileID] = nil
        announce()
    }
}

extension OriginalFileExport: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folder = urls.first else { return finish() }
        download(into: folder)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish()
    }
}

extension FilesViewController {
    func saveOriginalToFiles(_ file: PutioFile) {
        if presentAccountNoticeInsteadOfPlayback() { return }
        guard OriginalFileExport.active[file.id] == nil else { return }

        guard OriginalFileExport.hasRoom(for: file.size) else {
            let alert = UIAlertController(
                title: NSLocalizedString("Not Enough Space", comment: ""),
                message: String(
                    format: NSLocalizedString("Saving this file needs %@ free on this device.", comment: ""),
                    ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
                ),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("Close", comment: ""), style: .cancel))
            return present(alert, animated: true)
        }

        Task { @MainActor in
            guard let token = try? await api.resolveMediaToken() else {
                return self.presentMediaTokenUnavailable()
            }

            guard let request = URLRequest(headerAuthorizedMediaURL: file.getDownloadURL(downloadToken: token)) else {
                return InternalFailurePresenter.logAndPresent(
                    on: self,
                    screen: .files,
                    logMessage: "Unable to build original download request for file \(file.id)",
                    context: "FilesViewController.saveOriginalToFiles"
                )
            }

            // A second tap may have started one while the token resolved.
            guard OriginalFileExport.active[file.id] == nil else { return }
            OriginalFileExport(file: file, request: request, presenter: self).begin()
        }
    }

    @objc func originalFileExportDidChange(_ notification: Notification) {
        guard let export = notification.object as? OriginalFileExport else { return }
        let isActive = OriginalFileExport.active[export.fileID] === export
        for case let cell as FilesTableViewCell in tableView.visibleCells where cell.fileID == export.fileID {
            cell.showExportProgress(isActive ? export : nil)
        }
    }
}
