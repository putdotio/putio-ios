import UIKit
import PutioSDK

class FilesTableViewCell: UITableViewCell {
    @IBOutlet weak var icon: UIImageView!
    @IBOutlet weak var title: UILabel!
    @IBOutlet weak var subtitleText: UILabel!
    @IBOutlet weak var subtitleIcon: UIImageView!
    @IBOutlet weak var iconRight: UIImageView!
    var prevIsHidden: Bool!

    /// The row height at the default text size; it grows with the text so the
    /// subtitle never clips and the padding keeps its proportion.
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
        // Below required, so it yields to the table's own height constraint
        // while a row resizes.
        let minimumHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
        minimumHeight.priority = .required - 1
        minimumHeight.isActive = true
        minimumHeightConstraint = minimumHeight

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

    func configure(with file: PutioFile, download: Download?, relativeDate: String, playedThresholdPercent: Int?) {
        accessibilityIdentifier = "putio-file-\(file.id)"
        accessibilityLabel = file.name
        title.text = file.name
        subtitleText.text = String(
            format: NSLocalizedString("%@ - %@", comment: ""),
            file.size.bytesToHumanReadable(),
            relativeDate
        )
        subtitleIcon.isHidden = true
        iconRight.isHidden = true
        iconRight.alpha = 1
        accessibilityValue = nil
        icon.tintColor = UIColor.Putio.Neutral.textSecondary
        iconRight.tintColor = UIColor.Putio.Yellow.solid
        subtitleIcon.tintColor = UIColor.Putio.Neutral.textSecondary

        switch file.type {
        case .folder:
            icon.image = PutioIcon.folderFill.image
            icon.tintColor = UIColor.Putio.Yellow.solid
            iconRight.isHidden = false
            iconRight.image = PutioIcon.caretRight.image

        case .video:
            icon.image = PutioIcon.fileVideo.image
            showsPlaybackMark(.eye, for: file, playedThresholdPercent: playedThresholdPercent)

        case .audio:
            icon.image = PutioIcon.fileAudio.image
            showsPlaybackMark(.headphones, for: file, playedThresholdPercent: playedThresholdPercent)

        default:
            icon.image = PutioIcon.file.image
        }

        if let download = download {
            subtitleIcon.isHidden = false
            subtitleIcon.image = download.state == .completed
                ? PutioIcon.downloadSimpleFill.image
                : PutioIcon.downloadSimple.image
            subtitleIcon.tintColor = download.state == .completed
                ? UIColor.Putio.Yellow.textSecondary
                : UIColor.Putio.Neutral.textSecondary
        }
    }

    private func showsPlaybackMark(_ mark: PutioIcon, for file: PutioFile, playedThresholdPercent: Int?) {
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
        accessibilityValue = label
    }

    static let startedMarkOpacity: CGFloat = 0.55
}
