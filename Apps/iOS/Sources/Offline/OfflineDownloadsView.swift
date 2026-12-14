import PutioCore
import SwiftUI

struct PutioOfflineDownloadsView: View {
  let queue: PutioOfflineQueue
  let onOpen: @MainActor (PutioOfflineItem) -> Void
  var onSelect: (@MainActor (PutioOfflineItem) -> Void)?
  var onBeginSelection: (@MainActor () -> Void)?
  var openID: PutioFileID?

  @Environment(\.locale) private var locale
  @Environment(\.scenePhase) private var scenePhase
  @State private var notifications = PutioOfflineNotificationStatus()
  @State private var selection = PutioSelection<PutioFileID>()
  @State private var pendingRemoval: [PutioOfflineItem]?
  @State private var infoItem: PutioOfflineItem?

  private var removalCopy: PutioOfflineRemovalCopy { PutioOfflineRemovalCopy(isPad: isPad) }

  var body: some View {
    Group {
      if queue.items.isEmpty && queue.removing.isEmpty {
        empty
      } else {
        list
      }
    }
    .accessibilityIdentifier("downloads.screen")
    .putioContentBackground()
    .navigationTitle("Downloads")
    .navigationBarTitleDisplayMode(isEditing || onSelect != nil ? .inline : .large)
    .toolbar { toolbar }
    .putioSelectionMode($selection, among: selectableIDs, actions: selectionActions)
    .onChange(of: queue.items.isEmpty) { _, empty in
      if empty { selection.end() }
    }
    .onChange(of: selection.isActive) { _, active in
      if active { onBeginSelection?() }
    }
    .putioOfflineRemovalAlert($pendingRemoval, queue: queue, isPad: isPad) { selection.end() }
    .sheet(item: $infoItem) { item in
      PutioOfflineInfoView(
        item: queue.item(for: item.id) ?? item, source: queue.localSource(for: item.id)?.url)
    }
    .task {
      await queue.restore()
      queue.refreshStorage()
      await queue.refreshWatched()
    }
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      await notifications.refresh()
    }
  }

  private var isEditing: Bool { selection.isActive }

  private var selectableIDs: [PutioFileID] {
    PutioOfflineSections(
      queue.items, waitingForSlot: queue.slotWaiters, removing: queue.removing
    ).sections.flatMap(\.items).map(\.id).filter { queue.item(for: $0) != nil }
  }

  private var selectedItems: [PutioOfflineItem] {
    queue.items.filter { selection.contains($0.id) }
  }

  private var selectionActions: [PutioSelectionAction] {
    [
      PutioSelectionAction(id: "pause", title: String(localized: "Pause"), icon: .pause) {
        for item in selectedItems { queue.pause(fileID: item.id) }
      },
      PutioSelectionAction(
        id: "resume", title: String(localized: "Resume", bundle: .putioCore), icon: .play
      ) {
        for item in selectedItems { queue.resume(fileID: item.id) }
      },
      PutioSelectionAction(
        id: "remove", title: String(localized: "Remove"), icon: .minusCircle, isDestructive: true
      ) {
        pendingRemoval = selectedItems
      },
    ]
  }

  private var selectionSummary: some View {
    HStack(alignment: .firstTextBaseline) {
      Text("\(selectableIDs.count) items", bundle: .putioCore)
      Spacer(minLength: PutioTheme.Spacing.space2)
      if !selectedItems.isEmpty {
        let bytes = selectedItems.reduce(Int64(0)) { $0 + $1.bytesOnDevice }
        Text("\(byteText(bytes)) selected")
      }
    }
    .putioFont(PutioTheme.Typography.numeric)
    .foregroundStyle(PutioTheme.Colors.textSecondary)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("downloads.selection.summary")
  }

  private var isPad: Bool {
    UIDevice.current.userInterfaceIdiom == .pad
  }

  private func storageUsage(_ stored: String) -> String {
    isPad
      ? String(localized: "\(stored) on this iPad", locale: locale)
      : String(localized: "\(stored) on this iPhone", locale: locale)
  }

  private var storageLine: some View {
    let bytes = queue.storedBytes
    let stored = byteText(bytes)
    let display = bytes == 0 ? "0B" : stored
    let available = byteText(queue.availableBytes)
    let used = PutioMixedNumericText(storageUsage(display), numerals: [display])
      .accessibilityLabel(Text(storageUsage(stored)))
    let free = PutioMixedNumericText(
      String(localized: "\(available) free", locale: locale), numerals: [available])
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: PutioTheme.Spacing.space3) {
        used.fixedSize()
        Spacer(minLength: 0)
        free.fixedSize()
      }
      VStack(alignment: .leading, spacing: 0) {
        used
        free
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .foregroundStyle(PutioTheme.Colors.textSecondary)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("downloads.storage-used")
  }

  private var empty: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(spacing: 0) {
          storageLine
            .padding(.horizontal, PutioTheme.Spacing.space3)
          PutioEmptyStateView(
            kaomoji: .shrug, title: String(localized: "Nothing downloaded yet"),
            message: String(localized: "Open a video or audio file’s actions and choose Download.")
          )
          .frame(maxHeight: .infinity)
          .accessibilityIdentifier("downloads.empty")
        }
        .frame(minHeight: geometry.size.height)
      }
    }
  }

  private var list: some View {
    let sections = PutioOfflineSections(
      queue.items, waitingForSlot: queue.slotWaiters, removing: queue.removing)
    return List {
      Section {
        Group {
          if isEditing { selectionSummary } else { storageLine }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        if notifications.showsRow(hasDownloads: !queue.items.isEmpty) {
          PutioOfflineNotificationsOffRow()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
      }
      .putioOfflineColumnRowInsets(onSelect != nil)
      .putioOfflineColumnMargins(onSelect != nil)
      ForEach(sections.sections) { section in
        Section {
          let separatorBreaks = selection.separatorBreaks(among: section.items.map(\.id))
          ForEach(section.items) { item in
            row(item, queuePosition: sections.queuePositions[item.id])
              .putioSelectionSeparators(separatorBreaks, for: item.id)
          }
        } header: {
          Text(title(section.kind))
            .putioOfflineColumnRowInsets(onSelect != nil)
        }
        .putioOfflineColumnMargins(onSelect != nil)
      }
      .putioOfflineColumnRowInsets(onSelect != nil)
    }
    .listStyle(.insetGrouped)
    .tint(PutioTheme.Colors.accent)
  }

  private func title(_ kind: PutioOfflineSections.Kind) -> String {
    switch kind {
    case .downloading: String(localized: "Downloading", bundle: .putioCore)
    case .attention: String(localized: "Needs attention")
    case .onDevice:
      isPad
        ? String(localized: "On this iPad", bundle: .putioCore)
        : String(localized: "On this iPhone", bundle: .putioCore)
    }
  }

  private func isRemoving(_ item: PutioOfflineItem) -> Bool {
    queue.item(for: item.id) == nil
  }

  private func rowModel(_ item: PutioOfflineItem, queuePosition: Int?) -> PutioFileRowModel {
    let finished = item.stage == .completed
    let removing = isRemoving(item)
    return PutioFileRowModel(
      name: item.name, kind: item.kind == .video ? .video : .audio,
      sizeText: finished && !removing ? item.storedSizeText : nil,
      dateText: finished && !removing
        ? PutioBrowserItemPresentation.relativeDateText(for: item.createdAt, locale: locale) : nil,
      playbackState: finished && !removing
        ? queue.currentPlayedRule.playbackState(startFrom: item.playbackStartFrom) : .unplayed,
      showsDisclosure: false,
      downloadState: removing
        ? .removing(on: isPad ? .iPad : .iPhone)
        : item.downloadState(queuePosition: queuePosition))
  }

  @ViewBuilder
  private func row(_ item: PutioOfflineItem, queuePosition: Int?) -> some View {
    let model = rowModel(item, queuePosition: queuePosition)
    if isRemoving(item) {
      PutioFileRow(model)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: "removing"))
        .accessibilityIdentifier("downloads.item.\(item.id.rawValue)")
    } else if isEditing {
      PutioSelectableRow(isSelected: selection.contains(item.id)) {
        selection.toggle(item.id)
      } content: {
        PutioFileRow(model, showsIcon: false)
      }
      .accessibilityIdentifier("downloads.item.\(item.id.rawValue)")
      .accessibilityValue(Text(selection.contains(item.id) ? "Selected" : "Not selected"))
    } else {
      controlledRow(item, model: model)
    }
  }

  @ViewBuilder
  private func controlledRow(_ item: PutioOfflineItem, model: PutioFileRowModel) -> some View {
    Group {
      if item.stage == .completed {
        Button {
          if let onSelect {
            onSelect(item)
          } else if item.isPlayable {
            onOpen(item)
          } else {
            infoItem = item
          }
        } label: {
          PutioFileRow(model)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(accessibilityValue(item)))
      } else {
        PutioFileRow(model) { action in
          queue.perform(action, fileID: item.id)
        }
        .modifier(PutioOfflineRowTap(select: onSelect.map { select in { select(item) } }))
        .accessibilityElement(children: .contain)
        .accessibilityValue(Text(accessibilityValue(item)))
      }
    }
    .modifier(
      PutioOfflineColumnRow(
        id: item.id, inColumns: onSelect != nil, isOpen: !isEditing && openID == item.id)
    )
    .accessibilityIdentifier("downloads.item.\(item.id.rawValue)")
    .swipeActions(edge: .trailing, allowsFullSwipe: false) { swipeAction(item) }
    .contextMenu {
      menu(item)
    }
  }

  private func isInFlight(_ item: PutioOfflineItem) -> Bool {
    switch item.stage {
    case .completed, .failed, .missing: false
    case .queued, .waitingToConvert, .converting, .downloading, .waitingForNetwork,
      .waitingForStorage, .paused:
      true
    }
  }

  @ViewBuilder
  private func swipeAction(_ item: PutioOfflineItem) -> some View {
    if isInFlight(item) {
      Button {
        queue.remove(fileIDs: [item.id])
      } label: {
        Label {
          Text(verbatim: String(localized: "Cancel download", bundle: .putioCore))
        } icon: {
          Image(putioIcon: .xCircle)
        }
        .labelStyle(.iconOnly)
      }
      .tint(PutioTheme.Colors.destructive)
      .accessibilityIdentifier("downloads.cancel.\(item.id.rawValue)")
    } else {
      Button {
        pendingRemoval = [item]
      } label: {
        Label {
          Text(verbatim: removalCopy.actionTitle)
        } icon: {
          Image(putioIcon: .minusCircle)
        }
        .labelStyle(.iconOnly)
      }
      .tint(PutioTheme.Colors.destructive)
      .accessibilityIdentifier("downloads.remove.\(item.id.rawValue)")
    }
  }

  @ViewBuilder
  private func menu(_ item: PutioOfflineItem) -> some View {
    switch item.stage {
    case .completed:
      if item.isPlayable {
        menuButton(String(localized: "Play", bundle: .putioCore), icon: .play, id: "play", item) {
          onOpen(item)
        }
      }
      if onSelect == nil {
        menuButton(String(localized: "Info"), icon: .info, id: "info", item) {
          infoItem = item
        }
      }
      selectButton(item)
      Divider()
      removeButton(item)
    case .failed(let failure):
      if failure.canRetry {
        menuButton(
          String(localized: "Try again", bundle: .putioCore), icon: .arrowCounterClockwise,
          id: "retry", item
        ) {
          queue.retry(fileID: item.id)
        }
      }
      selectButton(item)
      Divider()
      removeButton(item)
    case .missing:
      menuButton(
        String(localized: "Download again", bundle: .putioCore), icon: .arrowCircleDown,
        id: "retry", item
      ) {
        queue.retry(fileID: item.id)
      }
      selectButton(item)
      Divider()
      removeButton(item)
    case .paused where !queue.isWaitingForSlot(item.id):
      menuButton(String(localized: "Resume", bundle: .putioCore), icon: .play, id: "resume", item) {
        queue.resume(fileID: item.id)
      }
      selectButton(item)
      Divider()
      cancelButton(item)
    case .queued, .waitingToConvert, .converting, .downloading, .waitingForNetwork,
      .waitingForStorage, .paused:
      menuButton(String(localized: "Pause"), icon: .pause, id: "pause", item) {
        queue.pause(fileID: item.id)
      }
      selectButton(item)
      Divider()
      cancelButton(item)
    }
  }

  private func menuButton(
    _ title: String, icon: PutioIcon, id: String, _ item: PutioOfflineItem,
    role: ButtonRole? = nil, action: @escaping () -> Void
  ) -> some View {
    Button(role: role, action: action) {
      PutioMenuLabel(title, icon: icon)
    }
    .tint(role == .destructive ? nil : PutioTheme.Colors.textPrimary)
    .accessibilityIdentifier("downloads.\(id).\(item.id.rawValue)")
  }

  private func selectButton(_ item: PutioOfflineItem) -> some View {
    menuButton(
      String(localized: "Select", bundle: .putioCore), icon: .checkCircle, id: "select", item
    ) {
      selection.begin()
      selection.toggle(item.id)
    }
  }

  private func cancelButton(_ item: PutioOfflineItem) -> some View {
    menuButton(
      String(localized: "Cancel download", bundle: .putioCore), icon: .xCircle, id: "cancel", item,
      role: .destructive
    ) {
      queue.remove(fileIDs: [item.id])
    }
  }

  private func removeButton(_ item: PutioOfflineItem) -> some View {
    menuButton(
      removalCopy.actionTitle, icon: .minusCircle, id: "remove-menu", item,
      role: .destructive
    ) {
      pendingRemoval = [item]
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    if !queue.items.isEmpty, !isEditing {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button {
            selection.begin()
          } label: {
            PutioMenuLabel(String(localized: "Select", bundle: .putioCore), icon: .checkCircle)
          }
          .accessibilityIdentifier("downloads.select")
          switch queue.bulkAction {
          case .pauseAll:
            Button {
              queue.pauseAll()
            } label: {
              PutioMenuLabel(String(localized: "Pause all"), icon: .pause)
            }
            .accessibilityIdentifier("downloads.pause-all")
          case .resumeAll:
            Button {
              queue.resumeAll()
            } label: {
              PutioMenuLabel(String(localized: "Resume all"), icon: .play)
            }
            .accessibilityIdentifier("downloads.resume-all")
          case nil:
            EmptyView()
          }
        } label: {
          Label(String(localized: "More", bundle: .putioCore), systemImage: "ellipsis")
        }
        .accessibilityIdentifier("downloads.more")
      }
    }
  }

  private func accessibilityValue(_ item: PutioOfflineItem) -> String {
    let stage = stageValue(item)
    return item.isWatched == true ? "\(stage);watched" : stage
  }

  private func stageValue(_ item: PutioOfflineItem) -> String {
    switch item.stage {
    case .queued: "queued"
    case .waitingToConvert: "waiting-to-convert"
    case .converting(let progress): "converting;\(Int(progress * 100))"
    case .downloading(let progress): "downloading;\(Int(progress * 100))"
    case .waitingForNetwork(let progress): "waiting-network;\(Int(progress * 100))"
    case .waitingForStorage: "waiting-storage"
    case .paused(let progress) where queue.isWaitingForSlot(item.id):
      "queued;\(Int(progress * 100))"
    case .paused(let progress): "paused;\(Int(progress * 100))"
    case .completed: "completed"
    case .failed(let failure):
      item.failedProgress.map { "failed;\(failure.kind.rawValue);\(Int($0 * 100))" }
        ?? "failed;\(failure.kind.rawValue)"
    case .missing: "missing"
    }
  }

  private func byteText(_ bytes: Int64) -> String {
    PutioFileRowModel.sizeText(bytes: bytes)
  }
}

private struct PutioOfflineRowTap: ViewModifier {
  let select: (@MainActor () -> Void)?

  func body(content: Content) -> some View {
    if let select {
      content
        .contentShape(Rectangle())
        .onTapGesture { select() }
        .accessibilityAction { select() }
    } else {
      content
    }
  }
}

extension View {
  func putioOfflineColumnMargins(_ inColumns: Bool) -> some View {
    listSectionMargins(.horizontal, inColumns ? PutioTheme.Spacing.space0 : nil)
      .listSectionSeparator(inColumns ? .hidden : .automatic)
  }

  func putioOfflineColumnRowInsets(_ inColumns: Bool) -> some View {
    listRowInsets(.horizontal, inColumns ? PutioOfflineColumnLayout.rowInset : nil)
  }
}

enum PutioOfflineColumnLayout {
  static let rowInset = PutioTheme.Spacing.space3
}

private struct PutioOfflineColumnRow: ViewModifier {
  let id: PutioFileID
  let inColumns: Bool
  let isOpen: Bool

  func body(content: Content) -> some View {
    if inColumns {
      content
        .putioListDetailRow(id)
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width * 2 }
    } else if isOpen {
      content
        .listRowBackground(
          Color(uiColor: .secondarySystemGroupedBackground)
            .overlay(PutioTheme.Colors.accent.opacity(0.14))
        )
        .accessibilityAddTraits(.isSelected)
    } else {
      content
    }
  }
}

/// Writes can fail while queuing from Files or during playback, so the
/// signed-in shell presents the failure on every tab, not only in Downloads.
struct PutioOfflinePersistenceFailureAlert: ViewModifier {
  let queue: PutioOfflineQueue
  /// Dismissing clears this, and each report sets it again, so a retry that
  /// fails again presents a new alert.
  @State private var shown: PutioOfflinePersistenceFailure?

  func body(content: Content) -> some View {
    content
      .onChange(of: queue.persistenceFailureReports, initial: true) {
        shown = queue.persistenceFailure
      }
      .putioAlert(
        shown?.title ?? "",
        isPresented: Binding(
          get: { shown != nil && queue.persistenceFailure != nil },
          set: { if !$0 { shown = nil } }),
        message: shown?.message,
        actions: actions
      )
  }

  private var actions: [PutioAlertAction] {
    guard shown != nil else { return [] }
    return [
      PutioAlertAction(
        String(localized: "OK", bundle: .putioCore), tier: .cancel, id: "downloads.save-dismiss"
      ) { [queue] in
        queue.dismissPersistenceFailure()
      },
      PutioAlertAction(
        String(localized: "Try again", bundle: .putioCore), tier: .primary,
        id: "downloads.save-retry"
      ) { [queue] in
        Task {
          try? await Task.sleep(for: .milliseconds(500))
          queue.retryPersisting()
        }
      },
    ]
  }
}

/// What one finished download stores: its size, when it landed, its length
/// and the audio and subtitle languages on disk.
struct PutioOfflineInfoView: View {
  let item: PutioOfflineItem
  let source: URL?
  @Environment(\.locale) private var locale
  @State private var lengthSeconds: Int?
  @State private var contentHeight: CGFloat = 0

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: PutioTheme.Spacing.space3) {
        Text(verbatim: item.name)
          .putioFont(PutioTheme.Typography.subheading)
          .foregroundStyle(PutioTheme.Colors.textPrimary)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("downloads.info.title")
        facts
      }
      .padding(.horizontal, PutioTheme.Spacing.space3)
      .padding(.top, PutioTheme.Spacing.space4)
      .padding(.bottom, PutioTheme.Spacing.space3)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        contentHeight = $0
      }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(idealHeight: contentHeight > 0 ? contentHeight : nil)
    .background(PutioTheme.Components.Sheet.background)
    .presentationDragIndicator(.visible)
    .presentationSizing(.form.fitted(horizontal: false, vertical: true))
    .presentationBackground(PutioTheme.Components.Sheet.background)
    .task(id: source) {
      guard let source, let seconds = await PutioVideoLength.seconds(of: source),
        !Task.isCancelled
      else { return }
      lengthSeconds = Int(seconds.rounded())
    }
    .accessibilityIdentifier("downloads.info-sheet.\(item.id.rawValue)")
    .putioContentHeightDetents(contentHeight, fallback: .medium)
  }

  private var facts: some View {
    Grid(
      alignment: .leading,
      horizontalSpacing: PutioTheme.Spacing.space3,
      verticalSpacing: PutioTheme.Spacing.space2
    ) {
      if let size = item.storedSizeText {
        fact(
          "size", label: String(localized: "Size", bundle: .putioCore), value: size, numeric: true)
      }
      fact(
        "downloaded", label: String(localized: "Downloaded"),
        value: PutioBrowserItemPresentation.relativeDateText(
          for: item.completedAt ?? item.createdAt, locale: locale))
      if let lengthSeconds {
        fact(
          "length", label: String(localized: "Length", bundle: .putioCore),
          value: PutioFileDetailText.clock(seconds: lengthSeconds), numeric: true)
      }
      if let audio = languages(item.storedAudioTracks) {
        fact("audio", label: String(localized: "Audio", bundle: .putioCore), value: audio)
      }
      if let subtitles = languages(item.storedSubtitleTracks) {
        fact(
          "subtitles", label: String(localized: "Subtitles", bundle: .putioCore), value: subtitles)
      }
    }
  }

  private static let labelWidth =
    PutioTheme.Spacing.space6 - PutioTheme.Spacing.space3 + PutioTheme.Spacing.space1

  private func languages(_ tracks: [PutioOfflineTrack]) -> String? {
    var seen = Set<String>()
    let names = tracks.map(\.displayName).filter { !$0.isEmpty && seen.insert($0).inserted }
    return names.isEmpty ? nil : names.formatted(.list(type: .and, width: .narrow).locale(locale))
  }

  private func fact(_ id: String, label: String, value: String, numeric: Bool = false)
    -> some View
  {
    GridRow(alignment: .firstTextBaseline) {
      Text(label)
        .putioFont(PutioTheme.Typography.body)
        .foregroundStyle(PutioTheme.Colors.textSecondary)
        .frame(minWidth: Self.labelWidth, alignment: .leading)
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier("downloads.info.\(id)")
      Group {
        if numeric {
          Text(verbatim: value).putioFont(PutioTheme.Typography.numeric)
        } else {
          Text(verbatim: value).putioFont(PutioTheme.Typography.body)
        }
      }
      .foregroundStyle(PutioTheme.Colors.textPrimary)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityHidden(true)
    }
  }
}
