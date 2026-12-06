import UIKit
import UniformTypeIdentifiers
import PutioSDK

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

    static let didChange = Notification.Name("PutioOriginalFileExportDidChange")

    private(set) static var active: [Int: OriginalFileExport] = [:]

    private(set) var isDownloading = false
    private(set) var completedBytes: Int64 = 0
    private(set) var totalBytes: Int64

    var fileID: Int { file.id }

    var fractionCompleted: Float {
        guard totalBytes > 0 else { return 0 }
        return Float(min(Double(completedBytes) / Double(totalBytes), 1))
    }

    private let file: PutioFile
    private let request: URLRequest
    private let fileName: String
    private let stagingDirectory = FileManager.default.temporaryDirectory
        .appending(path: "OriginalExports")
        .appending(path: UUID().uuidString)
    private weak var presenter: UIViewController?

    private var accessedFolder: URL?
    private var task: URLSessionDownloadTask?
    private var progressObservation: NSKeyValueObservation?
    private var lastShownPermille = -1
    private var isFinished = false

    init(file: PutioFile, request: URLRequest, presenter: UIViewController) {
        self.file = file
        self.request = request
        self.totalBytes = file.size
        self.fileName = Self.exportFileName(name: file.name, id: file.id)
        self.presenter = presenter
    }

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

    nonisolated static func availableDestination(for fileName: String, in folder: URL) -> URL {
        let candidate = folder.appending(path: fileName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let base = (fileName as NSString).deletingPathExtension
        let pathExtension = (fileName as NSString).pathExtension
        var number = 2
        while true {
            let name = pathExtension.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(pathExtension)"
            let candidate = folder.appending(path: name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    nonisolated static func transferFailureMessage(for error: Error) -> String {
        if (error as? HTTPStatusError)?.statusCode == 404 {
            return NSLocalizedString("The original version of this file has been deleted from your put.io account.", comment: "")
        }
        return NSLocalizedString("The download didn't finish. Check your connection and try again.", comment: "")
    }

    nonisolated static func outcome(location: URL?, response: URLResponse?, error: Error?, destination: URL) -> Outcome {
        if let error {
            if (error as? URLError)?.code == .cancelled { return .cancelled }
            return .transferFailed(error)
        }
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            return .transferFailed(HTTPStatusError(statusCode: status))
        }
        guard let location else { return .transferFailed(URLError(.badServerResponse)) }

        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destination)
            return .downloaded(destination)
        } catch {
            return .saveFailed(error)
        }
    }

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

    private func download(into folder: URL) {
        if folder.startAccessingSecurityScopedResource() { accessedFolder = folder }
        isDownloading = true
        announce()

        let staged = stagingDirectory.appending(path: fileName)
        let task = MediaPreviewSession.shared.downloadTask(with: request) { [weak self] location, response, error in
            let outcome = Self.outcome(location: location, response: response, error: error, destination: staged)
            DispatchQueue.main.async { self?.handle(outcome, folder: folder) }
        }
        self.task = task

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
        let permille = Int(fractionCompleted * 1000)
        guard permille != lastShownPermille else { return }
        lastShownPermille = permille
        announce()
    }

    private func handle(_ outcome: Outcome, folder: URL) {
        progressObservation = nil
        task = nil

        switch outcome {
        case .downloaded(let staged):
            let fileName = fileName
            Task.detached {
                let result = Result { try Self.moveIntoFolder(staged, folder: folder, fileName: fileName) }
                await MainActor.run { self.handleSave(result) }
            }

        case .cancelled:
            finish()

        case .transferFailed(let error):
            log.error("[OriginalFileExport] Download failed: \(error)")
            presentFailure(message: Self.transferFailureMessage(for: error))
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
        accessedFolder?.stopAccessingSecurityScopedResource()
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
