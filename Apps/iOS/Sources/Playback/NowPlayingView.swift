import PutioCore
import SwiftUI

struct PutioAudioPlayerView: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  let model: PutioAudioPlayerModel
  let sleepTimer: PutioAudioSleepTimer
  var castButton: AnyView?
  var receiverName: String?
  var onStopCasting: (() -> Void)?
  var castMenuItem: AnyView?
  let onDismiss: @MainActor () -> Void
  var showsHarnessReadiness = false
  @State private var showsUpNext = false

  var body: some View {
    if #available(iOS 27.1, *) {
      PutioRailEdgeReader { player(railed: $0 != nil) }
    } else {
      player(railed: false)
    }
  }

  private func player(railed: Bool) -> some View {
    NavigationStack {
      content(railed: railed)
        .putioContentBackground()
        .toolbar { toolbar(railed: railed) }
    }
    .sheet(isPresented: $showsUpNext) {
      PutioAudioUpNextSheet(model: model)
    }
    .onChange(of: hasFailed) { _, failed in
      if failed { showsUpNext = false }
    }
    .presentationDragIndicator(horizontalSizeClass == .regular ? .visible : .hidden)
    .presentationSizing(.form)
    .overlay { harnessProbes }
    .overlay(alignment: .bottomLeading) { harnessSleepClock }
  }

  @ViewBuilder
  private func content(railed: Bool) -> some View {
    switch model.state {
    case .loading:
      PutioLoadingStateView(title: String(localized: "Preparing audio…"))
        .accessibilityIdentifier("audio.loading")
    case .failed where model.isOnReceiver:
      PutioErrorStateView(
        title: String(localized: "Can’t play this on \(receiverLabel)."),
        retryTitle: String(localized: "Try again", bundle: .putioCore),
        retryIdentifier: "audio.retry"
      ) {
        Task { await model.retry() }
      }
      .secondaryAction(String(localized: "Stop casting"), identifier: "cast.stop") {
        onStopCasting?()
      }
    case .failed(_, let failure):
      PutioErrorStateView(
        title: String(localized: "Couldn’t play this audio", bundle: .putioCore),
        message: failure.audioMessage,
        retryTitle: String(localized: "Try again", bundle: .putioCore),
        retryIdentifier: "audio.retry"
      ) {
        Task { await model.retry() }
      }
    case .playing, .paused, .interrupted, .ended:
      PutioNowPlayingDetails(
        model: model, sleepTimer: sleepTimer,
        receiverName: model.isOnReceiver ? receiverLabel : nil,
        layout: railed ? .railed : .standard
      ) { showsUpNext = true }
    }
  }

  private var receiverLabel: String {
    receiverName ?? String(localized: "Chromecast")
  }

  private var hasFailed: Bool {
    if case .failed = model.state { return true }
    return false
  }

  @ToolbarContentBuilder
  private func toolbar(railed: Bool) -> some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Button(action: onDismiss) {
        Image(putioIcon: railed ? .caretLeft : .caretDown)
          .resizable()
          .scaledToFit()
          .frame(width: 18, height: 18)
      }
      .accessibilityLabel(Text("Back", bundle: .putioCore))
      .accessibilityIdentifier("audio.collapse")
    }
    if showsRoutes {
      if #available(iOS 27.1, *), railed {
        ToolbarItem(placement: .topBarTrailing) { airPlay }
          .axisBehavior(.verticalPreferred)
        if let castMenuItem {
          ToolbarOverflowMenu { castMenuItem }
        }
      } else {
        ToolbarItemGroup(placement: .topBarTrailing) {
          airPlay
          if let castButton { castButton }
        }
      }
    }
  }

  private var airPlay: some View {
    PutioAudioRoutePicker()
      .frame(width: 24, height: 24)
      .accessibilityLabel(Text("Audio output"))
      .accessibilityIdentifier("audio.airplay")
  }

  private var showsRoutes: Bool {
    switch model.state {
    case .playing, .paused, .interrupted, .ended: true
    case .failed: model.isOnReceiver
    case .loading: false
    }
  }

  @ViewBuilder
  private var harnessProbes: some View {
    #if DEBUG
      if showsHarnessReadiness {
        HarnessProbesView(probes: [
          .audioState(
            "id=\(model.track.id.rawValue);state=\(stateName)\(model.isOnReceiver ? ";receiver" : "")"
          ),
          .audioElapsed(model.elapsedSeconds),
        ])
      }
    #endif
  }

  @ViewBuilder
  private var harnessSleepClock: some View {
    #if DEBUG
      if showsHarnessReadiness, let clock = sleepTimer.clock as? PutioManualSleepTimerClock {
        HarnessSleepClockProbe(clock: clock)
      }
    #endif
  }

  #if DEBUG
    private var stateName: String {
      switch model.state {
      case .loading: "loading"
      case .playing: "playing"
      case .paused: "paused"
      case .interrupted: "interrupted"
      case .failed: "failed"
      case .ended: "ended"
      }
    }
  #endif
}

private struct PutioNowPlayingDetails: View {
  let model: PutioAudioPlayerModel
  let sleepTimer: PutioAudioSleepTimer
  let receiverName: String?
  let layout: PutioNowPlayingLayout
  let showUpNext: () -> Void
  @ScaledMetric(relativeTo: .body) private var estimatedDetailsHeight: CGFloat = 330
  @State private var measuredDetailsHeight: CGFloat?
  @State private var scrubSeconds: Double?

  var body: some View {
    GeometryReader { geometry in
      let width = min(geometry.size.width, PutioNowPlayingMetrics.maxWidth)
      let top = PutioTheme.Spacing.space3
      let bottom = PutioTheme.Spacing.space4
      let artwork = max(
        PutioNowPlayingMetrics.minArtwork,
        min(
          width - PutioNowPlayingMetrics.inset * 2,
          geometry.size.height
            - (measuredDetailsHeight.map { $0 + PutioNowPlayingMetrics.sectionGap + top + bottom }
              ?? estimatedDetailsHeight),
          layout.maxArtwork))
      ScrollView {
        VStack(spacing: PutioNowPlayingMetrics.sectionGap) {
          artworkTile(side: artwork)
          VStack(spacing: 0) {
            heading
            scrubber.padding(.top, layout.scrubberGap)
            transport.padding(.top, layout.transportGap)
            chips.padding(.top, layout.chipsGap)
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            measuredDetailsHeight = $0
          }
        }
        .padding(.horizontal, PutioNowPlayingMetrics.inset)
        .padding(.top, top)
        .padding(.bottom, bottom)
        .frame(width: width)
        .frame(maxWidth: .infinity)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private func artworkTile(side: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: PutioNowPlayingMetrics.artworkRadius, style: .continuous)
      .fill(PutioTheme.Colors.surface)
      .frame(width: side, height: side)
      .overlay {
        Image(putioIcon: .fileAudio)
          .resizable()
          .scaledToFit()
          .frame(width: side * 0.3, height: side * 0.3)
          .foregroundStyle(PutioTheme.Components.FileRow.icon)
      }
      .accessibilityHidden(true)
  }

  private var heading: some View {
    VStack(alignment: .leading, spacing: PutioTheme.Spacing.space1) {
      Text(model.track.title)
        .putioFont(PutioNowPlayingMetrics.titleFont)
        .foregroundStyle(PutioTheme.Colors.textPrimary)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("audio.title")
      if let receiverName {
        HStack(spacing: PutioTheme.Spacing.space2) {
          PutioIconView(.screencastFill, size: PutioNowPlayingMetrics.receiverIcon)
            .foregroundStyle(PutioTheme.Colors.accent)
            .accessibilityHidden(true)
          Text(String(localized: "Playing on \(receiverName)"))
            .putioFont(PutioTheme.Typography.body)
            .foregroundStyle(PutioTheme.Colors.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audio.receiver")
      } else {
        Text(model.neighbours?.folderName ?? " ")
          .putioFont(PutioTheme.Typography.body)
          .foregroundStyle(PutioTheme.Colors.textSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .accessibilityHidden(model.neighbours?.folderName == nil)
          .accessibilityIdentifier("audio.folder")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var scrubber: some View {
    let elapsed = scrubSeconds.map { Int($0.rounded(.down)) } ?? model.elapsedSeconds
    return VStack(spacing: PutioTheme.Spacing.space2) {
      Slider(
        value: Binding(
          get: { scrubSeconds ?? Double(model.elapsedSeconds) },
          set: { seconds in
            if scrubSeconds == nil {
              model.seek(to: Int(seconds.rounded(.down)))
            } else {
              scrubSeconds = seconds
            }
          }
        ),
        in: 0...Double(max(model.durationSeconds ?? 0, 1)),
        onEditingChanged: { editing in
          if editing {
            scrubSeconds = Double(model.elapsedSeconds)
          } else if let scrubSeconds {
            model.seek(to: Int(scrubSeconds.rounded(.down)))
            self.scrubSeconds = nil
          }
        }
      )
      .sliderThumbVisibility(.hidden)
      .tint(PutioTheme.Colors.accent)
      .disabled(model.durationSeconds == nil)
      .accessibilityLabel(Text("Playback position", bundle: .putioCore))
      .accessibilityValue(Text(PutioAudioClock.text(elapsed)))
      .accessibilityIdentifier("audio.scrubber")
      HStack {
        Text(PutioAudioClock.text(elapsed))
          .accessibilityIdentifier("audio.elapsed")
        Spacer(minLength: PutioTheme.Spacing.space2)
        Text(
          model.durationSeconds.map { "-" + PutioAudioClock.text(max($0 - elapsed, 0)) }
            ?? "--:--"
        )
        .accessibilityIdentifier("audio.remaining")
      }
      .putioFont(PutioTheme.Typography.numeric)
      .foregroundStyle(PutioTheme.Colors.textSecondary)
    }
  }

  private var transport: some View {
    HStack(spacing: 0) {
      skipButton(by: -PutioAudioPlayerModel.skipInterval)
      Spacer(minLength: PutioTheme.Spacing.space2)
      trackButton(
        .skipBackFill, label: String(localized: "Previous file"), identifier: "audio.previous",
        enabled: model.canSkipToPrevious
      ) { model.skipToPrevious() }
      Spacer(minLength: PutioTheme.Spacing.space2)
      Button {
        model.togglePlayPause()
      } label: {
        Image(putioIcon: model.isPlaying ? .pauseFill : .playFill)
          .resizable()
          .scaledToFit()
          .frame(width: 30, height: 30)
          .frame(width: PutioNowPlayingMetrics.playPause, height: PutioNowPlayingMetrics.playPause)
          .foregroundStyle(PutioTheme.Colors.background)
      }
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.circle)
      .tint(PutioTheme.Colors.textPrimary)
      .accessibilityLabel(
        Text(
          model.isPlaying
            ? String(localized: "Pause") : String(localized: "Play", bundle: .putioCore))
      )
      .accessibilityIdentifier("audio.play-pause")
      Spacer(minLength: PutioTheme.Spacing.space2)
      trackButton(
        .skipForwardFill, label: String(localized: "Next file", bundle: .putioCore),
        identifier: "audio.next",
        enabled: model.canSkipToNext
      ) { model.skipToNext() }
      Spacer(minLength: PutioTheme.Spacing.space2)
      skipButton(by: PutioAudioPlayerModel.skipInterval)
    }
  }

  private func trackButton(
    _ icon: PutioIcon, label: String, identifier: String, enabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(putioIcon: icon)
        .resizable()
        .scaledToFit()
        .frame(width: 24, height: 24)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .tint(PutioTheme.Colors.textPrimary)
    .disabled(!enabled)
    .accessibilityLabel(Text(label))
    .accessibilityIdentifier(identifier)
  }

  private func skipButton(by seconds: Int) -> some View {
    let step = abs(seconds)
    let forward = seconds > 0
    return Button {
      model.skip(by: seconds)
    } label: {
      Image(systemName: forward ? "goforward.\(step)" : "gobackward.\(step)")
        .font(.system(size: 24))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .tint(PutioTheme.Colors.textPrimary)
    .disabled(model.durationSeconds == nil)
    .accessibilityLabel(
      Text(
        forward
          ? String(localized: "Forward \(step) seconds", bundle: .putioCore)
          : String(localized: "Back \(step) seconds", bundle: .putioCore)
      )
    )
    .accessibilityIdentifier(forward ? "audio.skip-forward" : "audio.skip-back")
  }

  private var chips: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: PutioTheme.Spacing.space2) { chipRow }
      VStack(spacing: PutioTheme.Spacing.space2) { chipRow }
    }
  }

  @ViewBuilder
  private var chipRow: some View {
    if receiverName == nil { speedChip }
    PutioSleepTimerChip(timer: sleepTimer)
    Button(action: showUpNext) {
      PutioNowPlayingChipLabel(icon: .list, title: String(localized: "Up next", bundle: .putioCore))
    }
    .putioNowPlayingChip()
    .disabled(model.queue.count < 2)
    .accessibilityIdentifier("audio.up-next")
  }

  private var speedChip: some View {
    Menu {
      ForEach(PutioAudioSpeed.allCases, id: \.self) { speed in
        Button {
          model.setSpeed(speed)
        } label: {
          Label {
            Text(speed.title)
          } icon: {
            Image(uiImage: .putioMenuCheck(speed == model.speed))
          }
        }
        .accessibilityIdentifier("audio.speed.\(speed.identifier)")
      }
    } label: {
      PutioNowPlayingChipLabel(icon: .gauge, title: model.speed.title)
    }
    .putioNowPlayingChip()
    .accessibilityLabel(Text("Playback speed", bundle: .putioCore))
    .accessibilityValue(Text(model.speed.title))
    .accessibilityIdentifier("audio.speed")
  }
}

private struct PutioNowPlayingChipLabel: View {
  let icon: PutioIcon
  let title: String
  var isNumeric = false
  var iconColor: Color?

  var body: some View {
    HStack(spacing: PutioTheme.Spacing.space2) {
      if let iconColor {
        PutioIconView(icon, size: PutioNowPlayingMetrics.chipIcon)
          .foregroundStyle(iconColor)
          .accessibilityHidden(true)
      } else {
        PutioIconView(icon, size: PutioNowPlayingMetrics.chipIcon)
          .accessibilityHidden(true)
      }
      if isNumeric {
        Text(verbatim: title)
          .lineLimit(1)
          .putioFont(PutioTheme.Typography.numeric)
      } else {
        Text(title)
          .lineLimit(1)
          .putioFont(PutioTheme.Components.Button.label)
      }
    }
  }
}

private struct PutioSleepTimerChip: View {
  let timer: PutioAudioSleepTimer

  var body: some View {
    let left = timer.remainingSeconds.map(PutioAudioClock.text)
    Menu {
      Section(String(localized: "Sleep timer", bundle: .putioCore)) {
        row(String(localized: "Off", bundle: .putioCore), isChecked: !timer.isRunning) {
          timer.cancel()
        }
        ForEach(PutioSleepTimerChoice.allCases) { choice in
          row(choice.title, isChecked: timer.choice == choice) {
            timer.start(choice)
          }
        }
      }
    } label: {
      PutioNowPlayingChipLabel(
        icon: left == nil ? .moon : .moonFill,
        title: left ?? String(localized: "Sleep timer", bundle: .putioCore),
        isNumeric: left != nil,
        iconColor: left == nil ? nil : PutioTheme.Colors.accent
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel(left: left))
    }
    .putioNowPlayingChip()
    .accessibilityLabel(accessibilityLabel(left: left))
    .accessibilityIdentifier("audio.sleep-timer")
  }

  private func accessibilityLabel(left: String?) -> Text {
    Text(
      left.map { String(localized: "Sleep timer, \($0) left", bundle: .putioCore) }
        ?? String(localized: "Sleep timer", bundle: .putioCore))
  }

  private func row(
    _ title: String, isChecked: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Label {
        Text(title)
      } icon: {
        Image(uiImage: .putioMenuCheck(isChecked))
      }
    }
  }
}

extension View {
  fileprivate func putioNowPlayingChip() -> some View {
    buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .tint(PutioTheme.Colors.textPrimary)
  }
}

private struct PutioNowPlayingLayout {
  let maxArtwork: CGFloat
  let scrubberGap: CGFloat
  let transportGap: CGFloat
  let chipsGap: CGFloat

  static let standard = Self(
    maxArtwork: 346,
    scrubberGap: PutioNowPlayingMetrics.sectionGap,
    transportGap: PutioNowPlayingMetrics.sectionGap,
    chipsGap: PutioNowPlayingMetrics.sectionGap
  )
  static let railed = Self(maxArtwork: 266, scrubberGap: 5, transportGap: 14, chipsGap: 29)
}

private enum PutioNowPlayingMetrics {
  static let inset: CGFloat = 28
  static let sectionGap: CGFloat = 24
  static let maxWidth: CGFloat = 540
  static let minArtwork: CGFloat = 120
  static let artworkRadius: CGFloat = 28
  static let playPause: CGFloat = 60
  static let chipIcon = PutioMetricRole(value: PutioTheme.Typography.sizeBase, relativeTo: .body)
  static let receiverIcon = PutioMetricRole(value: PutioTheme.Typography.sizeSm, relativeTo: .body)
  static let titleFont = PutioFontRole(
    fontName: PutioTheme.Typography.heading.fontName,
    size: PutioTheme.Typography.sizeMd,
    lineHeight: 1.25,
    textStyle: .title3
  )
}
