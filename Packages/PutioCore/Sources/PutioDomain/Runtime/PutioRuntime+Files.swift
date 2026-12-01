import Foundation
import PutioSDK

extension PutioRuntime {
  public static let folderPageSize = 50

  public func listFiles(
    parentID: PutioFileID = .root, perPage: Int? = nil
  ) async throws -> PutioFolderContents {
    let result = try await performAuthenticatedOperation(loadsFolder: true) {
      do {
        return try await sdk.getFiles(
          parentID: parentID.rawValue, query: PutioFilesListQuery(perPage: perPage, total: true))
      } catch let error as PutioSDKError {
        throw Self.folderLoadError(error) ?? error
      }
    }
    return folderContents(from: result)
  }

  static func folderLoadError(_ error: PutioSDKError) -> PutioFolderLoadError? {
    switch error.statusCode {
    case 403 where !error.rejectsToken:
      return .forbidden
    case 503: return .unavailable
    default: break
    }
    if neverLeftDevice(error) { return .offline }
    if (error.underlyingError as? URLError)?.code == .networkConnectionLost { return .offline }
    return nil
  }

  /// Lists only the folders under `parentID`, for picking a move destination.
  /// Continue with `continueFolders`; the cursor keeps the folder filter. The
  /// shared-with-you root is not a destination, so every page drops it.
  public func listFolders(parentID: PutioFileID = .root) async throws -> PutioFolderContents {
    let result = try await performAuthenticatedOperation {
      try await sdk.getFiles(
        parentID: parentID.rawValue, query: PutioFilesListQuery(fileType: .folder))
    }
    return destinations(from: result)
  }

  /// Fetches the page after `cursor` for a listing started by `listFolders`.
  public func continueFolders(cursor: String) async throws -> PutioFolderContents {
    let result = try await performAuthenticatedOperation {
      try await sdk.continueFiles(cursor: cursor)
    }
    if let nextCursor = result.cursor, !nextCursor.isEmpty, nextCursor == cursor {
      throw PutioRuntimeError.invalidResponse
    }
    return destinations(from: result)
  }

  private func destinations(from result: PutioFilesListResult) -> PutioFolderContents {
    let contents = folderContents(from: result)
    let sharedRootIDs = Set(
      result.children.filter(\.isSharedRoot).map { PutioFileID(rawValue: $0.id) })
    guard !sharedRootIDs.isEmpty else { return contents }
    return PutioFolderContents(
      folder: contents.folder,
      items: contents.items.filter { !sharedRootIDs.contains($0.id) },
      nextCursor: contents.nextCursor,
      sort: contents.sort
    )
  }

  /// Fetches the page after `cursor` for a listing started by `listFiles`.
  public func continueFiles(cursor: String) async throws -> PutioFolderContents {
    let result = try await performAuthenticatedOperation {
      try await sdk.continueFiles(cursor: cursor)
    }
    if let nextCursor = result.cursor, !nextCursor.isEmpty, nextCursor == cursor {
      throw PutioRuntimeError.invalidResponse
    }
    return folderContents(from: result)
  }

  public func searchFiles(
    query: String, filter: PutioFileSearchFilter = .all
  ) async throws -> PutioFileSearchPage {
    let types = Self.searchTypes(filter)
    let result = try await performAuthenticatedOperation(loadsFolder: true) {
      do {
        return try await sdk.searchFiles(query: PutioFileSearchQuery(keyword: query, types: types))
      } catch let error as PutioSDKError where Self.folderLoadError(error) == .offline {
        throw PutioFolderLoadError.offline
      }
    }
    return try searchPage(from: result)
  }

  public func continueFileSearch(cursor: String) async throws -> PutioFileSearchPage {
    let result = try await performAuthenticatedOperation(loadsFolder: true) {
      do {
        return try await sdk.continueFileSearch(cursor: cursor)
      } catch let error as PutioSDKError where Self.folderLoadError(error) == .offline {
        throw PutioFolderLoadError.offline
      }
    }
    if let nextCursor = result.cursor, !nextCursor.isEmpty, nextCursor == cursor {
      throw PutioRuntimeError.invalidResponse
    }
    return try searchPage(from: result)
  }

  private static func searchTypes(_ filter: PutioFileSearchFilter) -> [PutioFileType] {
    switch filter {
    case .all, .subtitles: []
    case .folders: [.folder]
    case .videos: [.video]
    case .audio: [.audio]
    case .images: [.image]
    case .documents: [.pdf, PutioFileType(rawValue: "TEXT")]
    }
  }

  private func searchPage(from result: PutioFileSearchResponse) throws -> PutioFileSearchPage {
    guard result.total >= 0 else { throw PutioRuntimeError.invalidResponse }
    return PutioFileSearchPage(
      items: result.files.map(snapshot),
      nextCursor: result.cursor?.isEmpty == false ? result.cursor : nil,
      totalCount: result.total
    )
  }

  /// Persists the folder's sort on the server. Callers reload the folder to see
  /// the new order.
  public func setFolderSort(folderID: PutioFileID, sort: PutioFolderSort) async throws {
    let response = try await performAuthenticatedOperation(commits: true) {
      try await sdk.setSortBy(fileId: folderID.rawValue, sortBy: sort.rawValue)
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
  }

  /// Mark as played writes `start_from` 1; Mark as unplayed deletes it.
  public func setFileWatched(fileID: PutioFileID, watched: Bool) async throws {
    let response = try await performAuthenticatedOperation(commits: true) {
      if watched {
        try await sdk.setStartFrom(fileID: fileID.rawValue, time: 1)
      } else {
        try await sdk.resetStartFrom(fileID: fileID.rawValue)
      }
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
    publishWatched(fileID: fileID, isWatched: watched, isMark: true)
  }

  private func folderContents(from result: PutioFilesListResult) -> PutioFolderContents {
    PutioFolderContents(
      folder: result.parent.map(snapshot),
      items: result.children.map(snapshot),
      nextCursor: result.cursor?.isEmpty == false ? result.cursor : nil,
      sort: result.parent.flatMap { PutioFolderSort(rawValue: $0.sortBy) },
      totalCount: result.total
    )
  }

  public func createFolder(name: String, parentID: PutioFileID) async throws -> PutioFileItem {
    let folder = try await performAuthenticatedOperation {
      try await sdk.createFolder(name: name, parentID: parentID.rawValue)
    }
    return snapshot(folder)
  }

  public func renameFile(fileID: PutioFileID, name: String) async throws {
    let response = try await performAuthenticatedOperation {
      try await sdk.renameFile(fileID: fileID.rawValue, name: name)
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
  }

  public func moveFile(fileID: PutioFileID, to parentID: PutioFileID) async throws {
    let response = try await performAuthenticatedOperation {
      try await sdk.moveFiles(fileIDs: [fileID.rawValue], parentID: parentID.rawValue)
    }

    guard response.status == "OK" else {
      throw PutioRuntimeError.invalidResponse
    }
    guard !response.errors.isEmpty else { return }
    guard response.errors.count == 1, response.errors[0].id == fileID.rawValue else {
      throw PutioRuntimeError.invalidResponse
    }
    if response.errors[0].errorType == "NAME_ALREADY_EXIST" { throw PutioMoveNameTaken() }
    throw runtimeError(forStructuredStatusCode: response.errors[0].statusCode)
  }

  /// Moves every file in one request. Returns the items the server reported
  /// as failed; a thrown error means none of them moved.
  public func moveFiles(
    fileIDs: [PutioFileID], to parentID: PutioFileID
  ) async throws -> [PutioFileID: PutioRuntimeError] {
    guard !fileIDs.isEmpty else { return [:] }
    let response = try await performAuthenticatedOperation {
      try await sdk.moveFiles(fileIDs: fileIDs.map(\.rawValue), parentID: parentID.rawValue)
    }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
    let requested = Set(fileIDs)
    var failures: [PutioFileID: PutioRuntimeError] = [:]
    for error in response.errors {
      let id = PutioFileID(rawValue: error.id)
      guard requested.contains(id), failures[id] == nil else {
        throw PutioRuntimeError.invalidResponse
      }
      failures[id] = runtimeError(forStructuredStatusCode: error.statusCode)
    }
    return failures
  }

  /// Deletes every file in one request; the server applies it to all or none.
  public func deleteFiles(fileIDs: [PutioFileID], permanently: Bool = false) async throws {
    guard !fileIDs.isEmpty else { return }
    guard !session.isAccountPreferencesStale, !session.isUpdatingAccountPreferences else {
      throw PutioRuntimeError.transient
    }
    let options = PutioFileDeleteOptions(skipTrash: permanently ? true : nil)
    // The SDK throws only for HTTP errors; a 2xx body can still report failure.
    let response = try await performAuthenticatedOperation { () async throws -> PutioOKResponse? in
      do {
        return try await sdk.deleteFiles(fileIDs: fileIDs.map(\.rawValue), options: options)
      } catch let error as PutioSDKError
        where error.matches(statusCode: 400, errorType: "FileDeleteChildrenLimitError")
      {
        return nil
      }
    }
    guard let response else { throw PutioTrashChildrenLimit() }
    guard response.status == "OK" else { throw PutioRuntimeError.invalidResponse }
  }

  public func deleteFile(fileID: PutioFileID, permanently: Bool = false) async throws {
    try await deleteFiles(fileIDs: [fileID], permanently: permanently)
  }

  /// A file's metadata and saved position.
  static let fileMetadataQuery = PutioFileDetailsQuery(videoMetadata: true)

  public func getFile(fileID: PutioFileID) async throws -> PutioFileItem {
    guard fileID.rawValue > 0 else { throw PutioRuntimeError.invalidResponse }
    let file = try await performAuthenticatedOperation {
      try await sdk.getFile(fileID: fileID.rawValue, query: Self.fileMetadataQuery)
    }
    guard file.id == fileID.rawValue else { throw PutioRuntimeError.invalidResponse }
    return snapshot(file)
  }

  /// The saved position, length and subtitle languages a video's detail
  /// shows. A subtitle lookup that fails, or an account that hides
  /// subtitles, leaves `subtitles` nil.
  public func videoDetails(fileID: PutioFileID) async throws -> PutioVideoDetails {
    guard fileID.rawValue > 0 else { throw PutioRuntimeError.invalidResponse }
    async let subtitles = subtitleTracks(fileID: fileID)
    let file = try await performAuthenticatedOperation {
      try await sdk.getFile(fileID: fileID.rawValue, query: Self.fileMetadataQuery)
    }
    guard file.id == fileID.rawValue else { throw PutioRuntimeError.invalidResponse }
    let duration = file.metaData.map { Int($0.duration.rounded()) }.flatMap { $0 > 0 ? $0 : nil }
    let resume = await healedPosition(
      fileID: fileID, startFrom: file.startFrom, durationSeconds: duration.map(Double.init))
    let tracks = await subtitles
    return PutioVideoDetails(
      resumePositionSeconds: resume, durationSeconds: duration,
      subtitles: tracks?.languages, subtitleFileCount: tracks?.fileCount,
      screenshotURL: Self.screenshotURL(file.screenshot))
  }

  /// A saved position past the threshold, from before the played rule,
  /// becomes 1 on the server.
  private func healedPosition(fileID: PutioFileID, startFrom: Int, durationSeconds: Double?)
    async -> Int
  {
    guard startFrom >= PutioPlayedRule.minimumPositionSeconds,
      signedInRememberVideoTime,
      playedRule.isPastThreshold(positionSeconds: startFrom, durationSeconds: durationSeconds),
      (try? await reportPlaybackPosition(fileID: fileID, seconds: PutioPlayedRule.playedMarker))
        != nil
    else { return startFrom }
    return PutioPlayedRule.playedMarker
  }

  private var signedInRememberVideoTime: Bool {
    guard case .signedIn(let account) = session.state else { return false }
    return account.rememberVideoTime
  }

  static func screenshotURL(_ raw: String) -> URL? {
    URL(string: raw).flatMap { $0.scheme == "https" ? $0 : nil }
  }

  public func videoScreenshotURL(fileID: PutioFileID) async throws -> URL? {
    guard fileID.rawValue > 0 else { throw PutioRuntimeError.invalidResponse }
    let (file, downloadToken) = try await performAuthenticatedOperation {
      (
        try await sdk.getFile(fileID: fileID.rawValue, query: Self.fileMetadataQuery),
        session.downloadToken
      )
    }
    guard file.id == fileID.rawValue else { throw PutioRuntimeError.invalidResponse }
    guard let screenshot = Self.screenshotURL(file.screenshot),
      let token = try? requireDownloadToken(downloadToken)
    else { return nil }
    return Self.authorizedMediaURL(screenshot, downloadToken: token)
  }

  static func authorizedMediaURL(_ url: URL, downloadToken: String) -> URL? {
    guard url.scheme == "https", let host = url.host()?.lowercased(),
      host == "put.io" || host.hasSuffix(".put.io"),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    components.queryItems =
      (components.queryItems ?? []).filter { $0.name != "oauth_token" }
      + [URLQueryItem(name: "oauth_token", value: downloadToken)]
    return components.url
  }

  public func videoStartPoint(fileID: PutioFileID) async throws -> PutioVideoStartPoint {
    guard fileID.rawValue > 0 else { throw PutioRuntimeError.invalidResponse }
    let file = try await performAuthenticatedOperation {
      try await sdk.getFile(
        fileID: fileID.rawValue,
        query: PutioFileDetailsQuery(mp4Status: true, videoMetadata: true))
    }
    guard file.id == fileID.rawValue else { throw PutioRuntimeError.invalidResponse }
    return PutioVideoStartPoint(
      savedSeconds: file.startFrom, durationSeconds: file.metaData?.duration,
      needsConversion: file.needConvert)
  }

  private func subtitleTracks(fileID: PutioFileID) async -> (
    languages: [String], fileCount: Int
  )? {
    guard case .signedIn(let account) = session.state, !account.hideSubtitles else { return nil }
    guard
      let response = try? await performAuthenticatedOperation({
        try await sdk.getSubtitles(fileID: fileID.rawValue)
      })
    else { return nil }
    return (
      PutioFileDetailText.subtitleLanguages(
        response.subtitles.map { (language: $0.language, name: $0.name) }),
      response.subtitles.filter { PutioSubtitleSource(apiSource: $0.source) == .folder }.count
    )
  }

  /// Resolves the download-token URL for previews and external players.
  /// Folders have no download representation and resolve as invalid.
  public func resolveFileDownloadSource(fileID: PutioFileID) async throws
    -> PutioFileDownloadSource
  {
    guard fileID.rawValue > 0 else { throw PutioRuntimeError.invalidResponse }
    let (file, downloadToken) = try await performAuthenticatedOperation {
      (
        try await sdk.getFile(fileID: fileID.rawValue, query: Self.fileMetadataQuery),
        session.downloadToken
      )
    }
    guard file.id == fileID.rawValue else { throw PutioRuntimeError.invalidResponse }
    guard let token = try? requireDownloadToken(downloadToken) else {
      throw PutioDownloadTokenUnavailable()
    }
    let item = snapshot(file)
    guard item.kind != .folder else { throw PutioRuntimeError.invalidResponse }
    return PutioFileDownloadSource(
      id: item.id, kind: item.kind, name: item.name, url: file.getDownloadURL(downloadToken: token))
  }

  private func runtimeError(forStructuredStatusCode statusCode: Int) -> PutioRuntimeError {
    switch statusCode {
    case 404:
      return .notFound
    case 429:
      return .rateLimited
    case 408, 500...599:
      return .transient
    default:
      return .unknown
    }
  }
}
