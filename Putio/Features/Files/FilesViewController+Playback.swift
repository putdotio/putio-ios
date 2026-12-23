import UIKit
import AVKit
import PutioSDK

extension FilesViewController {
    func openInVLC(_ file: PutioFile) {
        if presentAccountNoticeInsteadOfPlayback() {
            return
        }

        guard let vlcURL = URL(string: "vlc://") else {
            return InternalFailurePresenter.logAndPresent(on: self, screen: .files, logMessage: "Unable to construct VLC URL scheme", context: "FilesViewController.openInVLC.scheme")
        }

        if UIApplication.shared.canOpenURL(vlcURL) {
            let loadingAlert = UIAlertController(
                title: NSLocalizedString("Processing...", comment: ""),
                message: "",
                preferredStyle: .alert
            )
            present(loadingAlert, animated: true)

            api.getFile(fileID: file.id, query: PutioFileDetailsQuery(streamURL: file.type == .video)) { result in
                loadingAlert.dismiss(animated: true) {
                    switch result {
                    case .success(let file):
                        Task { @MainActor in
                            let streamURLString: String
                            if file.type == .video {
                                streamURLString = file.streamURL
                            } else {
                                guard let mediaToken = try? await api.fetchMediaToken() else {
                                    return self.presentMediaTokenUnavailable()
                                }
                                streamURLString = file.getAudioStreamURL(downloadToken: mediaToken).absoluteString
                            }

                            guard let destinationURL = URL(string: "vlc://\(streamURLString)") else {
                                return InternalFailurePresenter.logAndPresent(
                                    on: self,
                                    screen: .files,
                                    logMessage: "Unable to construct VLC destination URL for file \(file.id)",
                                    context: "FilesViewController.openInVLC.destination"
                                )
                            }

                            UIApplication.shared.open(destinationURL, options: [:], completionHandler: nil)
                        }

                    case .failure(let error):
                        let errorAlert = UIAlertController(
                            title: NSLocalizedString("Oops, an error occurred :(", comment: ""),
                            message: error.message,
                            preferredStyle: .alert
                        )

                        errorAlert.addAction(UIAlertAction(title: NSLocalizedString("Close", comment: ""), style: .cancel))
                        self.present(errorAlert, animated: true)
                    }
                }
            }
        } else {
            guard let appStoreURL = URL(string: "https://apps.apple.com/app/vlc-for-mobile/id650377962") else {
                return InternalFailurePresenter.logAndPresent(on: self, screen: .files, logMessage: "Unable to construct VLC App Store URL", context: "FilesViewController.openInVLC.appStore")
            }

            UIApplication.shared.open(appStoreURL, options: [:], completionHandler: nil)
        }
    }
}

extension FilesViewController {
    @objc func savedStartFromDidChange(_ notification: Notification) {
        guard let saved = notification.object as? SavedStartFrom, let file = viewModel.update(with: saved) else { return }
        for case let cell as FilesTableViewCell in tableView.visibleCells where cell.fileID == file.id {
            cell.updatePlaybackMark(for: file, playedThresholdPercent: userSettings.playedThresholdPercent)
        }
    }
}

extension FilesViewController: AVPlayerViewControllerDelegate {
    func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard let videoPlayerViewController = playerViewController as? VideoPlayerViewController else {
            return InternalFailurePresenter.log("PiP start received for unexpected player controller", context: "FilesViewController.pipStart")
        }

        videoPlayerViewController.handlePictureInPictureDidStart()
    }

    func playerViewController(_ playerViewController: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard let videoPlayerViewController = playerViewController as? VideoPlayerViewController else {
            InternalFailurePresenter.log("PiP restore received for unexpected player controller", context: "FilesViewController.pipRestore")
            completionHandler(false)
            return
        }

        present(videoPlayerViewController, animated: true) {
            videoPlayerViewController.handlePictureInPictureDidStop()
            completionHandler(true)
        }
    }
}

extension FilesViewController: MoveFilesViewControllerDelegate {
    func moveFilesCompleted() {
        stopEditing()
        fetchData()
    }

    func moveFilesCancelled() {
        stopEditing()
        fetchData()
    }
}

extension FilesViewController {
    func createDownload(from file: PutioFile) {
        let didAccept = file.type == .video
            ? VideoDownloadManager.sharedInstance.createDownload(from: file)
            : AudioDownloadManager.sharedInstance.createDownload(from: file)
        guard !didAccept else { return }
        InternalFailurePresenter.present(
            on: self,
            screen: .files,
            title: NSLocalizedString("Downloads Unavailable", comment: ""),
            message: NSLocalizedString("Downloads from your previous account couldn't be removed yet. Try again in a moment.", comment: "")
        )
    }
}

extension FilesViewController: VideoConversionViewControllerDelegate {
    func videoConversionFinished(for file: PutioFile, intention: VideoConversionIntention) {
        switch intention {
        case .download:
            createDownload(from: file)
        case .play:
            presentFile(file)
        }
    }

    func videoConversionControllerDismissedBeforeFinish() {}
}
