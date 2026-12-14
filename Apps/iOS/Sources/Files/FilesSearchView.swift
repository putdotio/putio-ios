import Foundation
import Observation
import PutioCore
import SwiftUI
import UIKit

@MainActor
struct FilesSearchView: View {
  let runtime: PutioRuntime
  let trashEnabled: Bool
  let playedActions: PutioPlayedActions
  let refreshRequests: PutioFolderRefreshRequests
  let pins: PutioPinnedFilesModel
  let onFileSelected: PutioFileSelection
  let onExternalPlayback: PutioFileSelection?
  let onDownload: PutioFileSelection?
  let onBulkDownload: PutioBulkFileSelection?
  let offlineFiles: PutioOfflineFolderFiles?

  @MainActor
  private final class FolderPositions {
    weak var list: UIScrollView?
    var centers: [PutioFileID: CGFloat] = [:]
    var pending: (id: PutioFileID, center: CGFloat, revision: UInt64)?

    func reset() {
      centers.removeAll()
      pending = nil
    }

    func save(_ id: PutioFileID, revision: UInt64) {
      pending = centers[id].map { (id, $0, revision) }
    }

    func restore(revision: UInt64) {
      guard let pending, revision == pending.revision &+ 1, let list,
        let center = centers[pending.id]
      else { return }
      let delta = center - pending.center
      guard abs(delta) > 0.5 else { return }
      let top = -list.adjustedContentInset.top
      let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
      let y = max(top, min(bottom, list.contentOffset.y + delta))
      self.pending = nil
      list.setContentOffset(CGPoint(x: list.contentOffset.x, y: y), animated: false)
    }
  }

  private struct ListProbe: UIViewRepresentable {
    let positions: FolderPositions

    final class Probe: UIView {
      weak var positions: FolderPositions?

      override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
          if let list = view as? UIScrollView {
            positions?.list = list
            return
          }
          ancestor = view.superview
        }
      }
    }

    func makeUIView(context: Context) -> Probe {
      let probe = Probe()
      probe.isHidden = true
      probe.positions = positions
      return probe
    }

    func updateUIView(_ view: Probe, context: Context) { view.positions = positions }
  }

  @State private var positions = FolderPositions()
  @State private var folderPath: [PutioFolderRoute] = []
  @State private var query = ""
  @State private var filter = PutioFileSearchFilter.all
  @State private var model: PutioFileSearchModel
  @State private var recent: PutioRecentSearchesModel
  @State private var folderNames: PutioFolderNames
  @State private var itemActions: PutioFileItemActionModel
  @State private var itemAction: PutioFileItemActionRequest?
  @State private var share = PutioFileShareModel()
  @State private var toast: PutioToast?
  @State private var preparingToast: PutioToast.ID?
  @Environment(\.putioFileShare) private var fileShare
  @Environment(\.putioExclusiveLink) private var exclusiveLink
  @State private var linkItem: PutioFileItem?
  @Environment(\.putioPlayWithOtherMethod) private var playWithOtherMethod
  @Environment(\.putioDownloadWithOtherMethod) private var downloadWithOtherMethod
  @Environment(\.locale) private var locale
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  init(
    runtime: PutioRuntime,
    trashEnabled: Bool,
    playedActions: PutioPlayedActions,
    refreshRequests: PutioFolderRefreshRequests,
    pins: PutioPinnedFilesModel,
    onFileSelected: @escaping PutioFileSelection,
    onExternalPlayback: PutioFileSelection?,
    onDownload: PutioFileSelection?,
    onBulkDownload: PutioBulkFileSelection?,
    offlineFiles: PutioOfflineFolderFiles?
  ) {
    self.runtime = runtime
    self.trashEnabled = trashEnabled
    self.playedActions = playedActions
    self.refreshRequests = refreshRequests
    self.pins = pins
    self.onFileSelected = onFileSelected
    self.onExternalPlayback = onExternalPlayback
    self.onDownload = onDownload
    self.onBulkDownload = onBulkDownload
    self.offlineFiles = offlineFiles
    _model = State(
      initialValue: PutioFileSearchModel(
        search: { try await runtime.searchFiles(query: $0, filter: $1) },
        continueSearch: { try await runtime.continueFileSearch(cursor: $0) }
      ))
    _recent = State(
      initialValue: PutioRecentSearchesModel(actions: PutioRecentSearchActions(runtime: runtime)))
    _folderNames = State(
      initialValue: PutioFolderNames(rootName: PutioFolderRoute.root.title) {
        try await runtime.getFile(fileID: $0)
      })
    _itemActions = State(
      initialValue: PutioFileItemActionModel(
        actions: PutioFileActions(runtime: runtime), refreshRequests: refreshRequests))
  }

  var body: some View {
    NavigationStack(path: $folderPath) {
      results
        .safeAreaInset(edge: .top, spacing: 0) {
          if model.state != .idle { filterBar }
        }
        .navigationTitle(String(localized: "Search", bundle: .putioCore))
        .putioContentBackground()
        .searchable(text: $query, prompt: PutioSearchResultPresentation.prompt)
        .onSubmit(of: .search) {
          Task { await recent.record(query) }
        }
        .task { await recent.load() }
        .onChange(of: recent.editFailure) { _, failure in
          guard failure != nil else { return }
          recent.clearEditFailure()
          toast = PutioToast(PutioRecentSearchesCopy.editFailed)
        }
        .task(id: Request(query: query, filter: filter, revision: refreshRequests.revision)) {
          await model.apply(query: query, filter: filter, revision: refreshRequests.revision)
        }
        .onChange(
          of: NamesRequest(ids: shownParentIDs, revision: refreshRequests.revision), initial: true
        ) { _, request in
          folderNames.resolve(request.ids, revision: request.revision)
        }
        .navigationDestination(for: PutioFolderRoute.self) { route in
          PutioFolderScreen(
            route: route,
            load: {
              try await runtime.listFiles(parentID: $0, perPage: PutioRuntime.folderPageSize)
            },
            continueLoad: { try await runtime.continueFiles(cursor: $0) },
            actions: PutioFileActions(runtime: runtime),
            trashEnabled: trashEnabled,
            playedActions: playedActions,
            refreshRequests: refreshRequests,
            onFileSelected: onFileSelected,
            onExternalPlayback: onExternalPlayback,
            onDownload: onDownload,
            onBulkDownload: onBulkDownload,
            offlineFiles: offlineFiles
          )
        }
        .modifier(
          PutioFileItemActionsHost(
            request: $itemAction,
            model: itemActions,
            actions: PutioFileActions(runtime: runtime),
            load: {
              try await runtime.listFiles(parentID: $0, perPage: PutioRuntime.folderPageSize)
            },
            continueLoad: { try await runtime.continueFiles(cursor: $0) },
            trashEnabled: trashEnabled,
            refreshRequests: refreshRequests
          )
        )
        .onChange(of: model.resultsRevision) {
          itemActions.revealHiddenItems(reflecting: model.resultsRefreshRevision)
        }
        .onChange(of: share.state) { _, state in
          if case .fetching = state { return }
          if toast?.id == preparingToast { toast = nil }
          preparingToast = nil
        }
        .onDisappear { share.leave() }
        .putioExclusiveLinkSheet($linkItem)
        .putioToast($toast)
    }
    .onChange(of: folderPath.first?.id) { _, id in
      if let id {
        positions.save(id, revision: model.resultsRevision)
        model.openingFolder(id)
      } else if refreshRequests.revision == model.resultsRefreshRevision {
        positions.pending = nil
      }
    }
    .onChange(of: query) { positions.reset() }
    .onChange(of: filter) { positions.reset() }
    .putioStackFilesList()
  }

  private var filterBar: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: PutioTheme.Spacing.space2) {
          ForEach(PutioFileSearchFilter.allCases, id: \.self) { option in
            filterChip(option)
          }
        }
        .padding(.horizontal, filterMargin)
        .padding(.vertical, PutioTheme.Spacing.space2)
      }
      .onChange(of: filter, initial: true) { _, selected in
        proxy.scrollTo(selected)
      }
    }
    .scrollIndicators(.hidden)
    .clipped()
    .background(PutioTheme.Colors.background)
    .accessibilityIdentifier("files.search-filters")
  }

  private var filterMargin: CGFloat {
    horizontalSizeClass == .regular
      ? PutioTheme.Spacing.space4 + PutioTheme.Spacing.space2 + PutioTheme.Spacing.space1
      : PutioTheme.Spacing.space3
  }

  private var headerInset: CGFloat {
    horizontalSizeClass == .regular
      ? PutioTheme.Spacing.space3 + PutioTheme.Spacing.space1 : PutioTheme.Spacing.space3
  }

  private func filterChip(_ option: PutioFileSearchFilter) -> some View {
    let isSelected = option == filter
    return Button {
      filter = option
    } label: {
      HStack(spacing: PutioTheme.Spacing.space1) {
        if isSelected {
          Image(systemName: "checkmark")
            .imageScale(.small)
            .foregroundStyle(PutioTheme.Colors.accent)
            .accessibilityHidden(true)
        }
        Text(Self.title(option))
          .fontWeight(isSelected ? .semibold : .regular)
      }
      .putioFont(PutioTheme.Components.Button.label)
      .foregroundStyle(PutioTheme.Colors.textPrimary)
      .padding(.horizontal, PutioTheme.Spacing.space3)
      .padding(.vertical, PutioTheme.Spacing.space2)
      .background(
        isSelected ? PutioTheme.Colors.surfaceActive : PutioTheme.Colors.surface, in: Capsule()
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("files.search-filter.\(option.rawValue)")
  }

  private static func title(_ filter: PutioFileSearchFilter) -> String {
    switch filter {
    case .all: String(localized: "All")
    case .folders: String(localized: "Folders")
    case .videos: String(localized: "Videos", bundle: .putioCore)
    case .audio: String(localized: "Audio", bundle: .putioCore)
    case .images: String(localized: "Images")
    case .documents: String(localized: "Documents")
    case .subtitles: String(localized: "Subtitles", bundle: .putioCore)
    }
  }

  private var shownItems: [PutioFileItem] {
    guard case .loaded(let page) = model.state else { return [] }
    return page.items.filter {
      !itemActions.hiddenIDs.contains($0.id) && model.filter.accepts($0)
    }
  }

  private var shownParentIDs: [PutioFileID] {
    PutioFileSearchGroups(shownItems).parentIDs
  }

  @ViewBuilder
  private var results: some View {
    switch model.state {
    case .idle:
      RecentSearchesView(model: recent) { term in
        query = term
        Task { await recent.record(term) }
      }
    case .loading:
      PutioLoadingStateView(
        title: PutioSearchResultPresentation.searching, titleVisibility: .hidden)
    case .failed(let failure):
      let copy = PutioSearchResultPresentation.failed(failure)
      PutioErrorStateView(
        title: copy.title,
        message: copy.message,
        retryTitle: String(localized: "Try again", bundle: .putioCore),
        retryIdentifier: "files.search-retry"
      ) {
        Task { await refresh() }
      }
    case .loaded(let page):
      let groups = PutioFileSearchGroups(shownItems)
      if groups.folders.isEmpty, groups.files.isEmpty, page.nextCursor == nil,
        model.refreshFailure == nil
      {
        GeometryReader { geometry in
          ScrollView {
            emptyResults
              .frame(minHeight: geometry.size.height)
          }
          .scrollBounceBehavior(.always)
          .refreshable { await refresh() }
        }
      } else {
        List {
          if let failure = model.refreshFailure {
            VStack(spacing: PutioTheme.Spacing.space2) {
              Text(failure.message)
                .putioFont(PutioTheme.Typography.caption)
              Button(String(localized: "Try again", bundle: .putioCore)) {
                Task { await refresh() }
              }
              .accessibilityIdentifier("files.search-retry")
            }
            .listRowBackground(PutioTheme.Colors.background)
          }
          if let total = PutioFileSearchTotal(
            page: page, filter: model.filter, hiddenIDs: itemActions.hiddenIDs)
          {
            Text(total.label(locale: locale))
              .putioFont(PutioTheme.Typography.caption)
              .foregroundStyle(PutioTheme.Colors.textSecondary)
              .accessibilityIdentifier("files.search-total")
              .listRowInsets(
                EdgeInsets(
                  top: PutioTheme.Spacing.space2, leading: headerInset,
                  bottom: 0, trailing: headerInset)
              )
              .listRowSeparator(.hidden)
              .listRowBackground(PutioTheme.Colors.background)
          }
          group(
            String(localized: "Folders"), id: "folders", items: groups.folders,
            endsList: groups.files.isEmpty && page.nextCursor == nil)
          group(
            String(localized: "Files", bundle: .putioCore), id: "files", items: groups.files,
            endsList: page.nextCursor == nil)
          if let cursor = page.nextCursor, model.refreshFailure == nil {
            Group {
              if model.loadMoreFailure != nil {
                PutioNextPageFailedFooter(
                  message: String(localized: "Couldn’t load more results."),
                  retryIdentifier: "files.search-more-retry"
                ) {
                  Task { await model.loadMore() }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("files.search-more-error")
                .listRowInsets(
                  EdgeInsets(
                    top: 0, leading: PutioTheme.Spacing.space1, bottom: 0,
                    trailing: PutioTheme.Spacing.space1)
                )
                .listRowSeparator(.hidden)
                .selectionDisabled()
              } else {
                ProgressView("Loading more results…")
                  .task(
                    id: PageRequest(
                      cursor: cursor, generation: model.generation, isSearching: model.isSearching,
                      epoch: model.paginationEpoch)
                  ) {
                    await model.loadMore()
                  }
              }
            }
            .listRowBackground(PutioTheme.Colors.background)
          }
        }
        .onScrollPhaseChange { _, phase in
          if phase == .tracking || phase == .interacting { positions.pending = nil }
        }
        .listStyle(.plain)
        .putioFilesListMargins()
        .environment(\.defaultMinListRowHeight, PutioTheme.Spacing.space0)
        .refreshable { await refresh() }
      }
    }
  }

  @ViewBuilder
  private var emptyResults: some View {
    if let title = PutioSearchResultPresentation.filteredEmptyTitle(model.filter) {
      if model.isSearching {
        PutioLoadingStateView(
          title: PutioSearchResultPresentation.searching, titleVisibility: .hidden)
      } else {
        PutioEmptyStateView(
          kaomoji: .shrug, title: title,
          message: PutioSearchResultPresentation.tryAllTypes,
          actionTitle: PutioSearchResultPresentation.showAllResults,
          actionIdentifier: "files.search-show-all"
        ) {
          filter = .all
        }
      }
    } else {
      let nothing = PutioSearchResultPresentation.nothingMatches(model.query)
      PutioEmptyStateView(
        kaomoji: nothing.copy.kaomoji ?? .shrug, title: nothing.copy.title,
        attributedMessage: noResultsMessage(nothing.copy.message, term: nothing.term))
    }
  }

  private func noResultsMessage(_ template: String, term shown: String) -> AttributedString {
    let mark = PutioSearchResultPresentation.termMark
    let parts = template.components(separatedBy: mark)
    var term = AttributedString(shown)
    term.font = Self.termFont
    term.foregroundColor = PutioTheme.Colors.textPrimary
    var message = AttributedString(parts.first ?? "")
    message.append(term)
    message.append(AttributedString(parts.dropFirst().joined(separator: mark)))
    return message
  }

  private static let termFont = Font.custom(
    PutioTheme.Typography.subheading.fontName, size: PutioTheme.Typography.stateMessage.size,
    relativeTo: .body)

  private func refresh() async {
    await model.refresh(query: query, filter: filter, revision: refreshRequests.revision)
  }

  @ViewBuilder
  private func group(
    _ title: String, id: String, items: [PutioFileItem], endsList: Bool = false
  ) -> some View {
    if !items.isEmpty {
      Text(title)
        .putioFont(PutioTheme.Typography.caption)
        .accessibilityAddTraits(.isHeader)
        .foregroundStyle(PutioTheme.Colors.textSecondary)
        .accessibilityIdentifier("files.search-group.\(id)")
        .listRowInsets(
          EdgeInsets(
            top: PutioTheme.Spacing.space3, leading: headerInset,
            bottom: 0, trailing: headerInset)
        )
        .listRowSeparator(.hidden)
        .listRowBackground(PutioTheme.Colors.background)
      ForEach(items) { item in
        resultRow(item)
          .listRowSeparator(
            item.id == items.last?.id && endsList ? .hidden : .automatic, edges: .bottom)
      }
    }
  }

  private func rowModel(_ item: PutioFileItem) -> PutioFileRowModel {
    let location = folderNames.names[item.parentID].map(PutioPinnedCopy.location)
    let isFolder = item.kind == .folder
    return PutioFileRowModel(
      name: item.name,
      kind: PutioBrowserItemPresentation.rowKind(for: item.kind),
      locationText: location,
      sizeText: isFolder ? nil : PutioFileRowModel.sizeText(bytes: item.sizeBytes, locale: locale),
      dateText: isFolder
        ? PutioBrowserItemPresentation.relativeDateText(for: item.updatedAt, locale: locale) : nil,
      playbackState: item.playbackState)
  }

  @ViewBuilder
  private func resultRow(_ item: PutioFileItem) -> some View {
    let presentation = PutioBrowserItemPresentation(item: item)
    let row = Group {
      if let route = presentation.folderRoute {
        NavigationLink(value: route) { PutioFileRow(rowModel(item)) }
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .global).midY
          } action: { center in
            positions.centers[item.id] = center
            if positions.pending?.id == item.id {
              positions.restore(revision: model.resultsRevision)
            }
          }
      } else if let route = presentation.fileRoute {
        Button {
          onFileSelected(route)
        } label: {
          PutioFileRow(rowModel(item))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .accessibilityIdentifier("files.search-item.\(item.id.rawValue)")
    .frame(maxWidth: .infinity, alignment: .leading)
    .putioCompactFilesRowPitch()
    .listRowBackground(PutioTheme.Colors.background)
    .background {
      if item.kind == .folder {
        ListProbe(positions: positions)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      if let file = share.presented(for: item.id) {
        PutioShareSheetAnchor(file: file, name: item.name, model: share)
      }
    }
    .onDisappear { share.leave(item.id) }
    let menu = PutioFileMenu.searchResult(
      item: item,
      capabilities: .init(
        canEdit: true,
        canDownload: onDownload != nil,
        vlcInstalled: onExternalPlayback != nil,
        playedActions: playedActions,
        canShare: fileShare != nil,
        canLink: exclusiveLink != nil,
        pinned: pins.isPinned(item.id),
        otherPlaybackMethod: playWithOtherMethod?.method),
      isDownloaded: PutioFileShareSource.dependsOnDownload(item)
        && fileShare.map { share.isDownloaded(item, using: $0) } ?? false)
    if menu.sections.isEmpty {
      row
    } else {
      let actions = Dictionary(
        uniqueKeysWithValues: menu.sections.joined().compactMap { menuRow in
          menuAction(menuRow, for: item).map { (menuRow, $0) }
        })
      row.putioItemActions(
        menu.itemMenu(actions),
        leading: menu.leadingSwipe.compactMap { actions[$0] },
        trailing: menu.trailingSwipe.compactMap { actions[$0] })
    }
  }

  private func menuAction(_ row: PutioFileMenuRow, for item: PutioFileItem) -> PutioItemAction? {
    let route = PutioFileRoute(item: item)
    let editingBlocked = !itemActions.canStartAction || itemAction != nil
    let title = row.title(for: item, trashEnabled: false) ?? ""
    func action(
      _ id: String, isDisabled: Bool = false,
      perform: @escaping @MainActor @Sendable () -> Void
    ) -> PutioItemAction {
      PutioItemAction(
        id: id, title: title, icon: row.icon, isDisabled: isDisabled, perform: perform)
    }
    switch row {
    case .play:
      return action("play") { onFileSelected(route) }
    case .playWithOtherMethod:
      return playWithOtherMethod?.action(for: route)
    case .download:
      return action("download") { onDownload?(route) }
    case .downloadWithOtherMethod:
      return downloadWithOtherMethod?.action(for: route)
    case .openInVLC:
      return action("open-in-vlc") { onExternalPlayback?(route) }
    case .share:
      return action("share") { startShare(item) }
    case .pin:
      let location = folderNames.names[item.parentID]
      return action("pin") {
        Task {
          await pins.pin(item, in: location)
          showPinFailure()
        }
      }
    case .unpin:
      return action("unpin") {
        Task {
          await pins.unpin(item)
          showPinFailure()
        }
      }
    case .markWatched, .markUnwatched:
      let watched = row == .markWatched
      return action(watched ? "watched" : "unwatched", isDisabled: editingBlocked) {
        itemAction = .setWatched(item, watched)
      }
    case .move:
      return action("move", isDisabled: editingBlocked) { itemAction = .move(item) }
    case .exclusiveLink:
      return .exclusiveLink(isDisabled: editingBlocked) { linkItem = item }
    case .open, .startOver, .select, .rename, .trash, .makeCopy:
      return nil
    }
  }

  private func showPinFailure() {
    guard pins.editFailure != nil else { return }
    pins.clearEditFailure()
    toast = PutioToast(PutioScreenErrorKind.failed.message)
  }

  private func startShare(_ item: PutioFileItem) {
    guard let fileShare else { return }
    let fetching = share.share(item, using: fileShare) { failure in
      switch failure {
      case .retryable:
        toast = PutioToast(
          PutioScreenErrorKind.failed.title,
          action: PutioToast.Action(String(localized: "Try again", bundle: .putioCore)) {
            startShare(item)
          })
      case .final:
        toast = PutioToast(PutioScreenErrorKind.failed.title)
      }
    }
    guard fetching else { return }
    let preparing = PutioToast(
      String(localized: "Preparing…"),
      action: PutioToast.Action(String(localized: "Cancel", bundle: .putioCore)) { share.cancel() },
      staysUntilDismissed: true)
    toast = preparing
    preparingToast = preparing.id
  }

  private struct Request: Equatable {
    let query: String
    let filter: PutioFileSearchFilter
    let revision: UInt64
  }

  private struct NamesRequest: Equatable {
    let ids: [PutioFileID]
    let revision: UInt64
  }

  private struct PageRequest: Equatable {
    let cursor: String
    let generation: UInt64
    let isSearching: Bool
    let epoch: UInt64
  }
}
