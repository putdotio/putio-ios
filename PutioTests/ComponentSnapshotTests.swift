import SnapshotTesting
import PutioSDK
import RealmSwift
import XCTest
@testable import Putio

// View-level visual baselines under PutioTests/__Snapshots__/. Re-record
// intentionally with `mise run screenshots-record` and review the image diff.
@MainActor
final class ComponentSnapshotTests: XCTestCase {
    private var isRecording: Bool {
        ProcessInfo.processInfo.environment["PUTIO_RECORD_SNAPSHOTS"] == "1"
    }

    private func assertComponent(
        _ view: UIView,
        size: CGSize,
        named name: String,
        contentSizeCategory: UIContentSizeCategory? = nil,
        file: StaticString = #filePath,
        testName: String = "component",
        line: UInt = #line
    ) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            XCTFail("Component snapshots require the app's window scene", file: file, line: line)
            return
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .dark
        if let contentSizeCategory {
            window.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        }
        window.backgroundColor = UIColor.Putio.Surface.appBg
        view.frame = window.bounds
        window.addSubview(view)
        window.isHidden = false
        window.layoutIfNeeded()

        assertSnapshot(
            of: window,
            as: .image(precision: 0.995, perceptualPrecision: 0.98),
            named: "dark-\(name)",
            record: isRecording,
            file: file,
            testName: testName,
            line: line
        )

        view.removeFromSuperview()
        window.isHidden = true
    }

    private func selfSizingHeight(
        for cell: UITableViewCell,
        width: CGFloat,
        contentSizeCategory: UIContentSizeCategory
    ) -> CGFloat {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 1_000))
        window.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        cell.frame = window.bounds
        window.addSubview(cell)
        window.isHidden = false
        window.layoutIfNeeded()

        let size = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )

        cell.removeFromSuperview()
        window.isHidden = true
        return ceil(size.height)
    }

    func testButtonVariants() {
        for variant in ["primary", "secondary", "danger"] {
            let button = Button(type: .custom)
            button.variant = variant
            button.setTitle("Log in", for: .normal)
            button.applyVariantStyle()
            assertComponent(button, size: CGSize(width: 240, height: 44), named: "button-\(variant)")
        }
    }

    func testEmptyStateView() {
        let view = EmptyStateView.instantiateFromInterfaceBuilder()
        view.configure(
            heading: NSLocalizedString("Your history is empty", comment: ""),
            description: NSLocalizedString("There will be information when things start happening.", comment: "")
        )
        assertComponent(view, size: CGSize(width: 375, height: 320), named: "empty-state")
    }

    func testDownloadsEmptyStateView() {
        let view = DownloadsEmptyStateView.instantiateFromInterfaceBuilder()
        assertComponent(view, size: CGSize(width: 375, height: 320), named: "downloads-empty-state")
    }

    func testOfflineStatusView() {
        let view = OfflineStatusView.instantiateFromInterfaceBuilder()
        assertComponent(view, size: CGSize(width: 375, height: 320), named: "offline-status")
    }

    func testDownloadStateButtonStates() {
        let states: [(String, DownloadStateButton.DisplayState)] = [
            ("idle", .idle),
            ("progress", .progress(0.4)),
            ("completed", .completed)
        ]

        for (label, state) in states {
            let button = DownloadStateButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
            button.displayState = state
            assertComponent(button, size: CGSize(width: 44, height: 44), named: "download-state-\(label)")
        }
    }

    func testDownloadCellStatesAndAccessibilityTextSize() throws {
        let storyboard = UIStoryboard(name: "Main", bundle: Bundle(for: DownloadsViewController.self))
        let tabBarController = try XCTUnwrap(
            storyboard.instantiateViewController(withIdentifier: "MainTabBarController") as? UITabBarController
        )
        let downloadsViewController = try XCTUnwrap(
            tabBarController.viewControllers?
                .compactMap { $0 as? UINavigationController }
                .flatMap(\.viewControllers)
                .compactMap { $0 as? DownloadsViewController }
                .first
        )
        downloadsViewController.loadViewIfNeeded()

        let configuration = Realm.Configuration(inMemoryIdentifier: #function)
        let realm = try Realm(configuration: configuration)
        let states: [(Download.State, String, String, String)] = [
            (.queued, "Queued Episode.mp4", "0.47", ""),
            (.active, "Active Episode.mp4", "0.47", ""),
            (.failed, "Failed Episode.mp4", "0.47", "Network unavailable"),
            (.completed, "Completed Episode.mp4", "1", "")
        ]

        try realm.write {
            for (index, state) in states.enumerated() {
                let download = Download()
                download.id = 200 + index
                download.name = state.1
                download.size = 7340032
                download.state = state.0
                download.progress = state.2
                download.message = state.3
                download.completedAt = state.0 == .completed
                    ? Date().addingTimeInterval(-2 * 60 * 60)
                    : nil
                realm.add(download)
            }
        }

        func makeCell(for index: Int) throws -> DownloadsTableViewCell {
            let cell = try XCTUnwrap(
                downloadsViewController.tableView.dequeueReusableCell(
                    withIdentifier: "downloadsReuse"
                ) as? DownloadsTableViewCell
            )
            cell.realm = realm
            cell.configure(with: 200 + index)
            cell.configureSelectionAccessibility(
                isSelecting: false,
                isSelected: false,
                isSelectable: false
            )
            return cell
        }

        let statesView = UIView()
        var previous: UIView?
        for index in states.indices {
            let cell = try makeCell(for: index)
            cell.translatesAutoresizingMaskIntoConstraints = false
            statesView.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.leadingAnchor.constraint(equalTo: statesView.leadingAnchor),
                cell.trailingAnchor.constraint(equalTo: statesView.trailingAnchor),
                cell.heightAnchor.constraint(equalToConstant: 60),
                cell.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? statesView.topAnchor)
            ])
            previous = cell
        }

        assertComponent(
            statesView,
            size: CGSize(width: 375, height: 240),
            named: "download-cell-states"
        )

        let accessibilityCell = try makeCell(for: 1)
        let accessibilityWidth: CGFloat = 375
        let accessibilityHeight = selfSizingHeight(
            for: accessibilityCell,
            width: accessibilityWidth,
            contentSizeCategory: .accessibilityLarge
        )
        XCTAssertGreaterThan(accessibilityHeight, 60)
        assertComponent(
            accessibilityCell,
            size: CGSize(width: accessibilityWidth, height: accessibilityHeight),
            named: "download-cell-active-accessibility-large",
            contentSizeCategory: .accessibilityLarge
        )
    }

    func testFileCellMarksStartedAndPlayedVideoAndAudio() throws {
        let storyboard = UIStoryboard(name: "Main", bundle: Bundle(for: FilesViewController.self))
        let folder = try XCTUnwrap(storyboard.instantiateViewController(withIdentifier: "Files") as? FilesViewController)
        folder.loadViewIfNeeded()

        func mark(fileType: String, startFrom: Int, threshold: Int?) throws -> (PutioIcon?, CGFloat, String?) {
            let file = try JSONDecoder().decode(PutioFile.self, from: JSONSerialization.data(withJSONObject: [
                "id": 42, "name": "Episode", "icon": "file", "parent_id": 1, "file_type": fileType,
                "size": 1024, "created_at": "2026-04-20T00:00:00Z", "updated_at": "2026-04-20T00:00:00Z",
                "is_shared": false, "start_from": startFrom
            ]))
            let cell = try XCTUnwrap(folder.tableView.dequeueReusableCell(withIdentifier: "fileReuse") as? FilesTableViewCell)
            cell.configure(with: file, download: nil, relativeDate: "now", playedThresholdPercent: threshold)
            guard !cell.iconRight.isHidden else { return (nil, cell.iconRight.alpha, cell.accessibilityValue) }
            let icon = [PutioIcon.eye, .headphones].first { cell.iconRight.image == $0.image }
            return (icon, cell.iconRight.alpha, cell.accessibilityValue)
        }

        let cases: [(String, Int, Int?, PutioIcon?, CGFloat, String?)] = [
            ("VIDEO", 0, 90, nil, 1, nil),
            ("VIDEO", 300, 90, .eye, FilesTableViewCell.startedMarkOpacity, "Started"),
            ("VIDEO", 1, 90, .eye, 1, "Played"),
            ("VIDEO", 300, 0, .eye, 1, "Played"),
            ("AUDIO", 0, nil, nil, 1, nil),
            ("AUDIO", 300, nil, .headphones, FilesTableViewCell.startedMarkOpacity, "Started"),
            ("AUDIO", 1, nil, .headphones, 1, "Played"),
            ("AUDIO", 300, 250, .headphones, FilesTableViewCell.startedMarkOpacity, "Started")
        ]
        for (fileType, startFrom, threshold, icon, alpha, label) in cases {
            let actual = try mark(fileType: fileType, startFrom: startFrom, threshold: threshold)
            let context = "\(fileType) start_from \(startFrom) threshold \(String(describing: threshold))"
            XCTAssertEqual(actual.0, icon, context)
            XCTAssertEqual(actual.1, alpha, accuracy: 0.001, context)
            XCTAssertEqual(actual.2, label, context)
        }
    }

    func testHistoryCell() throws {
        // Relative, not fixed: a fixed date drifts through timeAgoSinceDate
        // buckets as time passes.
        let createdAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60 * 2))
        let json = #"{"id": 1, "user_id": 1, "type": "upload", "created_at": "\#(createdAt)", "file_id": 42, "file_name": "E2E Upload.mp4", "file_size": 7340032}"#
        // The concrete subtype is required; the base PutioHistoryEvent would
        // snapshot the No-title fallback instead of a real upload row.
        let event = try JSONDecoder().decode(PutioUploadEvent.self, from: Data(json.utf8))

        let cell = HistoryTableViewCell(style: .subtitle, reuseIdentifier: "historyReuse")
        cell.configure(with: event)
        XCTAssertEqual(cell.titleLabel.text, "E2E Upload.mp4", "cell should render the upload, not the fallback")
        assertComponent(cell, size: CGSize(width: 375, height: 64), named: "history-cell-upload")
    }

    func testTrashCell() throws {
        let json = #"{"id": 77, "name": "E2E Trashed Movie.mp4", "size": 7340032, "file_type": "VIDEO", "created_at": "2026-04-24T10:00:00Z", "updated_at": "2026-04-24T10:00:00Z", "deleted_at": "2026-07-14T10:00:00Z", "expiration_date": "2026-08-14T10:00:00Z"}"#
        let file = try JSONDecoder().decode(PutioTrashFile.self, from: Data(json.utf8))

        let cell = TrashTableViewCell(style: .value1, reuseIdentifier: "trashReuse")
        cell.configure(with: file)
        assertComponent(cell, size: CGSize(width: 375, height: 64), named: "trash-cell")
    }
}
