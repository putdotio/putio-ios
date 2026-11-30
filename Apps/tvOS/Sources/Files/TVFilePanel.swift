import PutioCore
import SwiftUI

extension TVFilePresentation {
  static func panelRows(
    _ menu: PutioFileMenu, canStartOver: Bool, canOpenInVLC: Bool, canMove: Bool,
    canDelete: Bool
  ) -> [[PutioFileMenuRow]] {
    menu.sections.map { section in
      section.filter { row in
        switch row {
        case .open, .play, .markWatched, .markUnwatched, .rename, .pin, .unpin: true
        case .startOver: canStartOver
        case .openInVLC: canOpenInVLC
        case .move: canMove
        case .trash: canDelete
        default: false
        }
      }
    }
    .filter { !$0.isEmpty }
  }

  static func toast(for outcome: PutioFileActionOutcome, trashEnabled: Bool) -> PutioToast? {
    guard let title = outcome.toastTitle(trashEnabled: trashEnabled) else { return nil }
    switch outcome {
    case .failed:
      return PutioToast(title, icon: .warning, width: .fit)
    case .succeeded(.delete):
      return PutioToast(title, icon: .symbol(.trash), width: .fit)
    case .succeeded(.setWatched(_, _, _, let watched)):
      return PutioToast(title, icon: .symbol(watched ? .eye : .eyeSlash), width: .fit)
    case .succeeded(.move(_, _, _, _, let destinationName)):
      return PutioToast(
        PutioMoveCopy.moved(to: destinationName), icon: .symbol(.folder), width: .fit)
    case .succeeded:
      return PutioToast(title, width: .fit)
    }
  }
}

typealias TVVideoDetailsLoad =
  @MainActor @Sendable (PutioFileID) async throws -> PutioVideoDetails

struct TVFilePanel: View {
  let item: PutioFileItem
  let row: PutioFileRowModel
  let sections: [[PutioFileMenuRow]]
  let trashEnabled: Bool
  let identifier: String
  var showsSubtitles = true
  var loadDetails: TVVideoDetailsLoad?
  let perform: (PutioFileMenuRow) -> Void

  @Environment(\.locale) private var locale
  @State private var details: (id: PutioFileID, value: PutioVideoDetails)?

  private var shownDetails: PutioVideoDetails? {
    details.flatMap { $0.id == item.id ? $0.value : nil }
  }

  var body: some View {
    TVDetailPanel(icon: row.kind.icon, title: item.name, identifier: identifier) {
      HStack(spacing: PutioTheme.TV.Spacing.xs) {
        if let seconds = shownDetails?.durationSeconds {
          Text(PutioFileDetailText.clock(seconds: seconds))
            .putioFont(PutioTVTypeScale.numeric)
            .accessibilityIdentifier("\(identifier).length")
          Text(verbatim: "·").accessibilityHidden(true)
        }
        if let size = row.sizeText {
          Text(size)
            .putioFont(PutioTVTypeScale.numeric)
          Text(verbatim: "·").accessibilityHidden(true)
        }
        Text(row.dateText ?? "")
      }
    } facts: {
      if showsSubtitles, let subtitles = shownDetails?.subtitles, !subtitles.isEmpty {
        TVDetailFact(
          label: String(localized: "Subtitles", bundle: .putioCore),
          value: PutioFileDetailText.subtitles(
            subtitles, fileCount: shownDetails?.subtitleFileCount, locale: locale),
          identifier: "\(identifier).subtitles")
      }
    } actions: {
      ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
        if section.contains(.trash) { TVDetailDivider() }
        ForEach(section, id: \.panelSlot) { menuRow in
          if let title = menuRow.title(for: item, style: .panel, trashEnabled: trashEnabled) {
            TVDetailAction(
              title: title, icon: menuRow == .play ? .playFill : menuRow.icon,
              isDestructive: menuRow.isDestructive
            ) {
              perform(menuRow)
            }
            .accessibilityIdentifier("\(identifier).\(menuRow.rawValue)")
          }
        }
      }
    }
    .task(id: item.id) {
      guard item.kind == .video, let loadDetails, shownDetails == nil else { return }
      let id = item.id
      guard let loaded = try? await loadDetails(id), !Task.isCancelled else { return }
      details = (id, loaded)
    }
  }
}

extension PutioFileMenuRow {
  fileprivate var panelSlot: String {
    switch self {
    case .unpin: PutioFileMenuRow.pin.rawValue
    case .markUnwatched: PutioFileMenuRow.markWatched.rawValue
    default: rawValue
    }
  }
}
