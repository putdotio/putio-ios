import Foundation
import PutioCore

/// Queue persistence is a JSON document in Application Support. The queue is
/// small, read once at launch, and written on every change; a database would
/// add a dependency for nothing.
struct PutioOfflineStore: Sendable {
  private struct Document: Codable {
    let version: Int
    var items: [PutioOfflineItem]
    var concurrencyLimit: Int
    var waitingForSlot: [PutioFileID]?
  }

  struct Loaded {
    var items: [PutioOfflineItem]
    var concurrencyLimit: Int
    var waitingForSlot: [PutioFileID] = []
  }

  let directory: URL
  let backupExclusionRoot: URL

  static var defaultRoot: URL {
    #if DEBUG
      let name = LocalServer.current == nil ? "OfflineDownloads" : "LocalServerDownloads"
    #else
      let name = "OfflineDownloads"
    #endif
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: name, directoryHint: .isDirectory)
  }

  /// Each account keeps its own queue so a later sign-in never sees, plays,
  /// or deletes another account's downloads.
  init(directory: URL? = nil, accountID: Int? = nil) {
    if let directory {
      self.directory = directory
      backupExclusionRoot = directory
    } else {
      var base = Self.defaultRoot
      backupExclusionRoot = base
      if let accountID {
        base = base.appending(path: "account-\(accountID)", directoryHint: .isDirectory)
      }
      self.directory = base
    }
  }

  @MainActor static func removeForSignOut(accountID: Int, scenario: HarnessScenario) async throws {
    PutioFilesNavigationRestoration().clear(accountID: accountID)
    let engine = PutioSystemOfflineDownloadEngine(accountID: accountID)
    try await engine.cancelForSignOut()
    var directory: URL?
    #if DEBUG
      if scenario == .filesBrowser {
        let seeded = HarnessDownloadsFixture.parse(HarnessLaunch.arguments) != nil
        directory = FileManager.default.temporaryDirectory.appending(
          path: seeded ? "harness-offline-fixture" : "harness-offline")
      }
    #endif
    let store = PutioOfflineStore(directory: directory, accountID: accountID)
    try await store.removePackagesForSignOut()
    try await removeOriginals(accountID: accountID)
    #if DEBUG
      if scenario == .filesBrowser,
        HarnessLaunch.arguments.contains("--putio-harness-hold-removal")
      {
        CFNotificationCenterPostNotification(
          CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName("io.put.harness.removing-downloads" as CFString), nil, nil, true)
        try await Task.sleep(for: .seconds(90))
      }
    #endif
    try await store.removeQueueForSignOut()
  }

  @concurrent
  private static func removeOriginals(accountID: Int) async throws {
    let originals = defaultRoot.appending(path: "originals")
    let entries: [URL]
    do {
      entries = try FileManager.default.contentsOfDirectory(
        at: originals, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile { return }
    let prefix = "\(accountID)-"
    for url in entries where url.lastPathComponent.hasPrefix(prefix) {
      guard Int(url.lastPathComponent.dropFirst(prefix.count)) != nil else { continue }
      try removeIfPresent(url)
    }
  }

  @concurrent
  func removePackagesForSignOut() async throws {
    var paths = Set<String>()
    do {
      let data = try Data(contentsOf: packagesURL)
      paths.formUnion(try JSONDecoder().decode([String].self, from: data))
    } catch CocoaError.fileReadNoSuchFile {}
    do {
      let data = try Data(contentsOf: fileURL)
      if let document = try? JSONDecoder().decode(Document.self, from: data) {
        paths.formUnion(document.items.compactMap(\.localPath))
      }
    } catch CocoaError.fileReadNoSuchFile {}
    for path in paths {
      try Task.checkCancellation()
      let url = await PutioOfflineQueue.localURL(for: path)
      try Self.removeIfPresent(url)
    }
  }

  @concurrent
  func removeQueueForSignOut() async throws {
    try Self.removeIfPresent(directory)
  }

  static func removeIfPresent(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
  }

  func excludeFromBackup(fileManager: FileManager = .default) throws {
    try fileManager.createDirectory(at: backupExclusionRoot, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var root = backupExclusionRoot
    try root.setResourceValues(values)
  }

  private var fileURL: URL { directory.appending(path: "queue.json") }

  static let version = 1

  /// A document that fails to decode is set aside as `queue.corrupt.json`
  /// rather than silently replaced, so stored assets can still be recovered.
  func load() -> Loaded {
    let empty = Loaded(
      items: [], concurrencyLimit: PutioOfflineQueue.defaultConcurrencyLimit)
    guard let data = try? Data(contentsOf: fileURL) else { return empty }
    guard let document = try? JSONDecoder().decode(Document.self, from: data),
      document.version == Self.version
    else {
      try? FileManager.default.removeItem(at: corruptURL)
      try? FileManager.default.moveItem(at: fileURL, to: corruptURL)
      return empty
    }
    let limit =
      PutioOfflineQueue.concurrencyLimits.contains(document.concurrencyLimit)
      ? document.concurrencyLimit : PutioOfflineQueue.defaultConcurrencyLimit
    return Loaded(
      items: document.items, concurrencyLimit: limit,
      waitingForSlot: document.waitingForSlot ?? [])
  }

  private var corruptURL: URL { directory.appending(path: "queue.corrupt.json") }

  func save(
    items: [PutioOfflineItem], concurrencyLimit: Int,
    waitingForSlot: [PutioFileID] = []
  ) throws {
    let document = Document(
      version: Self.version, items: items, concurrencyLimit: concurrencyLimit,
      waitingForSlot: waitingForSlot.isEmpty ? nil : waitingForSlot)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(document)
    guard (try? Data(contentsOf: fileURL)) != data else { return }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
  }

  /// Packages live where AVFoundation put them, outside `directory`, so a
  /// quarantined queue would orphan them. Every location the engine reports
  /// is also kept in `packages.json`, written independently of the queue, so
  /// a purge can still find media the queue no longer lists.
  private var packagesURL: URL { directory.appending(path: "packages.json") }

  func loadPackages() -> Set<String> {
    guard let data = try? Data(contentsOf: packagesURL),
      let paths = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Set(paths)
  }

  func recordPackages(at relativePaths: some Sequence<String>) throws {
    try updatePackages(recording: relativePaths, forgetting: [])
  }

  func forgetPackage(at relativePath: String) throws {
    try updatePackages(recording: [], forgetting: [relativePath])
  }

  /// One write for both directions; an unchanged record is not rewritten.
  func updatePackages(
    recording: some Sequence<String>, forgetting: some Sequence<String>
  ) throws {
    var packages = loadPackages()
    let before = packages
    packages.formUnion(recording)
    packages.subtract(forgetting)
    guard packages != before else { return }
    try savePackages(packages)
  }

  /// An empty set removes the file so a purge is not undone by a late event
  /// recreating the account directory.
  private func savePackages(_ packages: Set<String>) throws {
    guard !packages.isEmpty else {
      do { try FileManager.default.removeItem(at: packagesURL) } catch CocoaError.fileNoSuchFile {}
      return
    }
    let data = try JSONEncoder().encode(packages.sorted())
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: packagesURL, options: .atomic)
  }
}
