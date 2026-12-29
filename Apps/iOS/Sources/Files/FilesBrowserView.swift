import Foundation
import PutioCore
import SwiftUI

extension EnvironmentValues {
  /// The account's default folder sort, which folders without their own
  /// sort inherit.
  @Entry var putioDefaultFolderSort: PutioFolderSort? = nil
  @Entry var putioFileDetailSelect: PutioFileDetailSelect? = nil
  @Entry var putioFileDetailClear: PutioFileDetailClear? = nil
  @Entry var putioFileDetailReconcile: PutioFileDetailReconcile? = nil
}

typealias PutioFileSelection = @MainActor @Sendable (PutioFileRoute) -> Void
typealias PutioFileDetailSelect =
  @MainActor @Sendable (PutioFileRoute, PutioFileDetailOrigin?) -> Void
typealias PutioFileDetailClear = @MainActor @Sendable (Set<PutioFileID>?) -> Void
typealias PutioFileDetailReconcile =
  @MainActor @Sendable ([PutioFileItem], PutioFileDetailOrigin?) -> Void
typealias PutioBulkFileSelection = @MainActor @Sendable ([PutioFileRoute]) -> Void
typealias PutioRootLoaded = @MainActor @Sendable () -> Void

@MainActor
struct FilesBrowserView: View {
  private let load: PutioFolderLoad
  private let continueLoad: PutioFolderContinue
  private let actions: PutioFileActions?
  private let trashEnabled: Bool
  private let onFileSelected: PutioFileSelection
  private let onExternalPlayback: PutioFileSelection?
  private let onDownload: PutioFileSelection?
  private let onBulkDownload: PutioBulkFileSelection?
  private let playedActions: PutioPlayedActions
  private let onRootLoaded: PutioRootLoaded
  private let onReturnToRoot: @MainActor @Sendable () -> Void
  private let refreshRequests: PutioFolderRefreshRequests
  private let accountID: Int?
  private let accountNotice: PutioInactiveAccountNotice?
  private let offlineFiles: PutioOfflineFolderFiles?
  private let navigationRestoration = PutioFilesNavigationRestoration()
  private let navigationRequest: PutioFilesNavigationRequest?
  @State private var appliedNavigationRequest: UUID?
  @State private var path: [PutioFolderRoute] = []
  @State private var didRestoreNavigation = false
  private let pins: PutioPinnedFilesModel
  @State private var pinToast: PutioToast?
  private let exclusiveLink: PutioExclusiveLinkActions
  private let loadVideoDetails: PutioVideoDetailsLoad
  private let loadFolderName: PutioFolderNameLoad
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.putioPreviewOpen) private var previewOpen
  @State private var isLandscape: Bool?
  @State private var selectedFile: PutioFileDetailSelection?
  @State private var scrollAnchors = PutioFolderScrollAnchors()
  @State private var layout = PutioFilesLayout()

  init(
    runtime: PutioRuntime,
    trashEnabled: Bool,
    accountID: Int,
    pins: PutioPinnedFilesModel,
    playedActions: PutioPlayedActions = .hidden,
    onFileSelected: @escaping PutioFileSelection,
    onExternalPlayback: PutioFileSelection? = nil,
    onDownload: PutioFileSelection? = nil,
    onBulkDownload: PutioBulkFileSelection? = nil,
    onRootLoaded: @escaping PutioRootLoaded = {},
    onReturnToRoot: @escaping @MainActor @Sendable () -> Void = {},
    refreshRequests: PutioFolderRefreshRequests = PutioFolderRefreshRequests(),
    navigationRequest: PutioFilesNavigationRequest? = nil,
    accountNotice: PutioInactiveAccountNotice? = nil,
    offlineFiles: PutioOfflineFolderFiles? = nil
  ) {
    self.playedActions = playedActions
    self.offlineFiles = offlineFiles
    self.accountNotice = accountNotice
    load = { folderID in
      try await runtime.listFiles(parentID: folderID, perPage: PutioRuntime.folderPageSize)
    }
    continueLoad = { cursor in
      try await runtime.continueFiles(cursor: cursor)
    }
    actions = PutioFileActions(runtime: runtime)
    self.pins = pins
    exclusiveLink = PutioExclusiveLinkActions(runtime: runtime)
    loadVideoDetails = { try await runtime.videoDetails(fileID: $0) }
    loadFolderName = { try await runtime.getFile(fileID: $0).name }
    self.accountID = accountID
    self.trashEnabled = trashEnabled
    self.onFileSelected = onFileSelected
    self.onExternalPlayback = onExternalPlayback
    self.onDownload = onDownload
    self.onBulkDownload = onBulkDownload
    self.onRootLoaded = onRootLoaded
    self.onReturnToRoot = onReturnToRoot
    self.refreshRequests = refreshRequests
    self.navigationRequest = navigationRequest
  }

  var body: some View {
    Group {
      if let isLandscape {
        let showsColumns = horizontalSizeClass == .regular && isLandscape
        let _ = layout.show(columns: showsColumns)
        if showsColumns {
          columns
        } else {
          stack(showsDetail: false)
        }
      } else {
        Color.clear
      }
    }
    .onGeometryChange(for: Bool.self) { geometry in
      let insets = geometry.safeAreaInsets
      return geometry.size.width + insets.leading + insets.trailing
        > geometry.size.height + insets.top + insets.bottom
    } action: { landscape in
      isLandscape = landscape
    }
    .environment(\.putioExclusiveLink, exclusiveLink)
    .environment(\.putioFolderScrollAnchors, scrollAnchors)
    .environment(
      \.putioPinnedFiles,
      PutioPinnedFilesContext(model: pins) { path.append(.pinnedList) }
    )
    .putioToast($pinToast)
    .task { await pins.load() }
    .onChange(of: pins.editFailure) { _, failure in
      guard failure != nil else { return }
      pins.clearEditFailure()
      pinToast = PutioToast(PutioScreenErrorKind.failed.message)
    }
    .onChange(of: path) { oldPath, newPath in
      scrollAnchors.keep(only: Set(newPath.map(\.id)).union([PutioFolderRoute.root.id]))
      if horizontalSizeClass == .compact { selectedFile = nil }
      if didRestoreNavigation, let accountID {
        navigationRestoration.save(path: newPath, for: accountID)
      }
      if !oldPath.isEmpty, newPath.isEmpty {
        onReturnToRoot()
      }
      if let open = selectedFile, let origin = open.origin, origin.folderID != .root,
        !newPath.contains(where: { $0.id == origin.folderID })
      {
        selectedFile = open.with(origin: nil)
      }
    }
    .disabled(!didRestoreNavigation)
    .task(id: navigationRequest?.id) {
      if let navigationRequest, appliedNavigationRequest != navigationRequest.id {
        appliedNavigationRequest = navigationRequest.id
        layout.replacePath(for: navigationRequest.id)
        if horizontalSizeClass == .compact { selectedFile = nil }
        path = navigationRequest.path
        didRestoreNavigation = true
        if let accountID { navigationRestoration.save(path: path, for: accountID) }
        return
      }
      guard !didRestoreNavigation else { return }
      if let accountID {
        let restored = await navigationRestoration.restore(accountID: accountID, load: load)
        guard !Task.isCancelled else { return }
        path = restored
      }
      didRestoreNavigation = true
    }
  }

  private var columns: some View {
    PutioListDetail(
      selection: detailSelection,
      emptyTitle: String(localized: "No file selected"),
      emptyMessage: String(localized: "Tap a file to see it here.")
    ) { _ in
      stack(showsDetail: true)
    } detail: { _ in
      if let selectedFile {
        detail(selectedFile, pushed: false)
      }
    }
  }

  private func detail(_ selection: PutioFileDetailSelection, pushed: Bool) -> some View {
    PutioFileDetailView(
      route: selection.route,
      folderTitles: selection.folderTitles,
      previewSource: selection.origin?.previewSource,
      menu: pushed ? nil : detailMenu(selection),
      offlineStatus: offlineFiles?.status(selection.route.id) ?? .remote,
      reloadKey: refreshRequests.revision,
      loadDetails: loadVideoDetails,
      loadFolderName: loadFolderName,
      showsNavigationBar: pushed,
      onOpen: onFileSelected,
      onDownload: onDownload,
      onExternalPlayback: onExternalPlayback
    )
  }

  @ViewBuilder private var pushedDetail: some View {
    if let selectedFile {
      detail(selectedFile, pushed: true)
    }
  }

  private func stackPath(inColumns: Bool) -> Binding<[PutioFolderRoute]> {
    let folders = $path
    let selection = $selectedFile
    let layout = layout
    let stack = PutioFilesStack(showsColumns: inColumns, request: appliedNavigationRequest)
    let pushesSelection = !inColumns && horizontalSizeClass == .compact
    return Binding(
      get: {
        folders.wrappedValue
          + (pushesSelection && selection.wrappedValue != nil ? [.openFile] : [])
      },
      set: { routes in
        guard layout.accepts(routes, from: stack, replacing: folders.wrappedValue) else {
          return
        }
        folders.wrappedValue = routes.filter { $0 != .openFile }
        if pushesSelection, !routes.contains(.openFile) { selection.wrappedValue = nil }
      })
  }

  private var detailSelection: Binding<PutioFileID?> {
    let selection = $selectedFile
    return Binding(
      get: { selection.wrappedValue?.route.id },
      set: { id in
        if id == nil { selection.wrappedValue = nil }
      })
  }

  private var detailSelect: PutioFileDetailSelect {
    let selection = $selectedFile
    let path = path
    let previewOpen = previewOpen
    let onFileSelected = onFileSelected
    return { route, origin in
      if let open = selection.wrappedValue, open.route.id == route.id,
        open.origin?.folderID == origin?.folderID, route.videoPlaybackRoute == nil
      {
        if let previewOpen, let source = origin?.previewSource, route.previewKind != nil {
          previewOpen(route, in: source)
        } else {
          onFileSelected(route)
        }
        return
      }
      selection.wrappedValue = PutioFileDetailSelection(route: route, in: path, origin: origin)
    }
  }

  private func detailMenu(_ selection: PutioFileDetailSelection) -> (
    @MainActor () -> PutioItemMenu
  )? {
    guard let origin = selection.origin, origin.folderID == (path.last?.id ?? .root) else {
      return nil
    }
    let item = selection.route.item
    return { origin.menu(item) }
  }

  private var detailClear: PutioFileDetailClear {
    let selection = $selectedFile
    return { ids in
      guard let open = selection.wrappedValue else { return }
      if let ids, ids.isDisjoint(with: open.ancestorIDs.union([open.route.id])) { return }
      selection.wrappedValue = nil
    }
  }

  private var detailReconcile: PutioFileDetailReconcile {
    let selection = $selectedFile
    return { items, origin in
      guard let open = selection.wrappedValue,
        let item = items.first(where: { $0.id == open.route.id })
      else { return }
      let adopted = origin.flatMap { $0.folderID == item.parentID ? $0 : nil }
      guard item != open.route.item else {
        if let adopted { selection.wrappedValue = open.with(origin: adopted) }
        return
      }
      selection.wrappedValue =
        item.parentID == open.route.item.parentID
        ? PutioFileDetailSelection(
          route: PutioFileRoute(item: item), folderTitles: open.folderTitles,
          ancestorIDs: open.ancestorIDs, origin: adopted ?? open.origin)
        : PutioFileDetailSelection(
          route: PutioFileRoute(item: item), folderTitles: nil, ancestorIDs: [item.parentID],
          origin: adopted)
    }
  }

  private func stack(showsDetail: Bool) -> some View {
    let layout = layout
    let stack = PutioFilesStack(showsColumns: showsDetail, request: appliedNavigationRequest)
    return NavigationStack(path: stackPath(inColumns: showsDetail)) {
      PutioFolderScreen(
        route: .root,
        load: load,
        continueLoad: continueLoad,
        actions: actions,
        trashEnabled: trashEnabled,
        playedActions: playedActions,
        onLoaded: onRootLoaded,
        refreshRequests: refreshRequests,
        onFileSelected: onFileSelected,
        onExternalPlayback: onExternalPlayback,
        onDownload: onDownload,
        onBulkDownload: onBulkDownload,
        accountNotice: accountNotice,
        offlineFiles: offlineFiles
      )
      .onDisappear { layout.rootCovered(in: stack) }
      .modifier(
        PutioFileDetailColumn(
          selection: showsDetail ? selectedFile : nil, select: showsDetail ? detailSelect : nil,
          clear: detailClear,
          reconcile: detailReconcile)
      )
      .navigationDestination(for: PutioFolderRoute.self) { route in
        if route == .openFile {
          pushedDetail
        } else {
          destination(route)
            .modifier(
              PutioFileDetailColumn(
                selection: showsDetail ? selectedFile : nil,
                select: showsDetail ? detailSelect : nil,
                clear: detailClear,
                reconcile: detailReconcile)
            )
        }
      }
    }
    .environment(\.putioFilesWideList, !showsDetail && horizontalSizeClass == .regular)
    .id(appliedNavigationRequest)
  }

  @ViewBuilder
  private func destination(_ route: PutioFolderRoute) -> some View {
    if route == .pinnedList {
      PutioPinnedListScreen(
        model: pins,
        actions: actions,
        load: load,
        continueLoad: continueLoad,
        trashEnabled: trashEnabled,
        refreshRequests: refreshRequests,
        onFileSelected: onFileSelected
      )
    } else {
      folderScreen(route)
    }
  }

  private func folderScreen(_ route: PutioFolderRoute) -> some View {
    PutioFolderScreen(
      route: route,
      load: load,
      continueLoad: continueLoad,
      actions: actions,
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
}

private struct PutioFileDetailColumn: ViewModifier {
  let selection: PutioFileDetailSelection?
  let select: PutioFileDetailSelect?
  let clear: PutioFileDetailClear
  let reconcile: PutioFileDetailReconcile

  @ViewBuilder func body(content: Content) -> some View {
    let invalidating =
      content
      .environment(\.putioFileDetailClear, clear)
      .environment(\.putioFileDetailReconcile, reconcile)
    if let select {
      invalidating
        .environment(\.horizontalSizeClass, .regular)
        .toolbar(removing: .sidebarToggle)
        .environment(\.putioFileDetailSelect, select)
        .putioListDetailOpenRow(selection?.route.id)
    } else {
      invalidating
    }
  }
}

extension PutioFileRoute {
  var opensInDetail: Bool {
    if case .audio = openAction { return false }
    return true
  }
}

struct PutioFileDetailOrigin {
  let folderID: PutioFileID
  let previewSource: PutioPreviewSource?
  let menu: @MainActor (PutioFileItem) -> PutioItemMenu
}

struct PutioFileDetailSelection {
  let route: PutioFileRoute
  let folderTitles: [String]?
  let ancestorIDs: Set<PutioFileID>
  let origin: PutioFileDetailOrigin?

  init(
    route: PutioFileRoute, folderTitles: [String]?, ancestorIDs: Set<PutioFileID>,
    origin: PutioFileDetailOrigin?
  ) {
    self.route = route
    self.folderTitles = folderTitles
    self.ancestorIDs = ancestorIDs
    self.origin = origin
  }

  init(route: PutioFileRoute, in path: [PutioFolderRoute], origin: PutioFileDetailOrigin?) {
    self.origin = origin
    let parentID = route.item.parentID
    let folders = path.lastIndex(where: { $0.id == parentID }).map { index in
      path[...index].filter { $0 != .pinnedList }
    }
    self.route = route
    if parentID == .root {
      folderTitles = [PutioFolderRoute.root.title]
    } else {
      folderTitles = folders?.map(\.title)
    }
    ancestorIDs = Set(folders?.map(\.id) ?? []).union([parentID])
  }

  func with(origin: PutioFileDetailOrigin?) -> PutioFileDetailSelection {
    PutioFileDetailSelection(
      route: route, folderTitles: folderTitles, ancestorIDs: ancestorIDs, origin: origin)
  }
}

struct PutioFilesStack: Equatable {
  var showsColumns = false
  var request: UUID?
}

@MainActor
final class PutioFilesLayout {
  private enum Phase {
    case settled
    case presenting
  }

  private var stack = PutioFilesStack()
  private var phase = Phase.settled

  func show(columns: Bool) {
    guard columns != stack.showsColumns else { return }
    stack.showsColumns = columns
    phase = .presenting
  }

  func replacePath(for request: UUID) {
    stack.request = request
    phase = .presenting
  }

  func rootCovered(in stack: PutioFilesStack) {
    guard stack == self.stack else { return }
    phase = .settled
  }

  func accepts(
    _ routes: [PutioFolderRoute], from stack: PutioFilesStack, replacing path: [PutioFolderRoute]
  ) -> Bool {
    guard stack == self.stack else { return false }
    return phase == .settled || !routes.isEmpty || path.isEmpty
  }
}

extension PutioFolderRoute {
  fileprivate static let openFile = PutioFolderRoute(id: PutioFileID(rawValue: .min), title: "")
}

struct PutioFilesNavigationRequest: Equatable {
  let id = UUID()
  let path: [PutioFolderRoute]
}
