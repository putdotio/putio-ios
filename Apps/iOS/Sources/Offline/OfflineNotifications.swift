import Observation
import PutioCore
import SwiftUI
import UIKit
import UserNotifications

@MainActor
protocol PutioDownloadNotificationCenter {
  func add(_ request: UNNotificationRequest) async throws
  func pendingIDs() async -> [String]
  func deliveredIDs() async -> [String]
  func removePendingNotificationRequests(withIdentifiers identifiers: [String])
  func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: PutioDownloadNotificationCenter {
  func pendingIDs() async -> [String] {
    await pendingNotificationRequests().map(\.identifier)
  }

  func deliveredIDs() async -> [String] {
    await deliveredNotifications().map(\.request.identifier)
  }
}

@MainActor
final class PutioOfflineNotifications {
  static let shared = PutioOfflineNotifications(center: UNUserNotificationCenter.current())
  static let deniedArgument = "--putio-harness-notifications-denied"

  enum Session: Equatable {
    case restoring
    case inactive
    case active(accountID: Int, generation: UInt64)

    init(_ state: PutioSessionState, generation: UInt64, cleanupPending: Bool = false) {
      switch state {
      case .unknown, .signedOut(.restoreFailed):
        self = cleanupPending ? .inactive : .restoring
      case .signedIn(let account), .signedInUnconfirmed(let account):
        self = .active(accountID: account.id, generation: generation)
      case .signedOut, .authenticating, .signingOut:
        self = .inactive
      }
    }
  }

  private struct Download {
    let scope: UUID?
    let fileID: Int

    init?(_ identifier: String) {
      let prefix = "offline-"
      guard identifier.hasPrefix(prefix) else { return nil }
      let parts = identifier.dropFirst(prefix.count).split(
        separator: ".", omittingEmptySubsequences: false)
      guard let last = parts.last, let fileID = Int(last), fileID >= 0, String(fileID) == last
      else { return nil }
      self.fileID = fileID
      if parts.count == 1 {
        scope = nil
      } else {
        guard parts.count == 2, let scope = UUID(uuidString: String(parts[0])) else { return nil }
        self.scope = scope
      }
    }
  }

  private let center: any PutioDownloadNotificationCenter
  private let defaults: UserDefaults
  private let scopeKey = "offline.notificationScope"
  private var session: Session?
  private var currentSession: @MainActor () -> Session = { .restoring }
  private var scope: UUID?
  private var pending: Download?
  private var savedOwner: (accountID: Int, scope: UUID)? {
    guard let saved = defaults.string(forKey: scopeKey) else { return nil }
    let parts = saved.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, let accountID = Int(parts[0]),
      let scope = UUID(uuidString: String(parts[1]))
    else { return nil }
    return (accountID, scope)
  }
  private weak var deepLinks: PutioDeepLinkModel?

  init(center: any PutioDownloadNotificationCenter, defaults: UserDefaults = .standard) {
    self.center = center
    self.defaults = defaults
  }

  @discardableResult
  func updateSession(
    deepLinks: PutioDeepLinkModel, current: @escaping @MainActor () -> Session
  ) -> Task<Void, Never>? {
    self.deepLinks = deepLinks
    currentSession = current
    let next = current()
    guard next != session else { return nil }
    let previous = session
    session = next
    switch next {
    case .restoring:
      break
    case .inactive:
      scope = nil
      pending = nil
      defaults.removeObject(forKey: scopeKey)
    case .active(let accountID, _):
      if previous == nil || previous == .restoring,
        let savedOwner, savedOwner.accountID == accountID
      {
        scope = savedOwner.scope
      } else {
        let fresh = UUID()
        defaults.set("\(accountID).\(fresh.uuidString)", forKey: scopeKey)
        scope = fresh
      }
      if let pending {
        self.pending = nil
        open(pending)
      }
    }
    return Task { await clearStale() }
  }

  private func isStale(_ identifier: String) -> Bool {
    guard let download = Download(identifier) else { return false }
    guard let owner = download.scope else { return true }
    return owner != (session == .restoring ? savedOwner?.scope : scope)
  }

  private func clearStale() async {
    let pending = await center.pendingIDs().filter(isStale)
    if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
    let delivered = await center.deliveredIDs().filter(isStale)
    let stale = Set(pending + delivered)
    if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: Array(stale)) }
  }

  func presentationOptions(identifier: String) -> UNNotificationPresentationOptions {
    guard let scope, Download(identifier)?.scope == scope, currentSession() == session else {
      return []
    }
    return [.banner, .list]
  }

  @discardableResult
  func handleTap(identifier: String) -> Bool {
    guard let download = Download(identifier) else { return false }
    guard download.scope != nil else { return true }
    if session == nil || session == .restoring {
      if download.scope == savedOwner?.scope { pending = download }
    } else {
      open(download)
    }
    return true
  }

  private func open(_ download: Download) {
    guard case .active(let accountID, _) = session, currentSession() == session,
      scope == download.scope, deepLinks?.accountID == accountID,
      let url = URL(string: "putio:///downloads/\(download.fileID)")
    else { return }
    deepLinks?.receive(url)
  }

  @discardableResult
  func post(
    _ item: PutioOfflineItem, failure: PutioOfflineFailure? = nil, from origin: Session
  ) -> Task<Void, Never>? {
    guard let scope, origin == session, currentSession() == origin else { return nil }
    let request = UNNotificationRequest(
      identifier: "offline-\(scope.uuidString).\(item.id.rawValue)",
      content: failure.map { Self.failureContent(item, $0) } ?? Self.completionContent(item),
      trigger: nil)
    return Task {
      guard self.scope == scope, currentSession() == origin else { return }
      try? await center.add(request)
      guard self.scope != scope || currentSession() != origin else { return }
      center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
      center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
    }
  }

  static func requestPermissionIfNeeded(center: UNUserNotificationCenter = .current()) async {
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .notDetermined else { return }
    _ = try? await center.requestAuthorization(options: [.alert, .sound])
  }

  static func authorizationStatus() async -> UNAuthorizationStatus {
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains(deniedArgument) { return .denied }
    #endif
    return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
  }

  private static func completionContent(_ item: PutioOfflineItem) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = String(localized: "Download finished")
    content.body = item.name
    return content
  }

  static func failureContent(
    _ item: PutioOfflineItem, _ failure: PutioOfflineFailure
  ) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = String(localized: "Download failed")
    content.subtitle = item.name
    content.body = failure.reason
    return content
  }
}

@MainActor
@Observable
final class PutioOfflineNotificationStatus {
  private(set) var isOff = false
  @ObservationIgnored private let readStatus: @MainActor () async -> UNAuthorizationStatus

  init(
    readStatus: @escaping @MainActor () async -> UNAuthorizationStatus =
      PutioOfflineNotifications.authorizationStatus
  ) {
    self.readStatus = readStatus
  }

  func refresh() async {
    isOff = await readStatus() == .denied
  }

  func showsRow(hasDownloads: Bool) -> Bool {
    hasDownloads && isOff
  }
}

struct PutioOfflineNotificationsOffRow: View {
  @Environment(\.openURL) private var openURL

  var body: some View {
    HStack(spacing: PutioTheme.Spacing.space3) {
      Text("Download notifications are off")
        .putioFont(PutioTheme.Typography.body)
        .foregroundStyle(PutioTheme.Colors.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Turn on") {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else {
          return
        }
        openURL(url)
      }
      .putioFont(PutioTheme.Components.Button.label)
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .tint(PutioTheme.Colors.textPrimary)
      .accessibilityIdentifier("downloads.notifications-turn-on")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("downloads.notifications-off")
  }
}
