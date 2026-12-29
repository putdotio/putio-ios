import Foundation
import XCTest

@testable import PutioDomain

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

extension PutioRuntimeTests {
  private static let filesContinueRoute = "POST /v2/files/list/continue"
  private static let searchRoute = "GET /v2/files/search"
  private static let searchContinueRoute = "POST /v2/files/search/continue"
  private static let setSortRoute = "POST /v2/files/set-sort-by"
  private static let createFolderRoute = "POST /v2/files/create-folder"
  private static let renameFileRoute = "POST /v2/files/rename"
  private static let moveFilesRoute = "POST /v2/files/move"
  private static let deleteFilesRoute = "POST /v2/files/delete"

  func testUnauthenticatedRuntimeRejectsListingWithoutARequest() async {
    let (runtime, _) = makeRuntime(token: nil)

    await assertRuntimeError(.authenticationRequired) {
      _ = try await runtime.listFiles()
    }
    await runtime.session.restore()
    await assertRuntimeError(.authenticationRequired) {
      _ = try await runtime.listFiles()
    }

    XCTAssertTrue(fixtures.capturedRequests().isEmpty)
  }

  func testOfflineSearchesFailAsOfflineAndKeepTheSession() async {
    let (runtime, tokenStore) = await makeSignedInRuntime()
    fixtures.setNetworkFailure(true, for: Self.searchRoute)
    fixtures.setNetworkFailure(true, for: Self.searchContinueRoute)
    do {
      _ = try await runtime.searchFiles(query: "northbound")
      XCTFail("expected offline")
    } catch {
      XCTAssertEqual(error as? PutioFolderLoadError, .offline)
    }
    do {
      _ = try await runtime.continueFileSearch(cursor: "next")
      XCTFail("expected offline")
    } catch {
      XCTAssertEqual(error as? PutioFolderLoadError, .offline)
    }
    guard case .signedIn = runtime.session.state else {
      return XCTFail("an offline search ended the session")
    }
    XCTAssertNotNil(try? tokenStore.read())
  }

  func testListNamesForbiddenUnavailableAndOfflineFoldersWithoutExpiringTheSession() async {
    let cases: [(statusCode: Int?, expected: PutioFolderLoadError)] = [
      (403, .forbidden), (503, .unavailable), (nil, .offline),
    ]
    for (statusCode, expected) in cases {
      fixtures.reset()
      let (runtime, tokenStore) = await makeSignedInRuntime()
      if let statusCode {
        fixtures.setFixture(
          #"{"status":"ERROR","error_type":"HARNESS"}"#, statusCode: statusCode,
          for: Self.filesRoute)
      } else {
        fixtures.setNetworkFailure(true, for: Self.filesRoute)
      }
      do {
        _ = try await runtime.listFiles()
        XCTFail("expected \(expected)")
      } catch {
        XCTAssertEqual(error as? PutioFolderLoadError, expected)
      }
      guard case .signedIn = runtime.session.state else {
        return XCTFail("a \(expected) folder ended the session")
      }
      XCTAssertNotNil(try? tokenStore.read())
    }
  }

  func testListKeepsRateLimitAndExpiresTheSessionOnAuthenticationFailure() async {
    fixtures.reset()
    var (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"RATE"}"#, statusCode: 429, for: Self.filesRoute)
    await assertRuntimeError(.rateLimited) { _ = try await runtime.listFiles() }

    fixtures.reset()
    (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"invalid_grant"}"#, statusCode: 401, for: Self.filesRoute)
    await assertRuntimeError(.sessionExpired) { _ = try await runtime.listFiles() }
    XCTAssertEqual(runtime.session.state, .signedOut(.sessionExpired))

    fixtures.reset()
    (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"invalid_grant"}"#, statusCode: 403, for: Self.filesRoute)
    await assertRuntimeError(.sessionExpired) { _ = try await runtime.listFiles() }
    XCTAssertEqual(runtime.session.state, .signedOut(.sessionExpired))
  }

  func testListMapsAppOwnedValuesAndKeepsCursorAndSort() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      Self.filesList(cursor: "next-page", sortBy: "DATE_DESC"), for: Self.filesRoute)

    let contents = try await runtime.listFiles(parentID: .root)

    XCTAssertEqual(contents.folder?.id, .root)
    XCTAssertEqual(contents.folder?.name, "Your Files")
    XCTAssertEqual(contents.folder?.kind, .folder)
    XCTAssertEqual(contents.nextCursor, "next-page")
    XCTAssertTrue(contents.hasMore)
    XCTAssertEqual(contents.sort, .dateAddedDescending)
    XCTAssertEqual(
      contents.items.map(\.kind),
      [.video, .audio, .image, .pdf, .folder, .other("ARCHIVE"), .text]
    )

    let video = try XCTUnwrap(contents.items.first)
    XCTAssertEqual(video.id, PutioFileID(rawValue: 11))
    XCTAssertEqual(video.parentID, .root)
    XCTAssertEqual(video.name, "Episode 1.mkv")
    XCTAssertEqual(video.sizeBytes, 1_024)
    XCTAssertEqual(video.resumePositionSeconds, 42)
    XCTAssertFalse(video.isWatched, "a resume position is not played")
    XCTAssertFalse(video.isShared)
    XCTAssertEqual(
      video.createdAt,
      try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-28T10:00:00Z"))
    )
    XCTAssertEqual(
      video.updatedAt,
      try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-29T10:00:00Z"))
    )

    let description = String(reflecting: contents)
    XCTAssertFalse(description.contains("stream-secret"))
    XCTAssertFalse(description.contains("mp4-secret"))
  }

  func testNilAndEmptyCursorsDoNotClaimContinuation() async throws {
    let (runtime, _) = await makeSignedInRuntime()

    fixtures.setFixture(Self.filesList(cursor: nil), for: Self.filesRoute)
    let nilCursorContents = try await runtime.listFiles()
    XCTAssertNil(nilCursorContents.nextCursor)
    XCTAssertFalse(nilCursorContents.hasMore)

    fixtures.setFixture(Self.filesList(cursor: ""), for: Self.filesRoute)
    let emptyCursorContents = try await runtime.listFiles()
    XCTAssertNil(emptyCursorContents.nextCursor)
    XCTAssertFalse(emptyCursorContents.hasMore)
  }

  func testUnknownAndMissingSortKeysMapToNil() async throws {
    let (runtime, _) = await makeSignedInRuntime()

    fixtures.setFixture(
      Self.filesList(cursor: nil, sortBy: "FUTURE_KEY"), for: Self.filesRoute)
    let unknownSort = try await runtime.listFiles().sort
    XCTAssertNil(unknownSort)

    fixtures.setFixture(Self.filesList(cursor: nil), for: Self.filesRoute)
    let missingSort = try await runtime.listFiles().sort
    XCTAssertNil(missingSort)
  }

  func testWatchStatusSetsOrDeletesTheResumePosition() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"OK"}"#, for: "POST /v2/files/411/start-from/set")
    fixtures.setFixture(#"{"status":"OK"}"#, for: "GET /v2/files/411/start-from/delete")

    try await runtime.setFileWatched(fileID: PutioFileID(rawValue: 411), watched: true)
    let watched = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(watched.httpMethod, "POST")
    XCTAssertEqual(watched.url?.path, "/v2/files/411/start-from/set")
    let body = try XCTUnwrap(requestBodyData(for: watched))
    XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: Int], ["time": 1])

    try await runtime.setFileWatched(fileID: PutioFileID(rawValue: 411), watched: false)
    let unwatched = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(unwatched.httpMethod, "GET")
    XCTAssertEqual(unwatched.url?.path, "/v2/files/411/start-from/delete")
  }

  func testStoredWatchStatusesReachEveryWatchedChangesStream() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let setRoute = "POST /v2/files/411/start-from/set"
    fixtures.setFixture(#"{"status":"OK"}"#, for: setRoute)
    fixtures.setFixture(#"{"status":"OK"}"#, for: "GET /v2/files/411/start-from/delete")
    let changes = runtime.watchedChanges()
    let file = PutioFileID(rawValue: 411)

    try await runtime.setFileWatched(fileID: file, watched: true)
    try await runtime.setFileWatched(fileID: file, watched: false)
    try await runtime.reportPlaybackPosition(fileID: file, seconds: 1)
    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"FEATURE_DISABLED","status_code":400}"#,
      statusCode: 400, for: setRoute)
    try await runtime.reportPlaybackPosition(fileID: file, seconds: 42)
    fixtures.setFixture(#"{"status":"ERROR"}"#, for: "GET /v2/files/411/start-from/delete")
    _ = try? await runtime.setFileWatched(fileID: file, watched: false)
    fixtures.setFixture(#"{"status":"OK"}"#, for: setRoute)
    try await runtime.reportPlaybackPosition(fileID: file, seconds: 0)
    let end = PutioWatchedChange(fileID: PutioFileID(rawValue: 0), isWatched: false)
    runtime.publishWatched(fileID: end.fileID, isWatched: end.isWatched)

    var received: [PutioWatchedChange] = []
    for await change in changes {
      if change == end { break }
      received.append(change)
    }
    XCTAssertEqual(
      received,
      [
        PutioWatchedChange(fileID: file, isWatched: true, isMark: true),
        PutioWatchedChange(fileID: file, isWatched: false, isMark: true),
        PutioWatchedChange(fileID: file, isWatched: true),
        PutioWatchedChange(fileID: file, isWatched: false),
      ])
  }

  func testWatchStatusRejectsASuccessfulResponseThatIsNotOK() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"ERROR"}"#, for: "GET /v2/files/411/start-from/delete")

    do {
      try await runtime.setFileWatched(fileID: PutioFileID(rawValue: 411), watched: false)
      XCTFail("a status other than OK must not count as marked")
    } catch {
      XCTAssertEqual(error as? PutioRuntimeError, .invalidResponse)
    }
  }

  func testContinueFilesPostsTheCursorAndAppendsNothingItself() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"cursor":"","files":[{"id":31,"name":"Page 2.mkv","file_type":"VIDEO","parent_id":0,"size":1,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}]}"#,
      for: Self.filesContinueRoute
    )

    let page = try await runtime.continueFiles(cursor: "files-page-2")

    XCTAssertNil(page.folder)
    XCTAssertNil(page.nextCursor)
    XCTAssertEqual(page.items.map(\.id), [PutioFileID(rawValue: 31)])
    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.url?.path, "/v2/files/list/continue")
    let body = try XCTUnwrap(requestBodyData(for: request))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["cursor"] as? String, "files-page-2")
  }

  func testContinueFilesRejectsANonadvancingCursor() async {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"cursor":"files-page-2","files":[]}"#, for: Self.filesContinueRoute)
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.continueFiles(cursor: "files-page-2")
    }
  }

  func testSearchEncodesQueryAndMapsAppOwnedResults() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"total":2,"cursor":"search-page-2","files":[{"id":31,"name":"Summer & snow.mkv","file_type":"VIDEO","parent_id":42,"size":1024,"start_from":12,"is_shared":true,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z","stream_url":"https://example.com/stream-secret"}]}"#,
      for: Self.searchRoute
    )

    let query = "Summer & snow + 東京?"
    let page = try await runtime.searchFiles(query: query)

    XCTAssertEqual(page.totalCount, 2)
    XCTAssertEqual(page.nextCursor, "search-page-2")
    let item = try XCTUnwrap(page.items.first)
    XCTAssertEqual(item.id, PutioFileID(rawValue: 31))
    XCTAssertEqual(item.parentID, PutioFileID(rawValue: 42))
    XCTAssertEqual(item.name, "Summer & snow.mkv")
    XCTAssertEqual(item.kind, .video)
    XCTAssertEqual(item.sizeBytes, 1024)
    XCTAssertEqual(item.resumePositionSeconds, 12)
    XCTAssertTrue(item.isShared)
    XCTAssertFalse(String(reflecting: page).contains("stream-secret"))
    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertEqual(request.url?.path, "/v2/files/search")
    let components = try XCTUnwrap(
      request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    )
    XCTAssertEqual(components.queryItems?.first { $0.name == "query" }?.value, query)
    XCTAssertEqual(components.queryItems?.first { $0.name == "per_page" }?.value, "50")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Authorization")?.lowercased(), "token stored-token")
  }

  func testSearchContinuationPostsOpaqueCursorAndMapsFinalPage() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"total":2,"cursor":"","files":[{"id":32,"name":"Page 2.mkv","file_type":"VIDEO","parent_id":42,"size":1,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}]}"#,
      for: Self.searchContinueRoute
    )

    let cursor = "opaque+/= search cursor"
    let page = try await runtime.continueFileSearch(cursor: cursor)

    XCTAssertEqual(page.totalCount, 2)
    XCTAssertNil(page.nextCursor)
    XCTAssertEqual(page.items.map(\.id), [PutioFileID(rawValue: 32)])
    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.url?.path, "/v2/files/search/continue")
    let body = try XCTUnwrap(requestBodyData(for: request))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["cursor"] as? String, cursor)
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Authorization")?.lowercased(), "token stored-token")
  }

  func testSearchFiltersSendTheirPutioTypes() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"total":0,"files":[]}"#, for: Self.searchRoute)
    let expected: [(PutioFileSearchFilter, String?)] = [
      (.all, nil), (.folders, "FOLDER"), (.videos, "VIDEO"), (.audio, "AUDIO"),
      (.images, "IMAGE"), (.documents, "PDF,TEXT"), (.subtitles, nil),
    ]
    for (filter, type) in expected {
      _ = try await runtime.searchFiles(query: "tide", filter: filter)
      let request = try XCTUnwrap(fixtures.capturedRequests().last)
      let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
        .queryItems
      XCTAssertEqual(items?.first { $0.name == "type" }?.value, type, "\(filter)")
      XCTAssertEqual(items?.first { $0.name == "query" }?.value, "tide")
    }
  }

  func testSearchRejectsNegativeTotalsAndNonadvancingContinuation() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"total":-1,"files":[]}"#, for: Self.searchRoute)
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.searchFiles(query: "video")
    }
    fixtures.setFixture(
      #"{"total":3,"cursor":"same-page","files":[]}"#, for: Self.searchContinueRoute)
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.continueFileSearch(cursor: "same-page")
    }
    fixtures.setFixture(#"{"total":0,"files":[]}"#, for: Self.searchRoute)
    let emptyPage = try await runtime.searchFiles(query: "missing")
    XCTAssertEqual(emptyPage, PutioFileSearchPage(items: [], nextCursor: nil, totalCount: 0))
  }

  func testUnauthenticatedRuntimeRejectsSearchAndContinuationWithoutRequests() async {
    let (runtime, _) = makeRuntime(token: nil)
    await assertRuntimeError(.authenticationRequired) {
      _ = try await runtime.searchFiles(query: "video")
    }
    await assertRuntimeError(.authenticationRequired) {
      _ = try await runtime.continueFileSearch(cursor: "next-page")
    }
    XCTAssertTrue(fixtures.capturedRequests().isEmpty)
  }

  func testSearchAuthenticationFailuresExpireSessionAndBlockFurtherRequests() async {
    for route in [Self.searchRoute, Self.searchContinueRoute] {
      fixtures.reset()
      let (runtime, tokenStore) = await makeSignedInRuntime()
      fixtures.setFixture(
        #"{"status":"ERROR","error_type":"invalid_grant"}"#, statusCode: 401, for: route)
      await assertRuntimeError(.sessionExpired) {
        if route == Self.searchRoute {
          _ = try await runtime.searchFiles(query: "video")
        } else {
          _ = try await runtime.continueFileSearch(cursor: "next-page")
        }
      }
      XCTAssertEqual(runtime.session.state, .signedOut(.sessionExpired))
      XCTAssertNil(try? tokenStore.read())
      let requestCount = fixtures.capturedRequests().count
      await assertRuntimeError(.sessionExpired) {
        _ = try await runtime.searchFiles(query: "video")
      }
      XCTAssertEqual(fixtures.capturedRequests().count, requestCount)
    }
  }

  func testFileLookupMapsAuthoritativeFileAndRejectsWrongIdentity() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let route = "GET /v2/files/410"
    let fixture =
      #"{"file":{"id":410,"name":"Folder","file_type":"FOLDER","parent_id":42,"size":0,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}}"#
    fixtures.setFixture(fixture, for: route)
    let file = try await runtime.getFile(fileID: PutioFileID(rawValue: 410))
    XCTAssertEqual(file.kind, .folder)
    XCTAssertEqual(file.parentID, PutioFileID(rawValue: 42))
    fixtures.setFixture(
      fixture.replacingOccurrences(of: "410", with: "411"), for: route)
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.getFile(fileID: PutioFileID(rawValue: 410))
    }
    fixtures.setFixture(#"{"status":"ERROR"}"#, statusCode: 404, for: route)
    await assertRuntimeError(.notFound) {
      _ = try await runtime.getFile(fileID: PutioFileID(rawValue: 410))
    }
  }

  func testFileLookupCarriesTheLengthPutioReports() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let route = "GET /v2/files/441"
    let fixture =
      #"{"file":{"id":441,"name":"Episode.mkv","file_type":"VIDEO","parent_id":440,"size":3,"created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z","video_metadata":{"duration":2989.4}}}"#
    fixtures.setFixture(fixture, for: route)
    let video = try await runtime.getFile(fileID: PutioFileID(rawValue: 441))
    XCTAssertEqual(video.durationSeconds, 2989)
    fixtures.setFixture(
      fixture.replacingOccurrences(of: #","video_metadata":{"duration":2989.4}"#, with: ""),
      for: route)
    let unmeasured = try await runtime.getFile(fileID: PutioFileID(rawValue: 441))
    XCTAssertNil(unmeasured.durationSeconds)
  }

  func testAQueuedPositionYieldsToAServerPlayedMarkAndAnnouncesIt() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"file":{"id":441,"name":"Episode.mkv","file_type":"VIDEO","parent_id":440,"size":3,"created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z","start_from":1}}"#,
      for: "GET /v2/files/441")
    let changes = runtime.watchedChanges()

    try await runtime.reportQueuedPlaybackPosition(fileID: PutioFileID(rawValue: 441), seconds: 300)
    runtime.publishWatched(fileID: PutioFileID(rawValue: 0), isWatched: false)

    var received: [PutioWatchedChange] = []
    for await change in changes {
      if change.fileID.rawValue == 0 { break }
      received.append(change)
    }
    XCTAssertEqual(
      received,
      [PutioWatchedChange(fileID: PutioFileID(rawValue: 441), isWatched: true, isMark: true)])
    XCTAssertFalse(
      fixtures.capturedRequests().contains { $0.url?.path.hasSuffix("start-from/set") == true })
  }

  func testVideoDetailsListLengthAndEachSubtitleLanguageOnce() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let fileRoute = "GET /v2/files/441"
    let subtitlesRoute = "GET /v2/files/441/subtitles"
    fixtures.setFixture(
      #"{"file":{"id":441,"name":"Episode.mkv","file_type":"VIDEO","parent_id":440,"size":3,"created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z","start_from":1122,"video_metadata":{"duration":2989.4,"codec":"h264","width":1920,"height":1080}}}"#,
      for: fileRoute)
    fixtures.setFixture(
      """
      {"default":"en","subtitles":[
        {"key":"en","language":"English","language_code":"eng","name":"English.srt","source":"folder","url":"https://api.put.io/v2/files/441/subtitles/en"},
        {"key":"en2","language":"English","language_code":"eng","name":"English SDH.srt","source":"opensubtitles","url":"https://api.put.io/v2/files/441/subtitles/en2"},
        {"key":"tr","language":"","language_code":"","name":"Episode.tr.srt","source":"folder","url":"https://api.put.io/v2/files/441/subtitles/tr"},
        {"key":"en-mkv","language":"English","language_code":"eng","name":"English","source":"mkv","url":"https://api.put.io/v2/files/441/subtitles/en-mkv"}
      ]}
      """,
      for: subtitlesRoute)

    let details = try await runtime.videoDetails(fileID: PutioFileID(rawValue: 441))
    XCTAssertEqual(
      details,
      PutioVideoDetails(
        resumePositionSeconds: 1122, durationSeconds: 2989,
        subtitles: ["English", "Episode.tr.srt"], subtitleFileCount: 2))
    let locale = Locale(identifier: "en_US")
    XCTAssertEqual(
      PutioFileDetailText.subtitles(["English"], fileCount: 1, locale: locale), "English · 1 file")
    XCTAssertEqual(
      PutioFileDetailText.subtitles(["English", "Turkish"], fileCount: 2, locale: locale),
      "English, Turkish · 2 files")
    XCTAssertEqual(PutioFileDetailText.clock(seconds: 2989), "49:49")
    XCTAssertEqual(PutioFileDetailText.clock(seconds: 3723), "1:02:03")

    fixtures.setFixture(#"{"status":"ERROR"}"#, statusCode: 503, for: subtitlesRoute)
    let withoutSubtitles = try await runtime.videoDetails(fileID: PutioFileID(rawValue: 441))
    XCTAssertEqual(
      withoutSubtitles,
      PutioVideoDetails(resumePositionSeconds: 1122, durationSeconds: 2989, subtitles: nil))
  }

  func testVideoDetailsCarryAnHTTPSScreenshotOnly() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let fileRoute = "GET /v2/files/441"
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/441/subtitles")
    for (screenshot, expected) in [
      ("https://example.com/shot.jpg", URL(string: "https://example.com/shot.jpg")),
      ("http://example.com/shot.jpg", nil),
      ("", nil),
    ] {
      fixtures.setFixture(
        #"{"file":{"id":441,"name":"Episode.mkv","file_type":"VIDEO","parent_id":440,"size":3,"created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z","start_from":0,"screenshot":"\#(screenshot)"}}"#,
        for: fileRoute)
      let details = try await runtime.videoDetails(fileID: PutioFileID(rawValue: 441))
      XCTAssertEqual(details.screenshotURL, expected, screenshot)
    }
  }

  func testVideoScreenshotCarriesTheDownloadTokenForPutioHostsOnly() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let fileRoute = "GET /v2/files/441"
    for (screenshot, expected) in [
      (
        "https://put.io/screenshots/441.jpg",
        "https://put.io/screenshots/441.jpg?oauth_token=account-download-secret"
      ),
      (
        "https://cdn.put.io/s/441.jpg?w=1280&oauth_token=stale",
        "https://cdn.put.io/s/441.jpg?w=1280&oauth_token=account-download-secret"
      ),
      ("https://example.com/put.io/441.jpg", nil),
      ("https://evilput.io/441.jpg", nil),
      ("http://put.io/screenshots/441.jpg", nil),
      ("", nil),
    ] {
      fixtures.setFixture(
        #"{"file":{"id":441,"name":"Episode.mkv","file_type":"VIDEO","parent_id":440,"size":3,"created_at":"2026-10-13T10:00:00Z","updated_at":"2026-10-13T10:00:00Z","screenshot":"\#(screenshot)"}}"#,
        for: fileRoute)
      let url = try await runtime.videoScreenshotURL(fileID: PutioFileID(rawValue: 441))
      XCTAssertEqual(url?.absoluteString, expected, screenshot)
      XCTAssertFalse(url?.absoluteString.contains("stored-token") ?? false)
    }
  }

  func testSetFolderSortPostsTheServerKey() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"OK"}"#, for: Self.setSortRoute)

    try await runtime.setFolderSort(folderID: PutioFileID(rawValue: 42), sort: .sizeDescending)

    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(request.url?.path, "/v2/files/set-sort-by")
    let body = try XCTUnwrap(requestBodyData(for: request))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["file_id"] as? Int, 42)
    XCTAssertEqual(json["sort_by"] as? String, "SIZE_DESC")
  }

  func testSingleFileActionsRejectASuccessfulResponseThatIsNotOK() async {
    let (runtime, _) = await makeSignedInRuntime()
    for route in [Self.setSortRoute, Self.renameFileRoute, Self.deleteFilesRoute] {
      fixtures.setFixture(#"{"status":"ERROR"}"#, for: route)
    }
    let fileID = PutioFileID(rawValue: 91)

    await assertRuntimeError(.invalidResponse) {
      try await runtime.setFolderSort(folderID: fileID, sort: .sizeDescending)
    }
    await assertRuntimeError(.invalidResponse) {
      try await runtime.renameFile(fileID: fileID, name: "Season Two")
    }
    await assertRuntimeError(.invalidResponse) { try await runtime.deleteFile(fileID: fileID) }
  }

  func testListSendsTheRequestedParentID() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(Self.filesList(cursor: nil), for: Self.filesRoute)

    _ = try await runtime.listFiles(
      parentID: PutioFileID(rawValue: 42), perPage: PutioRuntime.folderPageSize)

    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    let components = try XCTUnwrap(
      request.url.flatMap {
        URLComponents(url: $0, resolvingAgainstBaseURL: false)
      }
    )
    XCTAssertEqual(
      components.queryItems?.first(where: { $0.name == "parent_id" })?.value,
      "42"
    )
    XCTAssertEqual(components.queryItems?.first(where: { $0.name == "total" })?.value, "1")
    XCTAssertEqual(components.queryItems?.first(where: { $0.name == "per_page" })?.value, "50")
  }

  func testListReportsTheServerTotalWhilePagesRemain() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(Self.filesList(cursor: "next-page"), for: Self.filesRoute)

    let contents = try await runtime.listFiles()

    XCTAssertEqual(contents.totalCount, 7)
    XCTAssertEqual(contents.itemCount, 7)
  }

  func testFileActionsUseSDKOwnedRoutesAndMapCreatedFolder() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "file": {
          "id": 91,
          "name": "Season 2",
          "file_type": "FOLDER",
          "parent_id": 7,
          "size": 0,
          "created_at": "2026-09-01T10:00:00Z",
          "updated_at": "2026-09-01T10:00:00Z"
        }
      }
      """,
      for: Self.createFolderRoute
    )
    fixtures.setFixture(#"{"status":"OK"}"#, for: Self.renameFileRoute)
    fixtures.setFixture(#"{"status":"OK"}"#, for: Self.deleteFilesRoute)

    let folder = try await runtime.createFolder(
      name: "Season 2",
      parentID: PutioFileID(rawValue: 7)
    )
    try await runtime.renameFile(fileID: folder.id, name: "Season Two")
    try await runtime.deleteFile(fileID: folder.id)

    XCTAssertEqual(folder.id, PutioFileID(rawValue: 91))
    XCTAssertEqual(folder.parentID, PutioFileID(rawValue: 7))
    XCTAssertEqual(folder.name, "Season 2")
    XCTAssertEqual(folder.kind, .folder)

    let actionRequests = fixtures.capturedRequests().suffix(3)
    XCTAssertEqual(
      actionRequests.compactMap { $0.url?.path },
      ["/v2/files/create-folder", "/v2/files/rename", "/v2/files/delete"]
    )
    let bodies = try actionRequests.map { request -> [String: Any] in
      let data = try XCTUnwrap(requestBodyData(for: request))
      return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    XCTAssertEqual(bodies[0]["name"] as? String, "Season 2")
    XCTAssertEqual(bodies[0]["parent_id"] as? Int, 7)
    XCTAssertEqual(bodies[1]["file_id"] as? Int, 91)
    XCTAssertEqual(bodies[1]["name"] as? String, "Season Two")
    XCTAssertEqual(bodies[2]["file_ids"] as? String, "91")
  }

  func testMoveFileUsesSingleItemSDKRequestAndAcceptsAnEmptyErrorList() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"status":"OK","errors":[]}"#,
      for: Self.moveFilesRoute
    )

    try await runtime.moveFile(
      fileID: PutioFileID(rawValue: 91),
      to: PutioFileID(rawValue: 7)
    )

    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.url?.path, "/v2/files/move")
    let body = try XCTUnwrap(requestBodyData(for: request))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["file_ids"] as? String, "91")
    XCTAssertEqual(json["parent_id"] as? Int, 7)
  }

  func testMoveFileMapsAReportedItemFailureWithoutExpiringTheSession() async {
    let cases: [(Int, PutioRuntimeError)] = [
      (403, .unknown),
      (404, .notFound),
      (408, .transient),
      (429, .rateLimited),
      (500, .transient),
    ]

    for (statusCode, expected) in cases {
      fixtures.reset()
      let (runtime, tokenStore) = await makeSignedInRuntime()
      fixtures.setFixture(
        """
        {
          "status": "OK",
          "errors": [
            {
              "error_type": "MOVE_FAILED",
              "id": 91,
              "name": "Season 2",
              "status_code": \(statusCode)
            }
          ]
        }
        """,
        for: Self.moveFilesRoute
      )

      await assertRuntimeError(expected) {
        try await runtime.moveFile(
          fileID: PutioFileID(rawValue: 91),
          to: PutioFileID(rawValue: 7)
        )
      }

      guard case .signedIn = runtime.session.state else {
        return XCTFail("a structured item failure must preserve the signed-in session")
      }
      XCTAssertEqual(try? tokenStore.read(), "stored-token")
    }
  }

  func testMoveFileReportsANameCollisionAsNameTaken() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "status": "OK",
        "errors": [
          {
            "error_type": "NAME_ALREADY_EXIST",
            "id": 91,
            "name": "Low Tide – Episode 1.en.srt",
            "status_code": 400
          }
        ]
      }
      """,
      for: Self.moveFilesRoute
    )
    let action = PutioFileAction.move(
      fileID: PutioFileID(rawValue: 91), name: "Low Tide – Episode 1.en.srt",
      sourceParentID: PutioFileID(rawValue: 3), destinationID: PutioFileID(rawValue: 7),
      destinationName: "Series")

    do {
      try await runtime.moveFile(fileID: PutioFileID(rawValue: 91), to: PutioFileID(rawValue: 7))
      XCTFail("a refused name must throw")
    } catch {
      XCTAssertEqual(PutioFileActionFailure(action: action, error: error)?.isNameTaken, true)
    }
    guard case .signedIn = runtime.session.state else {
      return XCTFail("a name collision must preserve the signed-in session")
    }
    XCTAssertEqual(
      PutioFileActionFailure(action: action, error: PutioRuntimeError.unknown)?.isNameTaken, false)
  }

  func testMoveFileRejectsContradictoryOrMismatchedStructuredResponses() async {
    let (runtime, _) = await makeSignedInRuntime()
    let responses = [
      #"{"status":"ERROR","errors":[]}"#,
      """
      {
        "status": "OK",
        "errors": [
          {
            "error_type": "MOVE_FAILED",
            "id": 92,
            "status_code": 404
          }
        ]
      }
      """,
    ]

    for response in responses {
      fixtures.setFixture(response, for: Self.moveFilesRoute)
      await assertRuntimeError(.invalidResponse) {
        try await runtime.moveFile(
          fileID: PutioFileID(rawValue: 91),
          to: PutioFileID(rawValue: 7)
        )
      }
    }
  }

  func testListFoldersRequestsOnlyFoldersAndHidesTheSharedRoot() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "cursor": "folders-next",
        "parent": {
          "id": 0, "name": "Your Files", "file_type": "FOLDER", "parent_id": 0, "size": 0,
          "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
        },
        "files": [
          {
            "id": 21, "name": "Movies", "file_type": "FOLDER", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          },
          {
            "id": 22, "name": "items shared with you", "file_type": "FOLDER",
            "folder_type": "SHARED_ROOT", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          }
        ]
      }
      """,
      for: Self.filesRoute
    )

    let contents = try await runtime.listFolders(parentID: PutioFileID(rawValue: 42))

    XCTAssertEqual(contents.items.map(\.id), [PutioFileID(rawValue: 21)])
    XCTAssertEqual(contents.nextCursor, "folders-next")
    let request = try XCTUnwrap(fixtures.capturedRequests().last)
    let query = try XCTUnwrap(
      request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems)
    XCTAssertEqual(query.first(where: { $0.name == "file_type" })?.value, "FOLDER")
    XCTAssertEqual(query.first(where: { $0.name == "parent_id" })?.value, "42")
  }

  func testListFilesMarksTheSharedRootAsShared() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "parent": {
          "id": 0, "name": "Your Files", "file_type": "FOLDER", "parent_id": 0, "size": 0,
          "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
        },
        "cursor": "",
        "files": [
          {
            "id": 21, "name": "Movies", "file_type": "FOLDER", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          },
          {
            "id": 22, "name": "items shared with you", "file_type": "FOLDER",
            "folder_type": "SHARED_ROOT", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          }
        ]
      }
      """,
      for: Self.filesRoute
    )

    let contents = try await runtime.listFiles()

    XCTAssertEqual(contents.items.map(\.isShared), [false, true])
  }

  func testFolderContinuationStillHidesTheSharedRoot() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "cursor": "",
        "files": [
          {
            "id": 23, "name": "Shows", "file_type": "FOLDER", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          },
          {
            "id": 22, "name": "items shared with you", "file_type": "FOLDER",
            "folder_type": "SHARED_ROOT", "parent_id": 0, "size": 0,
            "created_at": "2026-08-01T10:00:00Z", "updated_at": "2026-08-01T10:00:00Z"
          }
        ]
      }
      """,
      for: Self.filesContinueRoute
    )

    let page = try await runtime.continueFolders(cursor: "folders-next")

    XCTAssertEqual(page.items.map(\.id), [PutioFileID(rawValue: 23)])
    XCTAssertNil(page.nextCursor)
  }

  func testMoveFilesSendsOneBatchAndMapsEachReportedFailure() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      """
      {
        "status": "OK",
        "errors": [
          { "error_type": "MOVE_FAILED", "id": 92, "status_code": 404 },
          { "error_type": "MOVE_FAILED", "id": 93, "status_code": 429 }
        ]
      }
      """,
      for: Self.moveFilesRoute
    )

    let failures = try await runtime.moveFiles(
      fileIDs: [91, 92, 93].map(PutioFileID.init(rawValue:)),
      to: PutioFileID(rawValue: 7)
    )

    XCTAssertEqual(
      failures,
      [PutioFileID(rawValue: 92): .notFound, PutioFileID(rawValue: 93): .rateLimited])
    let moveRequests = fixtures.capturedRequests().filter { $0.url?.path == "/v2/files/move" }
    XCTAssertEqual(moveRequests.count, 1)
    let body = try XCTUnwrap(requestBodyData(for: try XCTUnwrap(moveRequests.first)))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["file_ids"] as? String, "91,92,93")
    XCTAssertEqual(json["parent_id"] as? Int, 7)

    fixtures.setFixture(
      #"{"status":"OK","errors":[{"error_type":"MOVE_FAILED","id":99,"status_code":404}]}"#,
      for: Self.moveFilesRoute)
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.moveFiles(
        fileIDs: [PutioFileID(rawValue: 91)], to: PutioFileID(rawValue: 7))
    }
  }

  func testDeleteRejectsChangedPreferencesAndRetriesOnlyTheConfirmedMode() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    let first = BrowserTestFixtures.item(id: 91)
    let second = BrowserTestFixtures.item(id: 92)
    let items = [first, second]
    let contents = BrowserTestFixtures.contents(items: items)
    let actions = PutioFileActions(runtime: runtime)
    let folder = PutioFolderModel(
      folderID: .root, load: { _ in contents }, actions: actions, initialContents: contents)
    let preview = PutioFileItemActionModel(
      actions: actions, refreshRequests: PutioFolderRefreshRequests())

    func refreshTrash(_ enabled: Bool) async {
      fixtures.setFixture(
        Self.accountInfo.replacingOccurrences(
          of: "\"trash_enabled\": true", with: "\"trash_enabled\": \(enabled)"),
        for: "GET /v2/account/info")
      let refreshed = await runtime.refreshAccount()
      XCTAssertTrue(refreshed)
      XCTAssertEqual(runtime.session.state.account?.trashEnabled, enabled)
    }

    for intent in [PutioDeletionIntent.trash, .permanent] {
      await refreshTrash(intent.permanently)
      let before = fixtures.capturedRequests().count
      await folder.delete(first, intent: intent)
      await folder.delete(items, intent: intent)
      await preview.delete(second, intent: intent)
      XCTAssertEqual(fixtures.capturedRequests().count, before)

      await refreshTrash(!intent.permanently)
      fixtures.setFixture(#"{"status":"ERROR"}"#, statusCode: 503, for: Self.deleteFilesRoute)
      await folder.delete(items, intent: intent)
      let outcome = try XCTUnwrap(folder.bulkOutcome)
      XCTAssertEqual(outcome.action, .delete(intent))
      XCTAssertEqual(outcome.failures.map(\.item.id), items.map(\.id))
      folder.clearBulkOutcome()
      await refreshTrash(intent.permanently)
      let blocked = await folder.prepareBulkRetry(outcome)
      XCTAssertEqual(blocked, .failed)
      XCTAssertEqual(folder.bulkOutcome, outcome)

      await refreshTrash(!intent.permanently)
      fixtures.setFixture(#"{"status":"OK"}"#, for: Self.deleteFilesRoute)
      guard case .ready(let remaining) = await folder.prepareBulkRetry(outcome),
        case .delete(let retryIntent) = outcome.action
      else { return XCTFail("Expected retry after restoring the setting") }
      await folder.delete(remaining, intent: retryIntent)
      XCTAssertEqual(folder.bulkOutcome?.succeeded, items)
      await preview.delete(second, intent: intent)
    }

    let requests = fixtures.capturedRequests().filter { $0.url?.path == "/v2/files/delete" }
    XCTAssertEqual(
      requests.map { request in
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?
          .first { $0.name == "skip_trash" }?.value
      }, ["0", "0", "0", "1", "1", "1"])
  }

  func testDeleteFilesSendsOneBatch() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"OK"}"#, for: Self.deleteFilesRoute)

    try await runtime.deleteFiles(fileIDs: [91, 92].map(PutioFileID.init(rawValue:)))

    let deleteRequests = fixtures.capturedRequests().filter { $0.url?.path == "/v2/files/delete" }
    XCTAssertEqual(deleteRequests.count, 1)
    let body = try XCTUnwrap(requestBodyData(for: try XCTUnwrap(deleteRequests.first)))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["file_ids"] as? String, "91,92")

    // A 2xx envelope that reports failure must not read as a deleted batch.
    fixtures.setFixture(#"{"status":"ERROR"}"#, for: Self.deleteFilesRoute)
    await assertRuntimeError(.invalidResponse) {
      try await runtime.deleteFiles(fileIDs: [PutioFileID(rawValue: 91)])
    }
  }

  func testDeleteSkipsTrashOnlyWhenPermanentAndReportsTheTrashLimit() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"OK"}"#, for: Self.deleteFilesRoute)

    try await runtime.deleteFile(fileID: PutioFileID(rawValue: 91))
    try await runtime.deleteFile(fileID: PutioFileID(rawValue: 92), permanently: true)

    let skipTrash = fixtures.capturedRequests()
      .filter { $0.url?.path == "/v2/files/delete" }
      .map { request in
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?
          .first { $0.name == "skip_trash" }?.value
      }
    XCTAssertEqual(skipTrash, ["0", "1"])

    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"FileDeleteChildrenLimitError","status_code":400}"#,
      statusCode: 400, for: Self.deleteFilesRoute)
    do {
      try await runtime.deleteFile(fileID: PutioFileID(rawValue: 93))
      XCTFail("a refused Trash move read as deleted")
    } catch {
      XCTAssertTrue(error is PutioTrashChildrenLimit, "unexpected error \(error)")
    }
  }

  func testMoveFileAuthenticationFailureUsesTheSharedSessionBoundary() async {
    let (runtime, tokenStore) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"status":"ERROR","error_type":"invalid_grant"}"#,
      statusCode: 401,
      for: Self.moveFilesRoute
    )

    await assertRuntimeError(.sessionExpired) {
      try await runtime.moveFile(
        fileID: PutioFileID(rawValue: 91),
        to: PutioFileID(rawValue: 7)
      )
    }

    XCTAssertEqual(runtime.session.state, .signedOut(.sessionExpired))
    XCTAssertNil(try? tokenStore.read())
  }

  func testFileLookupsAskForNoSignedStreamURLs() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"file":{"id":443,"parent_id":7,"name":"Movie.mkv","file_type":"VIDEO","size":10,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}}"#,
      for: "GET /v2/files/443")

    _ = try await runtime.getFile(fileID: PutioFileID(rawValue: 443))
    _ = try await runtime.resolveFileDownloadSource(fileID: PutioFileID(rawValue: 443))

    let lookups = fixtures.capturedRequests().filter { $0.url?.path == "/v2/files/443" }
    XCTAssertEqual(lookups.count, 2)
    for request in lookups {
      let url = try XCTUnwrap(request.url)
      let names = Set(
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
      XCTAssertTrue(
        names.isDisjoint(with: ["stream_url", "mp4_stream_url", "mp4_size"]),
        "\(url.query ?? "") asks the API to sign URLs nothing reads")
    }
  }

  func testFileDownloadSourceCarriesTheTokenedURLAndRedactsIt() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"file":{"id":440,"parent_id":7,"name":"Poster.png","file_type":"IMAGE","size":10,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}}"#,
      for: "GET /v2/files/440")

    let source = try await runtime.resolveFileDownloadSource(fileID: PutioFileID(rawValue: 440))

    XCTAssertEqual(source.id, PutioFileID(rawValue: 440))
    XCTAssertEqual(source.kind, .image)
    XCTAssertEqual(source.name, "Poster.png")
    XCTAssertEqual(source.url.path, "/v2/files/440/download")
    XCTAssertEqual(source.url.query, "oauth_token=account-download-secret")
    XCTAssertFalse(String(describing: source).contains("stored-token"))
    XCTAssertFalse(String(reflecting: source).contains("stored-token"))
  }

  func testFileDownloadSourceRejectsFoldersAndMismatchedIDs() async {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"file":{"id":441,"parent_id":0,"name":"Folder","file_type":"FOLDER","size":0,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}}"#,
      for: "GET /v2/files/441")
    fixtures.setFixture(
      #"{"file":{"id":9,"parent_id":0,"name":"Other.png","file_type":"IMAGE","size":1,"created_at":"2026-08-28T10:00:00Z","updated_at":"2026-08-29T10:00:00Z"}}"#,
      for: "GET /v2/files/442")

    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.resolveFileDownloadSource(fileID: PutioFileID(rawValue: 441))
    }
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.resolveFileDownloadSource(fileID: PutioFileID(rawValue: 442))
    }
    await assertRuntimeError(.invalidResponse) {
      _ = try await runtime.resolveFileDownloadSource(fileID: .root)
    }
  }

  func testCopySharedFileClonesIntoTheParentAndReadsTheCopyStatus() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"status":"OK","id":77}"#, for: "POST /v2/sharing/clone")
    fixtures.setFixture(
      #"{"status":"OK","shared_file_clone_status":"PROCESSING"}"#, for: "GET /v2/sharing/clone/77")

    let copyID = try await runtime.copySharedFile(
      fileID: PutioFileID(rawValue: 91), to: PutioFileID(rawValue: 7))
    XCTAssertEqual(copyID, 77)
    let progress = try await runtime.sharedFileCopyProgress(copyID: copyID)
    XCTAssertEqual(progress, .running)

    let request = try XCTUnwrap(
      fixtures.capturedRequests().first { $0.url?.path == "/v2/sharing/clone" })
    let body = try XCTUnwrap(requestBodyData(for: request))
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(json["file_ids"] as? String, "91")
    XCTAssertEqual(json["parent_id"] as? Int, 7)

    fixtures.setFixture(
      #"{"status":"OK","shared_file_clone_status":"DONE"}"#, for: "GET /v2/sharing/clone/77")
    let accountReadsBeforeDone = fixtures.capturedRequests()
      .filter { $0.url?.path == "/v2/account/info" }.count
    let done = try await runtime.sharedFileCopyProgress(copyID: 77)
    XCTAssertEqual(done, .done)
    XCTAssertEqual(
      fixtures.capturedRequests().filter { $0.url?.path == "/v2/account/info" }.count,
      accountReadsBeforeDone + 1, "a finished copy left storage unreconciled")
    fixtures.setFixture(
      #"{"status":"OK","shared_file_clone_status":"ERROR","error_msg":"Disk full"}"#,
      for: "GET /v2/sharing/clone/77")
    let failed = try await runtime.sharedFileCopyProgress(copyID: 77)
    XCTAssertEqual(failed, .failed)
  }

  func testCopySharedFileNamesEachRefusalWithoutExpiringTheSession() async {
    let cases: [(String, Int, PutioSharedFileCopyRefusal)] = [
      ("SharedFileCloneConcurrentLimit", 400, .concurrentLimit),
      ("SharedFileCloneTooManyFiles", 400, .tooManyFiles),
      ("SharedFileCloneTooManyChildren", 400, .tooManyFiles),
      ("SOMETHING_ELSE", 400, .rejected),
      ("SOMETHING_ELSE", 403, .rejected),
    ]
    for (type, statusCode, expected) in cases {
      fixtures.reset()
      let (runtime, _) = await makeSignedInRuntime()
      fixtures.setFixture(
        #"{"status":"ERROR","error_type":"\#(type)","status_code":\#(statusCode)}"#,
        statusCode: statusCode, for: "POST /v2/sharing/clone")
      do {
        _ = try await runtime.copySharedFile(
          fileID: PutioFileID(rawValue: 91), to: PutioFileID(rawValue: 7))
        XCTFail("a refused copy read as started")
      } catch {
        XCTAssertEqual(error as? PutioSharedFileCopyRefusal, expected, type)
      }
      guard case .signedIn = runtime.session.state else {
        return XCTFail("a refused copy must keep the session")
      }
    }
  }

  func testCopySharedFileExpiresTheSessionOnlyWhenPutioRejectsTheToken() async {
    for (statusCode, type) in [
      (403, "invalid_token"), (403, "invalid_grant"), (401, "SOMETHING_ELSE"),
    ] {
      fixtures.reset()
      let (runtime, tokenStore) = await makeSignedInRuntime()
      fixtures.setFixture(
        #"{"status":"ERROR","error_type":"\#(type)","status_code":\#(statusCode)}"#,
        statusCode: statusCode, for: "POST /v2/sharing/clone")
      await assertRuntimeError(.sessionExpired) {
        _ = try await runtime.copySharedFile(
          fileID: PutioFileID(rawValue: 91), to: PutioFileID(rawValue: 7))
      }
      XCTAssertEqual(runtime.session.state, .signedOut(.sessionExpired), "\(statusCode) \(type)")
      XCTAssertNil(try? tokenStore.read())
    }
  }
}
