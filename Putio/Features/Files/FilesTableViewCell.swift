import UIKit
import PutioSDK

class FilesTableViewCell: UITableViewCell {
    @IBOutlet weak var icon: UIImageView!
    @IBOutlet weak var title: UILabel!
    @IBOutlet weak var subtitleText: UILabel!
    @IBOutlet weak var subtitleIcon: UIImageView!
    @IBOutlet weak var iconRight: UIImageView!
    var prevIsHidden: Bool!
    private(set) var fileID: Int?

    private let exportProgress = UIProgressView(progressViewStyle: .default)
    private var subtitleWithoutExport: String?
    private var accessibilityValueWithoutExport: String?

    static let minimumHeight: CGFloat = 55

    private var iconSizes: TextScaledSizes?
    private var minimumHeightConstraint: NSLayoutConstraint?

    override func prepareForReuse() {
        super.prepareForReuse()
        iconRight.isHidden = true
        iconRight.alpha = 1
        accessibilityValue = nil
    }

    override func awakeFromNib() {
        super.awakeFromNib()
        let minimumHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
        minimumHeight.priority = .required - 1
        minimumHeight.isActive = true
        minimumHeightConstraint = minimumHeight

        exportProgress.isHidden = true
        exportProgress.progressTintColor = UIColor.Putio.Yellow.solid
        exportProgress.isAccessibilityElement = false
        (subtitleText.superview as? UIStackView)?.addArrangedSubview(exportProgress)

        iconSizes = TextScaledSizes([icon, subtitleIcon, iconRight])
        scaleWithText()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: FilesTableViewCell, _: UITraitCollection) in
            cell.scaleWithText()
        }
        let colorView = UIView()
        colorView.backgroundColor = UIColor.Putio.Surface.listItemBgActive
        self.selectedBackgroundView = colorView
        self.multipleSelectionBackgroundView = colorView
    }

    private func scaleWithText() {
        iconSizes?.apply(traitCollection)
        minimumHeightConstraint?.constant = TextScaledSizes.scaled(Self.minimumHeight, for: traitCollection)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)

        if highlighted {
            contentView.backgroundColor = UIColor.Putio.Surface.listItemBgActive
        } else {
            contentView.backgroundColor = UIColor.Putio.Surface.appBg
        }
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)

        if selected {
            contentView.backgroundColor = UIColor.Putio.Surface.listItemBgActive
        } else {
            contentView.backgroundColor = UIColor.Putio.Surface.appBg
        }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)

        if editing {
            prevIsHidden = iconRight.isHidden
            iconRight.isHidden = true
        } else if prevIsHidden != nil {
            iconRight.isHidden = prevIsHidden
        }
    }

    func configure(
        with file: PutioFile,
        download: Download?,
        relativeDate: String,
        playedThresholdPercent: Int?,
        export: OriginalFileExport? = nil
    ) {
        fileID = file.id
        accessibilityIdentifier = "putio-file-\(file.id)"
        accessibilityLabel = file.name
        title.text = file.name
        subtitleWithoutExport = String(
            format: NSLocalizedString("%@ - %@", comment: ""),
            file.size.bytesToHumanReadable(),
            relativeDate
        )
        subtitleIcon.isHidden = true
        showPlaybackMark(for: file, playedThresholdPercent: playedThresholdPercent)
        icon.tintColor = UIColor.Putio.Neutral.textSecondary
        subtitleIcon.tintColor = UIColor.Putio.Neutral.textSecondary

        switch file.type {
        case .folder:
            icon.image = PutioIcon.folderFill.image
            icon.tintColor = UIColor.Putio.Yellow.solid
            iconRight.isHidden = false
            iconRight.image = PutioIcon.caretRight.image
            iconRight.tintColor = UIColor.Putio.Yellow.solid

        case .video:
            icon.image = PutioIcon.fileVideo.image

        case .audio:
            icon.image = PutioIcon.fileAudio.image

        default:
            icon.image = PutioIcon.file.image
        }

        if let download {
            subtitleIcon.isHidden = false
            subtitleIcon.image = download.state == .completed
                ? PutioIcon.downloadSimpleFill.image
                : PutioIcon.downloadSimple.image
            subtitleIcon.tintColor = download.state == .completed
                ? UIColor.Putio.Yellow.textSecondary
                : UIColor.Putio.Neutral.textSecondary
        }

        showExportProgress(export)
    }

    func showExportProgress(_ export: OriginalFileExport?) {
        guard let export, export.isDownloading else {
            exportProgress.isHidden = true
            subtitleText.text = subtitleWithoutExport
            accessibilityValue = accessibilityValueWithoutExport
            return
        }

        let progress = String(
            format: NSLocalizedString("%@ of %@", comment: "Download progress, e.g. 1.2 GB of 4.5 GB."),
            ByteCountFormatter.string(fromByteCount: export.completedBytes, countStyle: .file),
            ByteCountFormatter.string(fromByteCount: export.totalBytes, countStyle: .file)
        )
        exportProgress.setProgress(export.fractionCompleted, animated: !exportProgress.isHidden)
        exportProgress.isHidden = false
        subtitleText.text = progress
        accessibilityValue = String(
            format: NSLocalizedString("Saving original, %@", comment: "VoiceOver value while a file's original saves to Files; the byte progress."),
            progress
        )
    }

    func updatePlaybackMark(for file: PutioFile, playedThresholdPercent: Int?) {
        showPlaybackMark(for: file, playedThresholdPercent: playedThresholdPercent)
        if exportProgress.isHidden {
            accessibilityValue = accessibilityValueWithoutExport
        }
        if isEditing {
            prevIsHidden = iconRight.isHidden
            iconRight.isHidden = true
        }
    }

    private func showPlaybackMark(for file: PutioFile, playedThresholdPercent: Int?) {
        iconRight.isHidden = true
        iconRight.alpha = 1
        accessibilityValueWithoutExport = nil

        let mark: PutioIcon
        switch file.type {
        case .video: mark = .eye
        case .audio: mark = .headphones
        default: return
        }

        let label: String
        switch PutioPlaybackState.from(startFrom: file.startFrom, playedThresholdPercent: playedThresholdPercent) {
        case .unplayed:
            return
        case .started:
            iconRight.alpha = Self.startedMarkOpacity
            label = NSLocalizedString("Started", comment: "")
        case .played:
            label = NSLocalizedString("Played", comment: "")
        }
        iconRight.isHidden = false
        iconRight.image = mark.image
        iconRight.tintColor = UIColor.Putio.Neutral.textSecondary
        accessibilityValueWithoutExport = label
    }

    static let startedMarkOpacity: CGFloat = 0.55
}
