import UIKit
import ImageIO
import PutioSDK

class ImageViewController: UIViewController {
    var file: PutioFile?
    var previewSession = MediaPreviewSession.shared
    private var request: URLSessionDataTask?
    private var tokenFetch: Task<Void, Never>?
    private var openSignpost: PerfSignpost.Interval?

    @IBOutlet weak var imageView: UIImageView!
    @IBOutlet weak var activityIndicator: UIActivityIndicatorView!
    @IBOutlet weak var loadingText: UILabel!

    deinit {
        cancelRequest()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        if let file {
            title = file.name
            openSignpost = PerfSignpost.begin("ImageOpen")
            loadImage()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            cancelRequest()
        }
    }

    func loadImage() {
        guard let file else {
            finishLoading()
            return presentErrorMessage(message: NSLocalizedString("An error occurred while fetching the image", comment: ""))
        }

        tokenFetch = Task { @MainActor [weak self] in
            let mediaToken = try? await api.fetchMediaToken()
            guard let self, !Task.isCancelled else { return }
            self.tokenFetch = nil
            guard let mediaToken,
                  let preview = URLRequest(headerAuthorizedMediaURL: file.getDownloadURL(downloadToken: mediaToken)) else {
                self.finishLoading()
                return self.presentErrorMessage(message: NSLocalizedString("An error occurred while fetching the image", comment: ""))
            }
            self.loadImage(with: preview)
        }
    }

    private func loadImage(with preview: URLRequest) {
        let maxPixelSize = ImagePreviewDecoder.maxPixelSize(on: navigationController?.view.window ?? view.window)

        request = previewSession.dataTask(with: preview) { [weak self] data, response, error in
            if (error as? URLError)?.code == .cancelled { return }

            guard let data = MediaPreviewSession.body(data, of: response) else {
                let message = MediaPreviewSession.fetchFailureMessage(
                    for: response,
                    otherwise: NSLocalizedString("An error occurred while fetching the image", comment: "")
                )
                return DispatchQueue.main.async { [weak self] in
                    guard let self, self.request != nil else { return }
                    self.finishLoading()
                    self.presentErrorMessage(message: message)
                    self.endOpenSignpost()
                }
            }

            guard self != nil else { return }

            DispatchQueue.global(qos: .userInitiated).async {
                let image = ImagePreviewDecoder.decode(data, maxPixelSize: maxPixelSize)

                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request != nil else { return }
                    self.finishLoading()

                    guard let image else {
                        self.presentErrorMessage(message: NSLocalizedString("An error occurred while displaying the image", comment: ""))
                        return self.endOpenSignpost()
                    }

                    self.imageView.image = image
                    self.imageView.isAccessibilityElement = true
                    self.imageView.accessibilityLabel = self.file?.name
                    self.imageView.accessibilityIdentifier = "putio-preview-content"
                    self.endOpenSignpost()
                }
            }
        }
        request?.resume()
    }

    private func cancelRequest() {
        tokenFetch?.cancel()
        tokenFetch = nil
        request?.cancel()
        request = nil
        endOpenSignpost(afterCommit: false)
    }

    private func endOpenSignpost(afterCommit: Bool = true) {
        guard let signpost = openSignpost else { return }
        openSignpost = nil
        if afterCommit {
            PerfSignpost.endAfterCommit(signpost)
        } else {
            PerfSignpost.end(signpost)
        }
    }

    private func finishLoading() {
        activityIndicator.stopAnimating()
        loadingText.isHidden = true
    }

    func presentErrorMessage(message: String) {
        let errorAlert = UIAlertController(
            title: NSLocalizedString("Oops!", comment: ""),
            message: message,
            preferredStyle: .alert
        )

        let goBackAction = UIAlertAction(title: NSLocalizedString("Go Back", comment: ""), style: .default) { (_) in
            self.navigationController?.popViewController(animated: true)
        }

        errorAlert.addAction(goBackAction)
        present(errorAlert, animated: true, completion: nil)
    }
}

enum ImagePreviewDecoder {
    static func maxPixelSize(on window: UIWindow?) -> Int? {
        guard let bounds = window?.windowScene?.screen.nativeBounds else { return nil }
        return Int(max(bounds.width, bounds.height))
    }

    static func decode(_ data: Data, maxPixelSize: Int?) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let maxPixelSize {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize
        }

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}
