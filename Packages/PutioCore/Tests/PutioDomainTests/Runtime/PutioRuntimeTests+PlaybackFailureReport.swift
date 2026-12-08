import Foundation
import XCTest

@testable import PutioDomain

/// Expected tags come from the "Playback failure reports" contract, schema 2.
extension PutioRuntimeTests {
  private static let reportRoute = "GET /v2/files/411"
  private static let reportFileID = PutioFileID(rawValue: 411)

  private static func reportFile(
    mp4Available: Bool, videoFields: String = "", lastAudioFields: String = ""
  ) -> String {
    """
    {"file": {"id": 411, "name": "Movie.mkv", "file_type": "VIDEO", "parent_id": 0,
    "need_convert": false, "is_mp4_available": \(mp4Available), "start_from": 0,
    "media_info": {"mime_type": "video/x-matroska", "format": {"name": "matroska,webm"},
    "streams": [
    {"codec_type": "audio", "codec_name": "eac3", "channels": 6},
    {"codec_type": "video", "codec_name": "hevc", "profile": "Main 10", "level": 153,
     "width": 3840, "height": 2160\(videoFields)},
    {"codec_type": "audio", "codec_name": "dts", "channels": 8\(lastAudioFields)}],
    "playback_issues": []}}}
    """
  }

  private func directPlayModel(_ runtime: PutioRuntime) -> PutioVideoPlaybackModel {
    PutioVideoPlaybackModel(
      fileID: Self.reportFileID,
      resolveConverted: {
        try await runtime.resolveVideoPlayback(
          fileID: $0, method: .directPlay, playsConverted: true,
          isPlayableInAVPlayer: { _ in false })
      },
      resolve: {
        try await runtime.resolveVideoPlayback(
          fileID: $0, method: .directPlay, isPlayableInAVPlayer: { _ in false })
      })
  }

  func testAnOriginalTheEngineCannotDecodeIsReportedAsARescueToTheConvertedCopy() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      Self.reportFile(
        mp4Available: true, videoFields: #", "bit_depth": 10, "hdr": true"#,
        lastAudioFields: #", "default": true"#),
      for: Self.reportRoute)
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/411/subtitles")
    let model = directPlayModel(runtime)
    await model.loadIfNeeded()
    let decode = PutioPlayerError(aetherKind: "softwarePipelineFailed", domain: nil, code: nil)

    let report = try XCTUnwrap(
      model.failureReport(decode, beforeFirstFrame: true, platform: .ios))

    XCTAssertEqual(Set(report.tags.keys), PlaybackFailureContract.tagKeys)
    XCTAssertEqual(PutioPlaybackFailureReport.tagKeys, PlaybackFailureContract.tagKeys)
    XCTAssertEqual(
      report.tags,
      [
        "telemetry_event": "playback_failure", "schema_version": "2", "platform": "ios",
        "player": "aether", "playback_outcome": "rescued", "playback_terminal": "false",
        "playback_started": "false", "failure_mode": "decode", "streaming_method": "file",
        "source_kind": "original", "device_check": "pass", "rescue_reason": "decoder_error",
        "rescue_to": "converted", "engine_error_domain": "none",
        "engine_error_category": "none", "engine_error_code": "none",
        "source_request_status": "none", "file_id": "411", "container_family": "matroska",
        "video_codec": "hevc", "video_profile": "main 10", "video_level": "153",
        "video_bit_depth": "10", "video_resolution": "3840x2160", "video_hdr": "true",
        "audio_codec": "dts", "audio_channels": "8", "error_reference": report.reference,
      ])
    XCTAssertEqual(report.reference.count, 8)
    XCTAssertEqual(report.message, "playback rescued: decoder_error")
    XCTAssertEqual(report.fingerprint, ["ios", "rescued", "decoder_error", "none"])

    await model.playerFailed(decode.fault, heldSeconds: nil, beforeFirstFrame: true)
    let converted = try XCTUnwrap(
      model.failureReport(
        PutioPlayerError(
          avPlayerError: NSError(
            domain: "AVFoundationErrorDomain", code: -11821)),
        beforeFirstFrame: false, platform: .ios))

    XCTAssertEqual(converted.tags["playback_outcome"], "failed")
    XCTAssertEqual(converted.tags["playback_terminal"], "true")
    XCTAssertEqual(converted.tags["playback_started"], "true")
    XCTAssertEqual(converted.tags["player"], "avplayer")
    XCTAssertEqual(converted.tags["source_kind"], "converted")
    XCTAssertEqual(converted.tags["device_check"], "skipped")
    XCTAssertEqual(converted.tags["streaming_method"], "file")
    XCTAssertEqual(converted.tags["rescue_reason"], "none")
    XCTAssertEqual(converted.tags["engine_error_domain"], "AVFoundationErrorDomain")
    XCTAssertEqual(converted.tags["engine_error_code"], "-11821")
    XCTAssertEqual(converted.tags["video_codec"], "hevc", "media facts describe the original")
    XCTAssertEqual(converted.message, "playback failed: decode")
  }

  func testARefusedOriginalTheConvertedCopyTakesOverIsAFailedLoadNotARescue() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(Self.reportFile(mp4Available: true), for: Self.reportRoute)
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/411/subtitles")
    let model = directPlayModel(runtime)
    await model.loadIfNeeded()
    let refused = PutioPlayerError(aetherKind: "sourceRefused", domain: "HTTP", code: 403)

    XCTAssertNil(model.failureReport(refused, beforeFirstFrame: true, platform: .ios))
    await model.playerFailed(refused.fault, heldSeconds: nil, beforeFirstFrame: true)
    XCTAssertTrue(model.fallsBack(after: refused.fault, beforeFirstFrame: true))
    let report = try XCTUnwrap(
      model.failureReport(refused, beforeFirstFrame: true, platform: .ios))

    XCTAssertEqual(PlaybackFailureContract.violations(report.tags), [])
    XCTAssertEqual(report.tags["playback_outcome"], "failed")
    XCTAssertEqual(report.tags["playback_terminal"], "true")
    XCTAssertEqual(report.tags["failure_mode"], "load")
    XCTAssertEqual(report.tags["source_request_status"], "403")
    XCTAssertEqual(report.tags["rescue_reason"], "none")
    XCTAssertEqual(report.tags["rescue_to"], "none")
    XCTAssertEqual(report.message, "playback failed: load")

    await model.playerFailed(refused.fault, heldSeconds: nil, beforeFirstFrame: true)
    XCTAssertTrue(model.playsConvertedFallback, "the converted copy did not take over")
  }

  func testEveryReportStaysInsideTheContract() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      Self.reportFile(
        mp4Available: true, videoFields: #", "bit_depth": 10, "hdr": true"#,
        lastAudioFields: #", "default": true"#),
      for: Self.reportRoute)
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/411/subtitles")
    let statuses = [400, 401, 402, 403, 404, 408, 410, 429, 500, 503]
    let errors =
      PutioPlayerError.aetherModes.keys.map {
        PutioPlayerError(aetherKind: $0, domain: nil, code: nil)
      }
      + statuses.flatMap { status in
        ["sourceRefused", "sourceRateLimited"].map {
          PutioPlayerError(aetherKind: $0, domain: "HTTP", code: status)
        }
      }
      + PutioPlayerError.avFoundationModes.keys.map {
        PutioPlayerError(avPlayerError: NSError(domain: "AVFoundationErrorDomain", code: $0))
      }
      + [
        PutioPlayerError(avPlayerError: NSError(domain: "CoreMediaErrorDomain", code: -12660)),
        PutioPlayerError(
          avPlayerError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)),
        PutioPlayerError(avPlayerError: nil),
      ]

    var reports: [PutioPlaybackFailureReport] = []
    for error in errors {
      for platform in [PutioPlaybackFailureReport.Platform.ios, .tvos] {
        let model = directPlayModel(runtime)
        await model.loadIfNeeded()
        for _ in 0..<3 {
          if let report = model.failureReport(error, beforeFirstFrame: true, platform: platform) {
            reports.append(report)
          }
          await model.playerFailed(error.fault, heldSeconds: nil, beforeFirstFrame: true)
        }
      }
    }

    XCTAssertEqual(reports.flatMap { PlaybackFailureContract.violations($0.tags) }, [])
    XCTAssertEqual(Set(reports.map { $0.tags["playback_outcome"] }), ["failed", "rescued"])
    XCTAssertTrue(
      reports.contains {
        $0.tags["source_request_status"] == "403" && $0.tags["source_kind"] == "original"
          && !$0.isRescue
      },
      "no refused fallback was reported")
  }

  func testAValueOutsideTheContractIsAViolation() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(Self.reportFile(mp4Available: true), for: Self.reportRoute)
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/411/subtitles")
    let model = directPlayModel(runtime)
    await model.loadIfNeeded()
    let rescue = try XCTUnwrap(
      model.failureReport(
        PutioPlayerError(aetherKind: "softwarePipelineFailed", domain: nil, code: nil),
        beforeFirstFrame: true, platform: .ios)
    ).tags
    XCTAssertEqual(PlaybackFailureContract.violations(rescue), [])

    let outside = [
      ("source_request_status", "403", "source_request_status=403 on rescued"),
      (
        "engine_error_category", "softwarePipelineFailed",
        "engine_error_category=softwarePipelineFailed on rescued"
      ),
      ("engine_error_code", "-11821", "engine_error_code=-11821 on rescued"),
      ("rescue_reason", "source", "rescue_reason=source"),
      ("failure_mode", "source", "failure_mode=source"),
      ("rescue_to", "none", "rescue_to=none on rescued"),
      ("playback_terminal", "true", "playback_terminal=true on rescued"),
      ("video_codec", "HEVC", "video_codec=HEVC"),
      ("surface", "tv", "surface=tv"),
    ]
    for (tag, value, violation) in outside {
      var tags = rescue
      tags[tag] = value
      XCTAssertEqual(PlaybackFailureContract.violations(tags), [violation], "\(tag)=\(value)")
    }
    var missing = rescue
    missing["file_id"] = nil
    XCTAssertEqual(PlaybackFailureContract.violations(missing), ["file_id is missing"])
  }

  func testFailureReportDistinguishesSDRFromLegacyMissingVideoFacts() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(#"{"default":"en","subtitles":[]}"#, for: "GET /v2/files/411/subtitles")
    let cases = [
      (fields: #", "bit_depth": 8, "hdr": false"#, bitDepth: "8", hdr: "false"),
      (fields: "", bitDepth: "unknown", hdr: "unknown"),
    ]

    for fixture in cases {
      fixtures.setFixture(
        Self.reportFile(mp4Available: false, videoFields: fixture.fields), for: Self.reportRoute)
      let model = directPlayModel(runtime)
      await model.loadIfNeeded()
      let report = try XCTUnwrap(
        model.failureReport(
          PutioPlayerError(aetherKind: "softwarePipelineFailed", domain: nil, code: nil),
          beforeFirstFrame: true, platform: .ios))

      XCTAssertEqual(report.tags["video_bit_depth"], fixture.bitDepth)
      XCTAssertEqual(report.tags["video_hdr"], fixture.hdr)
      XCTAssertEqual(report.tags["audio_codec"], "eac3")
      XCTAssertEqual(report.tags["audio_channels"], "6")
    }
  }

  func testAStandardStreamReportsHLSWithNoDeviceCheckOrMediaFacts() async throws {
    let (runtime, _) = await makeSignedInRuntime()
    fixtures.setFixture(
      #"{"file": {"id": 411, "file_type": "VIDEO", "need_convert": false, "start_from": 0}}"#,
      for: Self.reportRoute)
    let model = PutioVideoPlaybackModel(fileID: Self.reportFileID) {
      try await runtime.resolveVideoPlayback(
        fileID: $0, method: .standard, isPlayableInAVPlayer: { _ in true })
    }
    await model.loadIfNeeded()

    let report = try XCTUnwrap(
      model.failureReport(
        PutioPlayerError(
          avPlayerError: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
        beforeFirstFrame: true, platform: .ios))

    XCTAssertEqual(report.tags["streaming_method"], "hls")
    XCTAssertEqual(report.tags["source_kind"], "hls")
    XCTAssertEqual(report.tags["device_check"], "skipped")
    XCTAssertEqual(report.tags["failure_mode"], "network")
    XCTAssertEqual(report.tags["container_family"], "unknown")
    XCTAssertEqual(report.tags["video_codec"], "unknown")
  }

  func testAnExpiredStreamThatRetriesSilentlyIsNoReportUntilTheRetryFails() async throws {
    let source = PutioPlaybackSource(
      url: URL(string: "https://api.example.test/v2/files/411/hls/media.m3u8")!,
      startFromSeconds: 0)
    let model = PutioVideoPlaybackModel(fileID: Self.reportFileID) { _ in .ready(source) }
    await model.loadIfNeeded()
    let forbidden = PutioPlayerError(
      avPlayerError: NSError(
        domain: "AVFoundationErrorDomain", code: -11800,
        userInfo: [
          NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)
        ]))

    XCTAssertNil(model.failureReport(forbidden, beforeFirstFrame: true, platform: .ios))
    let refreshed = await model.playerFailed(
      forbidden.fault, heldSeconds: nil, beforeFirstFrame: true)
    XCTAssertNil(refreshed, "the refresh played again")
    let report = try XCTUnwrap(
      model.failureReport(forbidden, beforeFirstFrame: true, platform: .ios))

    XCTAssertEqual(report.tags["playback_outcome"], "failed")
    XCTAssertEqual(report.tags["engine_error_domain"], "CoreMediaErrorDomain")
    XCTAssertEqual(report.tags["engine_error_code"], "-12660")
    XCTAssertEqual(report.tags["source_request_status"], "403")
    XCTAssertEqual(report.tags["source_kind"], "unknown")
  }

  func testAnExpiredStreamWhoseRefreshCannotResolveIsReportedWhenPlaybackEnds() async throws {
    let source = PutioPlaybackSource(
      url: URL(string: "https://api.example.test/v2/files/411/hls/media.m3u8")!,
      startFromSeconds: 0)
    var resolutions = 0
    let model = PutioVideoPlaybackModel(fileID: Self.reportFileID) { _ in
      resolutions += 1
      guard resolutions == 1 else { throw PutioRuntimeError.notFound }
      return .ready(source)
    }
    await model.loadIfNeeded()
    let forbidden = PutioPlayerError(
      avPlayerError: NSError(domain: "CoreMediaErrorDomain", code: -12660))

    XCTAssertNil(model.failureReport(forbidden, beforeFirstFrame: true, platform: .ios))
    let report = await model.playerFailed(
      forbidden.fault, heldSeconds: nil, beforeFirstFrame: true)

    XCTAssertEqual(model.state, .failed(.resolving(PutioRuntimeError.notFound)!))
    XCTAssertEqual(report?.tags["playback_outcome"], "failed")
    XCTAssertEqual(report?.tags["source_request_status"], "403")
  }

  func testAnAccessRefreshCancelledByLeavingThePlayerIsNoReport() async throws {
    let source = PutioPlaybackSource(
      url: URL(string: "https://api.example.test/v2/files/411/hls/media.m3u8")!,
      startFromSeconds: 0)
    var resolutions = 0
    let model = PutioVideoPlaybackModel(fileID: Self.reportFileID) { _ in
      resolutions += 1
      if resolutions > 1 { try await Task.sleep(for: .seconds(60)) }
      return .ready(source)
    }
    await model.loadIfNeeded()
    let forbidden = PutioPlayerError(
      avPlayerError: NSError(domain: "CoreMediaErrorDomain", code: -12660))
    XCTAssertNil(model.failureReport(forbidden, beforeFirstFrame: true, platform: .ios))

    let refresh = Task {
      await model.playerFailed(forbidden.fault, heldSeconds: nil, beforeFirstFrame: true)
    }
    while resolutions < 2 { await Task.yield() }
    refresh.cancel()

    let report = await refresh.value
    XCTAssertEqual(model.state, .failed(.accessExpired))
    XCTAssertNil(report)
  }

  func testADefinitiveSourceStatusOutranksTheEngineCode() async {
    let modes: [Int: String] = [
      404: "source_gone", 410: "source_gone", 402: "entitlement", 429: "throttled",
      408: "server_transient", 500: "server_transient", 503: "server_transient",
    ]
    for (status, mode) in modes {
      let error = PutioPlayerError(
        aetherKind: "sourceRefused", domain: nil, code: status)
      XCTAssertEqual(error.mode.rawValue, mode, "HTTP \(status)")
      XCTAssertEqual(error.requestStatus, status)
    }
  }

  func testARefusalWithNoHTTPStatusSendsNoRequestStatus() {
    let error = PutioPlayerError(aetherKind: "sourceRateLimited", domain: "HTTP", code: -1)

    XCTAssertNil(error.requestStatus)
    XCTAssertEqual(error.code, -1)
    XCTAssertEqual(error.mode, .throttled)
  }

  func testContainerFamiliesFollowTheOriginalsFormat() async {
    let families: [(String?, String?, String)] = [
      ("matroska,webm", "video/x-matroska", "matroska"),
      ("matroska,webm", "video/webm", "webm"),
      ("mov,mp4,m4a,3gp,3g2,mj2", "video/mp4", "mp4"),
      ("avi", nil, "avi"),
      ("mpegts", nil, "mpeg-ts"),
      ("ogg", nil, "ogg"),
      ("flv", nil, "other"),
      (nil, nil, "unknown"),
    ]
    for (format, mime, family) in families {
      XCTAssertEqual(
        PutioPlaybackMedia.containerFamily(format: format, mimeType: mime), family,
        format ?? "nil")
    }
  }
}
