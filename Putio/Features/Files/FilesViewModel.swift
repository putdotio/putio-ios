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

    var files: [PutioFile] = []
    private(set) var filesRequestedAt = 0

    func show(_ files: [PutioFile], requestedAt: Int) {
        SavedStartFromStore.shared.apply(to: files, requestedAt: requestedAt)
        self.files = files
        filesRequestedAt = requestedAt
    }

    func update(with saved: SavedStartFrom) -> PutioFile? {
        let file = files.first { $0.id == saved.fileID }
        file?.startFrom = saved.time
        return file
    }

    func getSelectableFiles() -> [PutioFile] {
        return files.filter {!$0.isSharedRoot}
    }
}
