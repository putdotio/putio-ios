import XCTest

@testable import PutioCore

#if os(macOS)
  import AppKit
#endif

final class ComponentKitTests: XCTestCase {
  func testHarnessScenarioParsing() {
    XCTAssertEqual(HarnessScenario.parse(arguments: []), .signedOut)
    XCTAssertEqual(
      HarnessScenario.parse(arguments: ["--putio-harness-scenario"]), .signedOut)
    XCTAssertEqual(
      HarnessScenario.parse(arguments: ["--putio-harness-scenario", "unknown"]), .signedOut)
    XCTAssertEqual(
      HarnessScenario.parse(arguments: ["--putio-harness-scenario", "exercised"]), .exercised)
    XCTAssertEqual(
      HarnessScenario.parse(arguments: ["app", "--putio-harness-scenario", "gallery"]), .gallery)
    XCTAssertEqual(
      HarnessScenario.parse(arguments: [
        "app", "--putio-harness-scenario", "files-browser",
      ]),
      .filesBrowser
    )
    XCTAssertTrue(
      SignedOutPresentation.isHarnessExercise(arguments: [
        "--putio-harness-scenario", "exercised",
      ])
    )
  }

  func testSizeTextFormatsWithExplicitLocale() {
    XCTAssertEqual(
      PutioFileRowModel.sizeText(bytes: 4_682_500_000, locale: Locale(identifier: "en_US")),
      "4.7 GB"
    )
    XCTAssertEqual(
      PutioFileRowModel.sizeText(bytes: 1024, locale: Locale(identifier: "en_US")),
      "1 kB"
    )
    let english = Locale(identifier: "en_US")
    XCTAssertEqual(PutioFileRowModel.sizeText(bytes: 8_910_000_000, locale: english), "8.9 GB")
    XCTAssertEqual(PutioFileRowModel.sizeText(bytes: 14_170_000_000, locale: english), "14.2 GB")
    XCTAssertEqual(PutioFileRowModel.sizeText(bytes: 999_960_000, locale: english), "1 GB")
    XCTAssertEqual(PutioFileRowModel.sizeText(bytes: 1_140_000_000_000, locale: english), "1.1 TB")
    for locale in ["en_US", "fr_FR"] {
      XCTAssertEqual(
        PutioFileRowModel.sizeText(bytes: 0, locale: Locale(identifier: locale)), "0 B")
    }
  }

  func testStorageUsageReadsAsUsedOfTotalWithAClampedFraction() {
    let english = Locale(identifier: "en_US")
    let storage = PutioAccountSnapshot.Storage(
      availableBytes: 750_000_000_000, totalBytes: 1_000_000_000_000, usedBytes: 250_000_000_000)
    XCTAssertEqual(storage.usageSummary(locale: english), "250 GB of 1 TB used")
    XCTAssertEqual(storage.usedFraction, 0.25)
    let overQuota = PutioAccountSnapshot.Storage(
      availableBytes: 0, totalBytes: 100, usedBytes: 150)
    XCTAssertEqual(overQuota.usedFraction, 1)
    let noQuota = PutioAccountSnapshot.Storage(availableBytes: 0, totalBytes: 0, usedBytes: 0)
    XCTAssertEqual(noQuota.usedFraction, 0)
  }

  func testStorageSizesShowAtMostOneDecimal() {
    let storage = PutioAccountSnapshot.Storage(
      availableBytes: 1_069_380_000_000, totalBytes: 1_100_000_000_000, usedBytes: 30_620_000_000)
    XCTAssertEqual(
      storage.capacitySummary(locale: Locale(identifier: "en_US")), "30.6 GB of 1.1 TB")
    let almostOneTerabyte = PutioAccountSnapshot.Storage(
      availableBytes: 40_000_000, totalBytes: 1_000_000_000_000, usedBytes: 999_960_000_000)
    XCTAssertEqual(
      almostOneTerabyte.capacitySummary(locale: Locale(identifier: "en_US")), "1 TB of 1 TB")
  }

  func testStorageIsFullWhenNothingIsLeftAndReadsWithoutUsed() {
    let english = Locale(identifier: "en_US")
    let free = PutioAccountSnapshot.Storage(
      availableBytes: 750_000_000_000, totalBytes: 1_000_000_000_000, usedBytes: 250_000_000_000)
    XCTAssertFalse(free.isFull)
    XCTAssertEqual(free.statusSummary(locale: english), "250 GB of 1 TB used")
    let noneAvailable = PutioAccountSnapshot.Storage(
      availableBytes: 0, totalBytes: 1_000_000_000_000, usedBytes: 990_000_000_000)
    XCTAssertTrue(noneAvailable.isFull)
    let usedUp = PutioAccountSnapshot.Storage(
      availableBytes: 10, totalBytes: 1_000_000_000_000, usedBytes: 1_000_000_000_000)
    XCTAssertTrue(usedUp.isFull)
    XCTAssertEqual(usedUp.statusSummary(locale: english), "1 TB of 1 TB")
    let noQuota = PutioAccountSnapshot.Storage(availableBytes: 0, totalBytes: 0, usedBytes: 0)
    XCTAssertFalse(noQuota.isFull)
  }

  #if !os(tvOS)
    func testButtonSizesMapToNativeControlSizes() {
      XCTAssertEqual(PutioButtonSize.regular.controlSize, .large)
      XCTAssertEqual(PutioButtonSize.medium.controlSize, .regular)
      XCTAssertEqual(PutioButtonSize.small.controlSize, .small)
      XCTAssertEqual(PutioButtonSize.extraSmall.controlSize, .mini)
    }
  #endif

  func testFileRowIconsCoverEveryKind() {
    let icons = Set(
      PutioFileRowModel.Kind.allCases.map { kind in
        PutioFileRowModel(name: "fixture", kind: kind).icon
      })
    XCTAssertEqual(icons.count, PutioFileRowModel.Kind.allCases.count)
  }

  func testPendingSettingShowsTheNewValueWhileSavingAndThePreviousOneAfter() {
    var pending = PutioPendingSetting<Bool>()
    XCTAssertFalse(pending.begin(false, over: false))
    XCTAssertTrue(pending.begin(true, over: false))
    XCTAssertTrue(pending.isSaving)
    XCTAssertTrue(pending.shown(over: false))
    XCTAssertFalse(pending.begin(false, over: false))
    pending.end()
    XCTAssertFalse(pending.isSaving)
    XCTAssertFalse(pending.shown(over: false))
  }

  func testGalleryFixturesCoverEveryVariantAxis() {
    XCTAssertEqual(
      Set(GalleryFixtures.fileRows.map(\.kind)).count,
      PutioFileRowModel.Kind.allCases.count
    )
    XCTAssertTrue(GalleryFixtures.toasts.contains { $0.action != nil })
    XCTAssertTrue(GalleryFixtures.toasts.contains { $0.action == nil })
    let marks = GalleryFixtures.fileRows.compactMap(\.playbackMark)
    XCTAssertEqual(Set(marks.map(\.isPlayed)), [true, false])
    XCTAssertEqual(Set(marks.map(\.icon)), [.eye, .headphones])
  }

  #if os(macOS)
    func testComponentColorsResolveDuringDirectSwiftPackageTests() throws {
      let color = try XCTUnwrap(
        NSColor(PutioTheme.Components.Button.secondaryBackground).usingColorSpace(.sRGB)
      )
      XCTAssertEqual(color.redComponent, 0.136, accuracy: 0.000_001)

      let scrim = try XCTUnwrap(
        NSColor(PutioTheme.Components.Sheet.scrim).usingColorSpace(.sRGB)
      )
      XCTAssertEqual(scrim.alphaComponent, 0.565, accuracy: 0.000_001)
    }
  #endif
}
