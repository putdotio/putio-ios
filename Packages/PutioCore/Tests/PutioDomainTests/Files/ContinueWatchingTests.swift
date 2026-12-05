import XCTest

@testable import PutioDomain

@MainActor
final class ContinueWatchingTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suiteName = ""
  private var now = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    try await super.setUp()
    suiteName = "ContinueWatchingTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suiteName)
    try await super.tearDown()
  }

  private func makeModel(accountID: Int = 7) -> PutioContinueWatchingModel {
    PutioContinueWatchingModel(
      store: PutioContinueWatchingStore(defaults: defaults, accountID: accountID),
      clock: { [unowned self] in now })
  }

  private func play(
    _ model: PutioContinueWatchingModel, _ id: Int, name: String = "Northbound.mkv",
    duration: Double = 1_000, at seconds: Int
  ) {
    model.opened(
      fileID: PutioFileID(rawValue: id), parentID: .root, name: name, durationSeconds: duration)
    model.positionSaved(fileID: PutioFileID(rawValue: id), seconds: seconds)
  }

  func testAFedReportListsTheVideoOnlyOnceTheReportSucceeds() async throws {
    let model = makeModel()
    let id = PutioFileID(rawValue: 412)
    model.opened(fileID: id, parentID: .root, name: "Northbound.mkv", durationSeconds: 1_000)
    let failing = model.feeding { _, _ in throw URLError(.notConnectedToInternet) }
    try? await failing(id, 300)
    XCTAssertTrue(model.entries.isEmpty, "an unsaved position is not listed")

    var reported: [Int] = []
    let report = model.feeding { _, seconds in reported.append(seconds) }
    try await report(id, 300)
    XCTAssertEqual(reported, [300])
    XCTAssertEqual(model.entries.map(\.positionSeconds), [300])
    XCTAssertEqual(PutioHomeCopy.timeLeft(model.entries[0]), "11:40 left")
  }

  func testInProgressRunsFromFiveSecondsToTheAccountThreshold() async {
    let model = makeModel()
    for (id, seconds) in [(1, 4), (2, 5), (3, 899), (4, 900)] { play(model, id, at: seconds) }
    XCTAssertEqual(model.entries.map(\.fileID.rawValue).sorted(), [2, 3])

    model.setRule(PutioPlayedRule(thresholdPercent: 80))
    XCTAssertEqual(model.entries.map(\.fileID.rawValue), [2], "a stricter threshold drops 899")
  }

  func testTimeLeftReadsAsMinutesUnderAnHourAndHoursFromOne() async {
    let short = PutioContinueWatchingEntry(
      fileID: PutioFileID(rawValue: 1), parentID: .root, name: "a", positionSeconds: 1_260,
      durationSeconds: 3_127, watchedAt: now)
    XCTAssertEqual(short.remainingClock, "31:07")
    let long = PutioContinueWatchingEntry(
      fileID: PutioFileID(rawValue: 1), parentID: .root, name: "a", positionSeconds: 60,
      durationSeconds: 4_480, watchedAt: now)
    XCTAssertEqual(long.remainingClock, "1:13:40")
    XCTAssertEqual(long.fraction, 60.0 / 4_480, accuracy: 0.0001)
  }

  func testAVideoPlayedToTheMiddleIsListedNewestFirstAndPersists() async {
    let model = makeModel()
    play(model, 1, name: "First.mkv", at: 300)
    now = now.addingTimeInterval(10)
    play(model, 2, name: "Second.mkv", at: 400)

    XCTAssertEqual(model.entries.map(\.name), ["Second.mkv", "First.mkv"])
    XCTAssertEqual(makeModel().entries.map(\.name), ["Second.mkv", "First.mkv"])
    XCTAssertEqual(makeModel(accountID: 8).entries, [])
  }

  func testAPositionWithoutAKnownLengthListsNothing() async {
    let model = makeModel()
    model.positionSaved(fileID: PutioFileID(rawValue: 1), seconds: 300)
    XCTAssertEqual(model.entries, [])
  }

  func testAFinishedOrResetVideoLeaves() async {
    let model = makeModel()
    play(model, 1, at: 300)
    play(model, 2, at: 300)
    model.positionSaved(fileID: PutioFileID(rawValue: 1), seconds: 960)
    model.positionSaved(fileID: PutioFileID(rawValue: 2), seconds: 0)
    XCTAssertEqual(model.entries, [])
    XCTAssertEqual(makeModel().entries, [])
  }

  func testAVideoPlayedPastTheThresholdIsNeverListed() async {
    let model = makeModel()
    play(model, 1, at: 901)
    XCTAssertEqual(model.entries, [])
  }

  func testRemovedStaysRemovedUntilPlayedAgain() async {
    let model = makeModel()
    play(model, 1, at: 300)
    model.remove(PutioFileID(rawValue: 1))
    model.positionSaved(fileID: PutioFileID(rawValue: 1), seconds: 320)
    XCTAssertEqual(model.entries, [])

    play(model, 1, at: 340)
    XCTAssertEqual(model.entries.map(\.positionSeconds), [340])
  }

  func testTheListKeepsTheTenNewest() async {
    let model = makeModel()
    for id in 1...12 {
      now = now.addingTimeInterval(1)
      play(model, id, name: "\(id).mkv", at: 100)
    }
    XCTAssertEqual(model.entries.count, PutioContinueWatchingModel.limit)
    XCTAssertEqual(model.entries.first?.name, "12.mkv")
    XCTAssertEqual(model.entries.last?.name, "3.mkv")
  }

  func testReconcileDropsGoneAndFinishedFilesMovesPositionsAndKeepsOnFailure() async {
    let model = makeModel()
    for id in 1...5 { play(model, id, name: "\(id).mkv", at: 300) }
    let positions = [1: 500, 3: 1, 4: 0]
    var marked: [Int] = []

    await model.reconcile(
      loadFile: { id in
        switch id.rawValue {
        case 2: throw PutioRuntimeError.notFound
        case 5: throw PutioRuntimeError.transient
        default:
          return BrowserTestFixtures.item(
            id: id.rawValue, parentID: 9, name: "Renamed \(id.rawValue).mkv",
            resumePositionSeconds: positions[id.rawValue] ?? 0)
        }
      },
      markPlayed: { marked.append($0.rawValue) })

    XCTAssertEqual(model.entries.map(\.fileID.rawValue).sorted(), [1, 5])
    XCTAssertEqual(marked, [], "played, missing and unstarted files only leave")
    let first = model.entries.first { $0.fileID.rawValue == 1 }
    XCTAssertEqual(first?.positionSeconds, 500)
    XCTAssertEqual(first?.name, "Renamed 1.mkv")
    XCTAssertEqual(first?.parentID, PutioFileID(rawValue: 9))
  }

  func testReconcileKeepsAPositionTheDeviceOwns() async {
    let model = makeModel()
    play(model, 1, at: 300)

    await model.reconcile(
      loadFile: { id in
        BrowserTestFixtures.item(id: id.rawValue, parentID: 0, name: "Northbound.mkv")
      },
      markPlayed: { _ in XCTFail("the device owns the position") },
      keepsLocalPosition: { _ in true })

    XCTAssertEqual(model.entries.map(\.positionSeconds), [300])
  }

  func testReconcileMarksAServerPositionPastTheThresholdPlayed() async {
    let model = makeModel()
    play(model, 1, at: 300)
    var marked: [Int] = []
    let load: @MainActor (PutioFileID) async throws -> PutioFileItem = { id in
      BrowserTestFixtures.item(id: id.rawValue, resumePositionSeconds: 950)
    }

    await model.reconcileIfDue(loadFile: load, markPlayed: { marked.append($0.rawValue) })
    XCTAssertEqual(marked, [1])
    XCTAssertEqual(model.entries, [])

    play(model, 1, at: 300)
    now = now.addingTimeInterval(14 * 60)
    await model.reconcileIfDue(loadFile: load, markPlayed: { marked.append($0.rawValue) })
    XCTAssertEqual(marked, [1], "at most every 15 minutes")
    now = now.addingTimeInterval(60)
    await model.reconcileIfDue(loadFile: load, markPlayed: { marked.append($0.rawValue) })
    XCTAssertEqual(marked, [1, 1])
  }

  func testAFailedPlayedMarkKeepsTheEntryForTheNextReconcile() async {
    let model = makeModel()
    play(model, 1, at: 300)
    let load: @MainActor (PutioFileID) async throws -> PutioFileItem = { id in
      BrowserTestFixtures.item(id: id.rawValue, resumePositionSeconds: 950)
    }

    await model.reconcile(loadFile: load, markPlayed: { _ in throw PutioRuntimeError.transient })
    XCTAssertEqual(model.entries.map(\.fileID.rawValue), [1])

    var marked: [Int] = []
    await model.reconcile(loadFile: load, markPlayed: { marked.append($0.rawValue) })
    XCTAssertEqual(marked, [1])
    XCTAssertEqual(model.entries, [])
  }

  func testASaveDuringThePlayedMarkKeepsTheNewerEntry() async {
    let model = makeModel()
    play(model, 1, at: 300)

    await model.reconcile(
      loadFile: { id in BrowserTestFixtures.item(id: id.rawValue, resumePositionSeconds: 950) },
      markPlayed: { model.positionSaved(fileID: $0, seconds: 310) })

    XCTAssertEqual(model.entries.map(\.positionSeconds), [310])
    model.positionSaved(fileID: PutioFileID(rawValue: 1), seconds: 320)
    XCTAssertEqual(model.entries.map(\.positionSeconds), [320])
  }

  func testAMarkedFileLeavesAtOnceAndASavedPositionStays() async {
    let model = makeModel()
    play(model, 1, at: 300)
    play(model, 2, at: 300)
    let (changes, continuation) = AsyncStream.makeStream(of: PutioWatchedChange.self)
    continuation.yield(PutioWatchedChange(fileID: PutioFileID(rawValue: 1), isWatched: false))
    continuation.yield(
      PutioWatchedChange(fileID: PutioFileID(rawValue: 2), isWatched: false, isMark: true))
    continuation.finish()

    await model.follow(changes)

    XCTAssertEqual(model.entries.map(\.fileID.rawValue), [1])
    model.positionSaved(fileID: PutioFileID(rawValue: 2), seconds: 320)
    XCTAssertEqual(
      model.entries.map(\.fileID.rawValue), [2, 1], "playing on after the mark lists it again")
  }

  func testAudioIsListedAndResumesAsAudio() async {
    let model = makeModel()
    model.opened(
      fileID: PutioFileID(rawValue: 1), kind: .audio, parentID: .root, name: "Talk.mp3",
      durationSeconds: 1_000)
    model.positionSaved(fileID: PutioFileID(rawValue: 1), seconds: 300)
    XCTAssertEqual(makeModel().entries.map(\.kind), [.audio])
  }

  func testADamagedDocumentReadsAsEmpty() async {
    defaults.set(Data("not json".utf8), forKey: "putio.files.continue-watching.7")
    XCTAssertEqual(makeModel().entries, [])
  }

  func testClearForgetsOnlyThatAccount() async {
    play(makeModel(accountID: 7), 1, at: 300)
    play(makeModel(accountID: 8), 1, at: 300)
    PutioContinueWatchingStore.clear(defaults: defaults, accountID: 7)
    XCTAssertEqual(makeModel(accountID: 7).entries, [])
    XCTAssertEqual(makeModel(accountID: 8).entries.count, 1)
  }
}
