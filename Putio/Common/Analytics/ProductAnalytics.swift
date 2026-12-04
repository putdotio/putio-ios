import Foundation
import os
import PostHog
import RealmSwift
import UIKit

enum ProductAnalytics {
    static let host = "https://burrow.put.io"

    static let appStoreBundleIdentifier = "com.putio.tvOS"

    static let shared = ProductAnalyticsGate(environment: .live)

    static let appSession = AppSessionAnalytics(capture: capture, route: { route() })

    static func route(accountID: Int? = nil) -> String? {
        guard let user = PutioRealm.open(context: "ProductAnalytics.route")?.objects(User.self).first,
              accountID == nil || user.id == accountID
        else { return nil }
        return user.settings?.routeName
    }

    static func update(accountID: Int?, productAnalyticsEnabled: Bool?) {
        shared.update(accountID: accountID, productAnalyticsEnabled: productAnalyticsEnabled)
    }

    static func settingDidSave(enabled: Bool) {
        shared.settingDidSave(enabled: enabled)
    }

    static func signOut(after failure: LoginFailure?) {
        shared.signOut(after: failure)
    }

    static func awaitAnswer() {
        shared.awaitAnswer()
    }

    static func keepAnswer() {
        shared.keepAnswer()
    }

    static func capture(_ event: AnalyticsEvent) {
        shared.capture(event)
    }

    static func capture(_ event: AnalyticsEvent, startedIn session: Int) {
        shared.capture(event, startedIn: session)
    }

    static func captureInCurrentSession() -> (AnalyticsEvent) -> Void {
        shared.captureInCurrentSession()
    }

    static func projectToken(_ value: String) -> String? {
        value.range(of: "^phc_[A-Za-z0-9]{20,64}$", options: .regularExpression) == nil ? nil : value
    }

    static func isEligible(bundleIdentifier: String?, isMockAPIEnabled: Bool, isRunningUnitTests: Bool) -> Bool {
        bundleIdentifier == appStoreBundleIdentifier && !isMockAPIEnabled && !isRunningUnitTests
    }
}

final class ProductAnalyticsGate {
    struct Environment {
        var token: String?
        var isEligible: Bool
        var storageDirectory: URL
        var urlSessionConfiguration: URLSessionConfiguration?
        var compression: PostHogCompression = .gzip
        var now: () -> Date = Date.init
        var route: (Int) -> String? = { _ in nil }

        static var live: Environment {
            Environment(
                token: POSTHOG_PROJECT_TOKEN,
                isEligible: ProductAnalytics.isEligible(
                    bundleIdentifier: Bundle.main.bundleIdentifier,
                    isMockAPIEnabled: PutioE2EEnvironment.isMockAPIEnabled,
                    isRunningUnitTests: AppDelegate.isRunningUnitTests
                ),
                storageDirectory: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? ""),
                route: { ProductAnalytics.route(accountID: $0) }
            )
        }
    }

    private struct Running {
        let sdk: PostHogSDK
        let accountID: Int
        let commonProperties: [String: String]
        var hasSentOpen = false
        var consentOpenedAt: Date?
        var backgroundedAt: Date?
    }

    private static let postHogSessionIdleTimeout: TimeInterval = 30 * 60

    private static let heldLimit = 16

    private let environment: Environment
    private let lock = NSLock()
    private var accountID: Int?
    private var enabled: Bool?
    private var hasAnswer = false
    private var held: [(event: AnalyticsEvent, at: Date)] = []
    private var foregroundEntry: AnalyticsEvent.Entry?
    private var running: Running?

    private let capturing = OSAllocatedUnfairLock(initialState: false)

    init(environment: Environment) {
        self.environment = environment
    }

    var isCapturing: Bool {
        capturing.withLock { $0 }
    }

    var runningSDK: PostHogSDK? {
        lock.withLock { running?.sdk }
    }

    func update(accountID: Int?, productAnalyticsEnabled: Bool?) {
        lock.withLock {
            self.accountID = accountID
            enabled = productAnalyticsEnabled
            hasAnswer = true
            apply()
        }
    }

    func settingDidSave(enabled: Bool) {
        lock.withLock {
            self.enabled = enabled
            hasAnswer = true
            apply(heldPredatesConsent: true)
        }
    }

    func signOut(after failure: LoginFailure?) {
        lock.withLock {
            if failure == .sessionLoad, running != nil {
                hasAnswer = false
                return
            }
            accountID = nil
            enabled = nil
            hasAnswer = true
            apply()
        }
    }

    func awaitAnswer() {
        lock.withLock { hasAnswer = false }
    }

    func keepAnswer() {
        lock.withLock {
            hasAnswer = true
            sendHeld()
        }
    }

    func capture(_ event: AnalyticsEvent) {
        lock.withLock {
            guard environment.token != nil, environment.isEligible else { return }
            let at = environment.now()
            switch event {
            case .appOpened(let entry, _): foregroundEntry = entry
            case .appBackgrounded: foregroundEntry = nil
            default: break
            }
            if hasAnswer, running != nil {
                send(event, at: at)
            } else if !hasAnswer {
                held.append((event, at))
                if held.count > Self.heldLimit { held.removeFirst() }
            }
        }
    }

    func capture(_ event: AnalyticsEvent, startedIn session: Int) {
        guard session == AccountNoticeStore.shared.session else { return }
        capture(event)
    }

    func captureInCurrentSession() -> (AnalyticsEvent) -> Void {
        let session = AccountNoticeStore.shared.session
        return { [self] event in
            DispatchQueue.main.async { self.capture(event, startedIn: session) }
        }
    }

    func storageDirectory(token: String) -> URL {
        environment.storageDirectory.appending(path: token)
    }

    private func apply(heldPredatesConsent: Bool = false) {
        guard let token = environment.token, environment.isEligible else { return }
        let target = enabled == true ? accountID : nil
        if running == nil || running?.accountID != target {
            let heldPredatesConsent = heldPredatesConsent || running != nil
            guard stop(token: token), let target else {
                held.removeAll()
                return
            }
            start(token: token, accountID: target)
            if heldPredatesConsent { held.removeAll() }
            sendHeld()
            sendConsentOpen()
            return
        }
        sendHeld()
    }

    private func sendConsentOpen() {
        guard let foregroundEntry, let running, !running.hasSentOpen else { return }
        let consentAt = environment.now()
        send(.appOpened(foregroundEntry, route: environment.route(running.accountID)), at: consentAt)
        self.running?.consentOpenedAt = consentAt
    }

    private func sendHeld() {
        let pending = held
        held.removeAll()
        pending.forEach { send($0.event, at: $0.at) }
    }

    private func start(token: String, accountID: Int) {
        capturing.withLock { $0 = true }
        let config = Self.config(
            token: token,
            accountID: accountID,
            urlSessionConfiguration: environment.urlSessionConfiguration,
            compression: environment.compression,
            beforeSend: { [capturing] event in
                guard capturing.withLock({ $0 }),
                      let kept = AnalyticsAllowlist.allowedProperties(event: event.event, properties: event.properties)
                else { return nil }
                event.properties = kept
                return event
            }
        )
        running = Running(sdk: PostHogSDK.with(config), accountID: accountID, commonProperties: Self.commonProperties())
    }

    private func stop(token: String) -> Bool {
        capturing.withLock { $0 = false }
        deleteStorage(token: token)
        running?.sdk.close()
        running = nil
        UserDefaults.standard.removeObject(forKey: "PHGVersionKey")
        UserDefaults.standard.removeObject(forKey: "PHGBuildKeyV2")
        return deleteStorage(token: token)
    }

    @discardableResult
    private func deleteStorage(token: String) -> Bool {
        let fileManager = FileManager.default
        let discarded = environment.storageDirectory.appending(path: ".discarded-\(token)")
        do {
            try ignoringMissing { try fileManager.removeItem(at: discarded) }
            try ignoringMissing { try fileManager.moveItem(at: storageDirectory(token: token), to: discarded) }
            try ignoringMissing { try fileManager.removeItem(at: discarded) }
        } catch {
            InternalFailurePresenter.log("ProductAnalytics: storage not deleted: \(error.localizedDescription)", context: "ProductAnalytics.deleteStorage", error: error)
            return false
        }
        return true
    }

    private func ignoringMissing(_ operation: () throws -> Void) throws {
        do {
            try operation()
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    private func send(_ event: AnalyticsEvent, at timestamp: Date) {
        guard var running else { return }
        var event = event
        switch event {
        case .appOpened:
            if let backgroundedAt = running.backgroundedAt, timestamp.timeIntervalSince(backgroundedAt) > Self.postHogSessionIdleTimeout {
                running.sdk.startSession()
            }
            running.backgroundedAt = nil
            running.hasSentOpen = true
            running.consentOpenedAt = nil
        case .appBackgrounded:
            running.backgroundedAt = timestamp
            guard running.hasSentOpen else {
                self.running = running
                return
            }
            if let consentOpenedAt = running.consentOpenedAt {
                event = .appBackgrounded(.init(seconds: timestamp.timeIntervalSince(consentOpenedAt)))
                running.consentOpenedAt = nil
            }
        default: break
        }
        self.running = running
        running.sdk.capture(event.name, properties: running.commonProperties.merging(event.properties) { $1 }, timestamp: timestamp)
    }

    static func config(
        token: String,
        accountID: Int,
        urlSessionConfiguration: URLSessionConfiguration? = nil,
        compression: PostHogCompression = .gzip,
        beforeSend: @escaping BeforeSendBlock
    ) -> PostHogConfig {
        let config = PostHogConfig(projectToken: token, host: ProductAnalytics.host)
        config.bootstrap = PostHogBootstrapConfig(distinctId: String(accountID), isIdentifiedId: true)
        config.personProfiles = .identifiedOnly
        config.setDefaultPersonProperties = false
        config.disableGeoIp = true
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.captureElementInteractions = false
        config.captureSwiftUIElementInteractions = false
        config.rageClickConfig.enabled = false
        config.capturePushNotificationSubscriptions = false
        config.capturePushNotificationOpened = false
        config.sessionReplay = false
        config.surveys = false
        config.errorTrackingConfig.autoCapture = false
        config.enableSwizzling = false
        config.flushAt = 1
        config.urlSessionConfiguration = urlSessionConfiguration
        config.compression = compression
        config.setBeforeSend(beforeSend)
        #if DEBUG
        config.debug = true
        #endif
        return config
    }

    static func commonProperties(bundle: Bundle = .main, device: UIDevice = .current, processInfo: ProcessInfo = .processInfo) -> [String: String] {
        let deviceClass: String
        if processInfo.isiOSAppOnMac {
            deviceClass = "desktop"
        } else {
            switch device.userInterfaceIdiom {
            case .phone: deviceClass = "phone"
            case .pad: deviceClass = "tablet"
            default: deviceClass = "unknown"
            }
        }
        return [
            "app": "ios",
            "app_version": "\(bundle.versionNumber)+\(bundle.buildNumber)",
            "runtime": "ios",
            "runtime_version": device.systemVersion,
            "device_class": deviceClass,
            "auth_state": "signed_in",
            "environment": "production",
            "release_channel": bundle.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "beta" : "stable"
        ]
    }
}
