import Foundation
import PutioSDK

class FilesViewModel {
    var fileID: Int = 0

    var file: PutioFile? {
        didSet {
            if let file = self.file {
                self.fileID = file.id
            }
        }
    }

    var files: [PutioFile] = [] {
        didSet { applySavedStartFrom() }
    }

    private var savedSinceLastFetch: [Int: Int] = [:]

    func willFetchFiles() {
        savedSinceLastFetch = [:]
    }

    func update(with saved: SavedStartFrom) -> PutioFile? {
        savedSinceLastFetch[saved.fileID] = saved.time
        let file = files.first { $0.id == saved.fileID }
        file?.startFrom = saved.time
        return file
    }

    private func applySavedStartFrom() {
        guard !savedSinceLastFetch.isEmpty else { return }
        for file in files {
            guard let startFrom = savedSinceLastFetch[file.id] else { continue }
            file.startFrom = startFrom
        }
    }

    func getSelectableFiles() -> [PutioFile] {
        return files.filter {!$0.isSharedRoot}
    }
}
