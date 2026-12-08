import AVFoundation
import XCTest
@testable import Putio

final class VideoPlayerFailureTests: XCTestCase {
    func testOfflineFailurePostedOffTheMainThreadRecoversOnTheMainThread() {
        let (controller, playerItem) = makeOfflinePlayer()

        let recovered = expectation(description: "recovered")
        var recoveredOnMainThread = false
        controller.onLocalFileFailure = {
            recoveredOnMainThread = Thread.isMainThread
            recovered.fulfill()
        }

        DispatchQueue.global().async {
            NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: playerItem)
        }

        wait(for: [recovered], timeout: 5)
        XCTAssertTrue(recoveredOnMainThread)
    }

    func testOfflineFailureAfterThePlayerClosedLeavesTheDownloadAlone() {
        let (controller, playerItem) = makeOfflinePlayer()
        let recovered = expectation(description: "recovered")
        recovered.isInverted = true
        controller.onLocalFileFailure = { recovered.fulfill() }

        controller.viewWillDisappear(false)
        let disposed = expectation(description: "disposed")
        DispatchQueue.main.async { disposed.fulfill() }
        wait(for: [disposed], timeout: 1)

        NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: playerItem)
        wait(for: [recovered], timeout: 1)
    }

    func testOnlyAnUnreadableLocalFileCallsForARedownload() {
        let cannotOpen = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.fileFormatNotRecognized.rawValue)
        let decoderFailed = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue)
        let servicesReset = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue)

        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(URLError(.notConnectedToInternet), wasReadyToPlay: true))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(URLError(.networkConnectionLost), wasReadyToPlay: true))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(URLError(.timedOut), wasReadyToPlay: true))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(URLError(.dataNotAllowed), wasReadyToPlay: true))
        XCTAssertTrue(VideoPlayerViewController.isUnreadableLocalFile(URLError(.notConnectedToInternet), wasReadyToPlay: false))
        XCTAssertTrue(VideoPlayerViewController.isUnreadableLocalFile(URLError(.fileDoesNotExist), wasReadyToPlay: true))
        XCTAssertTrue(VideoPlayerViewController.isUnreadableLocalFile(cannotOpen, wasReadyToPlay: false))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(servicesReset, wasReadyToPlay: false))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(decoderFailed, wasReadyToPlay: true))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(nil, wasReadyToPlay: true))
    }

    func testAnUnreadableFileWrappedByAVFoundationCallsForARedownload() {
        func wrapped(_ code: URLError.Code) -> NSError {
            let underlying = NSError(domain: NSURLErrorDomain, code: code.rawValue)
            return NSError(
                domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
                userInfo: [NSUnderlyingErrorKey: underlying])
        }

        XCTAssertTrue(VideoPlayerViewController.isUnreadableLocalFile(wrapped(.fileDoesNotExist), wasReadyToPlay: true))
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(wrapped(.networkConnectionLost), wasReadyToPlay: true))

        let selfWrapped = SelfWrappedError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue)
        XCTAssertFalse(VideoPlayerViewController.isUnreadableLocalFile(selfWrapped, wasReadyToPlay: true))
    }

    func testARefusedStreamRetriesOnceWithAFreshToken() throws {
        var fetches = 0
        var reports = 0
        let (controller, staleItem) = makeOnlinePlayer(fetchMediaToken: {
            fetches += 1
            return "fresh-\(fetches)"
        }, report: { reports += 1 })
        let player = try XCTUnwrap(controller.player)
        let refused = NSError(
            domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: URLError.userAuthenticationRequired.rawValue)])
        let replaced = keyValueObservingExpectation(for: player, keyPath: "currentItem") { _, _ in
            mediaToken(in: player.currentItem) == "fresh-1"
        }

        postFailure(refused, for: staleItem)
        postFailure(refused, for: staleItem)
        wait(for: [replaced], timeout: 5)

        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(reports, 0)
        XCTAssertEqual(mediaToken(in: controller.item.url), "fresh-1")

        let freshItem = try XCTUnwrap(player.currentItem)
        postFailure(refused, for: freshItem)
        drainMainQueue()

        XCTAssertEqual(reports, 1)
        XCTAssertEqual(fetches, 1)
        XCTAssertTrue(player.currentItem === freshItem)
    }

    func testAnOfflineItemNeverRetries() {
        let (controller, playerItem) = makeOfflinePlayer()
        var fetches = 0
        controller.fetchMediaToken = {
            fetches += 1
            return "fresh"
        }

        postFailure(URLError(.userAuthenticationRequired), for: playerItem)
        drainMainQueue()

        XCTAssertEqual(fetches, 0)
        XCTAssertTrue(controller.player?.currentItem === playerItem)
    }

    private func postFailure(_ error: Error, for playerItem: AVPlayerItem) {
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime, object: playerItem,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
    }

    private func drainMainQueue() {
        let settled = expectation(description: "settled")
        settled.isInverted = true
        wait(for: [settled], timeout: 0.5)
    }

    private func makeOnlinePlayer(
        fetchMediaToken: @escaping () async throws -> String, report: @escaping () -> Void
    ) -> (VideoPlayerViewController, AVPlayerItem) {
        let url = streamURL(mediaToken: "stale")
        let playerItem = AVPlayerItem(url: url)
        let controller = VideoPlayerViewController()
        let item = MediaPlayerItem(id: 1, name: "Sample.m3u8", url: url, fileType: .video, consumptionType: .online)
        controller.item = item
        controller.fetchMediaToken = fetchMediaToken
        controller.playbackAnalytics = PlaybackAnalytics(
            item.analyticsPlayback, fileID: item.id, capture: { _ in }, report: { _, _ in report() })
        controller.player = AVPlayer(playerItem: playerItem)
        controller.isPlayerSetup = true
        controller.loadViewIfNeeded()
        return (controller, playerItem)
    }

    private func makeOfflinePlayer() -> (VideoPlayerViewController, AVPlayerItem) {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Missing.Sample.mp4")
        let playerItem = AVPlayerItem(url: url)
        let controller = VideoPlayerViewController()
        controller.item = MediaPlayerItem(id: 1, name: "Missing.Sample.mp4", url: url, fileType: .video, consumptionType: .offline)
        controller.player = AVPlayer(playerItem: playerItem)
        controller.loadViewIfNeeded()
        return (controller, playerItem)
    }
}

final class MediaTokenRetryTests: XCTestCase {
    func testOnlyARefusedOnlineStreamEarnsOneRetry() {
        let online = MediaPlayerItem(id: 1, name: "a", url: streamURL(mediaToken: "stale"), fileType: .video, consumptionType: .online)
        let offline = MediaPlayerItem(id: 1, name: "a", url: streamURL(mediaToken: "stale"), fileType: .video, consumptionType: .offline)
        let refused = URLError(.userAuthenticationRequired)

        var retry = MediaTokenRetry()
        XCTAssertEqual(retry.decide(for: offline, error: refused, httpStatusCode: nil), .fail)
        XCTAssertEqual(retry.decide(for: online, error: URLError(.timedOut), httpStatusCode: nil), .fail)
        XCTAssertEqual(retry.decide(for: online, error: nil, httpStatusCode: 403), .fail)
        XCTAssertEqual(retry.decide(for: online, error: nil, httpStatusCode: 401), .retry)
        XCTAssertEqual(retry.decide(for: online, error: refused, httpStatusCode: nil), .wait)
        retry.finish()
        XCTAssertEqual(retry.decide(for: online, error: refused, httpStatusCode: 401), .fail)
    }

    func testAFreshTokenReplacesOnlyTheStreamToken() throws {
        let item = MediaPlayerItem(id: 1, name: "a", url: streamURL(mediaToken: "stale"), fileType: .video, consumptionType: .online)

        let fresh = try XCTUnwrap(item.withMediaToken("fresh"))

        XCTAssertEqual(mediaToken(in: fresh.url), "fresh")
        XCTAssertEqual(fresh.url.path, item.url.path)
        XCTAssertNil(MediaPlayerItem(id: 1, name: "a", url: item.url, fileType: .video, consumptionType: .offline).withMediaToken("fresh"))
        XCTAssertNil(MediaPlayerItem(id: 1, name: "a", url: URL(filePath: "/dev/null"), fileType: .video, consumptionType: .online)
            .withMediaToken("fresh"))
    }
}

func streamURL(mediaToken: String) -> URL {
    var components = URLComponents(url: URL(fileURLWithPath: NSTemporaryDirectory()), resolvingAgainstBaseURL: false)!
    components.path += "Missing.Sample.m3u8"
    components.queryItems = [URLQueryItem(name: "subtitle_key", value: "all"), URLQueryItem(name: "oauth_token", value: mediaToken)]
    return components.url!
}

func mediaToken(in url: URL?) -> String? {
    url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "oauth_token" }?.value }
}

func mediaToken(in playerItem: AVPlayerItem?) -> String? {
    mediaToken(in: (playerItem?.asset as? AVURLAsset)?.url)
}

private final class SelfWrappedError: NSError, @unchecked Sendable {
    override var userInfo: [String: Any] { [NSUnderlyingErrorKey: self] }
}
