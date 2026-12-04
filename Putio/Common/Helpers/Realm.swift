import Foundation
import os
import PutioSDK
import RealmSwift

class PutioRealm {
    struct Context: ExpressibleByStringLiteral, CustomStringConvertible {
        let description: String

        init(stringLiteral value: StaticString) {
            description = value.description
        }

        private init(description: String) {
            self.description = description
        }

        func appending(_ suffix: StaticString) -> Context {
            Context(description: "\(description).\(suffix)")
        }
    }

    private static let needsDownloadRecoveryKey = "PutioRealm.needsDownloadRecovery"
    static let latestSchemaVersion: UInt64 = 16

    static var needsDownloadRecovery: Bool {
        return needsDownloadRecovery(defaults: .standard)
    }

    static func needsDownloadRecovery(defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: needsDownloadRecoveryKey)
    }

    static func setNeedsDownloadRecovery(_ value: Bool, defaults: UserDefaults = .standard) {
        setFlag(value, forKey: needsDownloadRecoveryKey, defaults: defaults)
    }

    private static let upgradingFromShipped258Key = "PutioRealm.upgradingFromShipped258"

    static func isUpgradingFromShipped258(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: upgradingFromShipped258Key)
    }

    static func setUpgradingFromShipped258(_ value: Bool, defaults: UserDefaults = .standard) {
        setFlag(value, forKey: upgradingFromShipped258Key, defaults: defaults)
    }

    private static let downloadsHaveNoAccountKey = "PutioRealm.downloadsHaveNoAccount"

    static func downloadsHaveNoAccount(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: downloadsHaveNoAccountKey)
    }

    static func setDownloadsHaveNoAccount(_ value: Bool, defaults: UserDefaults = .standard) {
        setFlag(value, forKey: downloadsHaveNoAccountKey, defaults: defaults)
    }

    static func endShipped258Session(realm: Realm?, defaults: UserDefaults = .standard) {
        let downloadsMayHaveNoAccount = realm.map { $0.objects(User.self).isEmpty && !$0.objects(Download.self).isEmpty } ?? true
        if isUpgradingFromShipped258(defaults: defaults), downloadsMayHaveNoAccount {
            setDownloadsHaveNoAccount(true, defaults: defaults)
        }
        setUpgradingFromShipped258(false, defaults: defaults)
    }

    private static func setFlag(_ value: Bool, forKey key: String, defaults: UserDefaults) {
        if value {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static let reportedFailures = OSAllocatedUnfairLock(initialState: Set<String>())

    static func logFailure(_ context: String, error: Error) {
        log.error("[PutioRealm] \(context): \(error.localizedDescription)")
    }

    private static func report(_ failure: SentryTelemetry.Failure, context: Context, error: Error) {
        logFailure(context.description, error: error)
        guard SentryTelemetry.isCapturing,
              reportedFailures.withLock({ $0.insert("\(failure.rawValue):\(context)").inserted })
        else { return }
        SentryTelemetry.capture(failure, error: error, context: context.description)
    }

    static func configuration(fileURL: URL? = nil, defaults: UserDefaults = .standard) -> Realm.Configuration {
        var configuration = Realm.Configuration(
            schemaVersion: latestSchemaVersion,
            migrationBlock: { migrate($0, $1, defaults: defaults) }
        )

        if let fileURL {
            configuration.fileURL = fileURL
        }

        return configuration
    }

    static func open(context: Context, configuration: Realm.Configuration? = nil) -> Realm? {
        let resolvedConfiguration = configuration ?? Realm.Configuration.defaultConfiguration

        do {
            return try Realm(configuration: resolvedConfiguration)
        } catch {
            report(.realmOpen, context: context, error: error)
            return nil
        }
    }

    @discardableResult
    static func write(_ realm: Realm, context: Context, updates: () -> Void) -> Bool {
        do {
            try realm.write(updates)
            return true
        } catch {
            report(.realmWrite, context: context, error: error)
            return false
        }
    }

    @discardableResult
    static func replaceUserSession(_ realm: Realm, user: User, config: UserConfig, context: Context) -> Bool {
        write(realm, context: context) {
            realm.delete(realm.objects(User.self))
            realm.delete(realm.objects(UserConfig.self))
            realm.add(user, update: .all)
            realm.add(config)
        }
    }

    private static let unreadableFileCodes: Set<Realm.Error.Code> = [.fileFormatUpgradeRequired, .unsupportedFileFormatVersion, .invalidDatabase]

    // periphery:ignore - held, never read
    private static var fallbackRealm: Realm?

    private static var lockedConfiguration: Realm.Configuration?

    @discardableResult
    static func setup(
        configuration: Realm.Configuration = configuration(),
        defaults: UserDefaults = .standard,
        isProtectedDataAvailable: Bool = true
    ) -> Error? {
        Realm.Configuration.defaultConfiguration = configuration
        lockedConfiguration = nil
        var failure = openingError(configuration)

        if let error = failure as? Realm.Error, unreadableFileCodes.contains(error.code) {
            log.warning("[PutioRealm] Unreadable Realm file (\(error.code.rawValue)), deleting old database")
            deleteFiles(of: configuration)
            setNeedsDownloadRecovery(true, defaults: defaults)
            if error.code == .unsupportedFileFormatVersion {
                setUpgradingFromShipped258(true, defaults: defaults)
            }
            failure = openingError(configuration)
        }

        guard let failure else { return nil }
        logFailure("setup", error: failure)
        guard isProtectedDataAvailable else {
            lockedConfiguration = configuration
            return failure
        }
        var fallback = configuration
        fallback.inMemoryIdentifier = "PutioRealm.fallback"
        Realm.Configuration.defaultConfiguration = fallback
        fallbackRealm = try? Realm(configuration: fallback)
        return failure
    }

    @discardableResult
    static func setupIfLocked(defaults: UserDefaults = .standard, isProtectedDataAvailable: Bool = true) -> Error? {
        guard let configuration = lockedConfiguration else { return nil }
        return setup(configuration: configuration, defaults: defaults, isProtectedDataAvailable: isProtectedDataAvailable)
    }

    private static func openingError(_ configuration: Realm.Configuration) -> Error? {
        do {
            _ = try Realm(configuration: configuration)
            return nil
        } catch {
            return error
        }
    }

    private static func deleteFiles(of configuration: Realm.Configuration) {
        guard let realmURL = configuration.fileURL else { return }
        for pathExtension in ["", "lock", "note", "management", "backup-log"] {
            let url = pathExtension.isEmpty ? realmURL : realmURL.appendingPathExtension(pathExtension)
            try? FileManager.default.removeItem(at: url)
        }

        let directory = realmURL.deletingLastPathComponent()
        let backupPrefix = realmURL.deletingPathExtension().lastPathComponent + ".v"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(backupPrefix) && name.hasSuffix(".backup.realm") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static let hlsExtensions: Set<String> = ["movpkg"]
    private static let mediaExtensions: Set<String> = ["mp4", "mkv", "avi", "mov", "m4v", "wmv", "webm"]

    private static func migrate(_ migration: Migration, _ oldSchemaVersion: UInt64, defaults: UserDefaults) {
        if oldSchemaVersion < 1 {
            migration.enumerateObjects(ofType: Download.className()) { _, newDownload in
                newDownload!["fileTypeRaw"] = Download.FileType.audio.rawValue
            }
        }

        if oldSchemaVersion < 2 {
            updateUserSettings(migration) { newAppUserSettings in
                newAppUserSettings!["historyEnabled"] = true
                newAppUserSettings!["trashEnabled"] = true
            }
        }

        if oldSchemaVersion < 3 {
            migration.enumerateObjects(ofType: Download.className()) { _, newDownload in
                newDownload!["startFrom"] = 0
            }
        }

        if oldSchemaVersion < 4 {
            updateUserSettings(migration) { newAppUserSettings in
                newAppUserSettings!["sortBy"] = "DATE_DESC"
            }
        }

        if oldSchemaVersion < 7 {
            updateUserSettings(migration) { newAppUserSettings in
                newAppUserSettings!["showOptimisticUsage"] = false
            }

            migration.enumerateObjects(ofType: User.className()) { _, newAppUser in
                migration.enumerateObjects(ofType: UserDisk.className()) { _, newAppUserDisk in
                    newAppUserDisk!["used"] = 0
                    newAppUser!["disk"] = newAppUserDisk
                }
            }
        }

        if oldSchemaVersion < 9 {
            migration.enumerateObjects(ofType: User.className()) { _, newAppUser in
                newAppUser!["trashSize"] = 0
            }
        }

        if oldSchemaVersion < 10 {
            updateUserSettings(migration) { newAppUserSettings in
                newAppUserSettings!["twoFactorEnabled"] = false
            }
        }

        if oldSchemaVersion < 11 {
            updateUserSettings(migration) { newAppUserSettings in
                newAppUserSettings!["hideSubtitles"] = false
                newAppUserSettings!["dontAutoSelectSubtitles"] = false
            }
        }

        if oldSchemaVersion < 12 {
            migrateDownloadRawColumns(migration)
        }

        if oldSchemaVersion < 13 {
            let diagnosticsEnabled = SentryTelemetry.lastKnownDiagnosticsEnabled(defaults: defaults)
            migration.enumerateObjects(ofType: UserSettings.className()) { _, newAppUserSettings in
                newAppUserSettings!["diagnosticsEnabled"] = diagnosticsEnabled
                newAppUserSettings!["productAnalyticsEnabled"] = false
            }
        }

        if oldSchemaVersion < 14 {
            migration.enumerateObjects(ofType: UserConfig.className()) { _, newUserConfig in
                newUserConfig!["autoRotateVideo"] = true
            }
        }

        if oldSchemaVersion < 15 {
            migration.enumerateObjects(ofType: UserConfig.className()) { _, newUserConfig in
                newUserConfig!["usesPutioCastReceiver"] = false
            }
        }

        if oldSchemaVersion < 16 {
            migration.enumerateObjects(ofType: UserSettings.className()) { _, newAppUserSettings in
                newAppUserSettings!["playedThresholdPercent"] = PlayedRule.defaultThresholdPercent
            }
        }
    }

    private static func migrateDownloadRawColumns(_ migration: Migration) {
        let hasLegacyState = migration.oldSchema[Download.className()]?["state"] != nil
        let hasLegacyFileType = migration.oldSchema[Download.className()]?["fileType"] != nil

        migration.enumerateObjects(ofType: Download.className()) { oldDownload, newDownload in
            let rawValues = legacyDownloadRawValues(
                state: hasLegacyState ? oldDownload?["state"] : nil,
                fileType: hasLegacyFileType ? oldDownload?["fileType"] : nil
            )

            if let stateRaw = rawValues.stateRaw {
                newDownload!["stateRaw"] = stateRaw
            }

            if let fileTypeRaw = rawValues.fileTypeRaw {
                newDownload!["fileTypeRaw"] = fileTypeRaw
            }
        }
    }

    static func legacyDownloadRawValues(state: Any?, fileType: Any?) -> (stateRaw: Int?, fileTypeRaw: Int?) {
        return (legacyIntValue(state), legacyIntValue(fileType))
    }

    private static func legacyIntValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func updateUserSettings(_ migration: Migration, updates: @escaping (MigrationObject?) -> Void) {
        migration.enumerateObjects(ofType: User.className()) { _, newAppUser in
            migration.enumerateObjects(ofType: UserSettings.className()) { _, newAppUserSettings in
                updates(newAppUserSettings)
                newAppUser!["settings"] = newAppUserSettings
            }
        }
    }

    static func recoverDownloadsIfNeeded(
        defaults: UserDefaults = .standard,
        documentsURL: URL = documentsURL,
        realm: Realm? = nil,
        shouldEnrichPlaceholders: Bool = true
    ) {
        guard needsDownloadRecovery(defaults: defaults) else { return }

        guard let realm = realm ?? open(context: "recoverDownloadsIfNeeded") else { return }

        let allKeys = defaults.dictionaryRepresentation().keys

        var recovered: [Download] = []
        var recoveredFileIds = Set<Int>()
        func isMissing(_ fileId: Int) -> Bool {
            !recoveredFileIds.contains(fileId) && realm.object(ofType: Download.self, forPrimaryKey: fileId) == nil
        }

        for key in allKeys {
            guard let fileId = Int(key), fileId > 0, isMissing(fileId) else { continue }

            guard let download = buildRecoveredDownload(
                fileId: fileId,
                defaults: defaults,
                documentsURL: documentsURL
            ) else { continue }

            recovered.append(download)
            recoveredFileIds.insert(fileId)
        }

        if let contents = try? FileManager.default.contentsOfDirectory(atPath: documentsURL.path) {
            for filename in contents where filename.hasPrefix("putio_adm_") {
                guard let fileId = recoveredAudioFileId(from: filename),
                      fileId > 0,
                      isMissing(fileId) else { continue }

                let fileURL = documentsURL.appendingPathComponent(filename)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }

                recovered.append(buildRecoveredDownload(fileId: fileId, isVideo: false))
                defaults.set(filename, forKey: String(fileId))
                recoveredFileIds.insert(fileId)
            }
        }

        if !recovered.isEmpty, !write(realm, context: "recoverDownloadsIfNeeded", updates: { realm.add(recovered, update: .all) }) {
            return
        }

        setNeedsDownloadRecovery(realm.configuration.inMemoryIdentifier != nil, defaults: defaults)

        log.info("[PutioRealm] Recovered \(recovered.count) download record(s)")

        if shouldEnrichPlaceholders {
            enrichPlaceholderDownloads(in: realm)
        }
    }

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    static func recoveredAudioFileId(from filename: String) -> Int? {
        let prefix = "putio_adm_"
        guard filename.hasPrefix(prefix) else { return nil }

        let filenameWithoutExtension = (filename as NSString).deletingPathExtension
        let idAndSlug = String(filenameWithoutExtension.dropFirst(prefix.count))
        let id = idAndSlug.split(separator: "_", maxSplits: 1).first.map(String.init) ?? idAndSlug
        return Int(id)
    }

    private static func buildRecoveredDownload(fileId: Int, defaults: UserDefaults, documentsURL: URL) -> Download? {
        if hasValidVideoBookmark(fileId: fileId, defaults: defaults) {
            return buildRecoveredDownload(fileId: fileId, isVideo: true)
        }

        if hasValidAudioPath(fileId: fileId, defaults: defaults, documentsURL: documentsURL) {
            return buildRecoveredDownload(fileId: fileId, isVideo: false)
        }

        return nil
    }

    private static func buildRecoveredDownload(fileId: Int, isVideo: Bool) -> Download {
        let download = Download()
        download.id = fileId
        download.name = localizedRecoveringPlaceholder
        download.stateRaw = Download.State.completed.rawValue
        download.fileTypeRaw = isVideo ? Download.FileType.video.rawValue : Download.FileType.audio.rawValue
        download.completedAt = Date()
        download.createdAt = Date()
        return download
    }

    private static func hasValidVideoBookmark(fileId: Int, defaults: UserDefaults) -> Bool {
        guard let bookmarkData = defaults.value(forKey: "\(fileId)") as? Data else { return false }

        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmarkData, bookmarkDataIsStale: &isStale),
              !isStale,
              FileManager.default.fileExists(atPath: url.path) else { return false }

        let ext = url.pathExtension.lowercased()
        return hlsExtensions.contains(ext) || mediaExtensions.contains(ext)
    }

    private static func hasValidAudioPath(fileId: Int, defaults: UserDefaults, documentsURL: URL) -> Bool {
        guard let relativePath = defaults.value(forKey: "\(fileId)") as? String,
              relativePath.hasPrefix("putio_adm_") else { return false }

        let fileURL = documentsURL.appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    static func enrichPlaceholderDownloads(in realm: Realm? = nil) {
        PlaceholderDownloadEnricher.shared.enrich(in: realm)
    }

    fileprivate static var localizedRecoveringPlaceholder: String {
        NSLocalizedString("Recovering...", comment: "")
    }
}

enum PlaceholderFileLookup: Equatable {
    case found(name: String, size: Int64)
    case notFound
    case failed

    init(_ result: Result<PutioFile, PutioSDKError>) {
        switch result {
        case .success(let file):
            self = .found(name: file.name, size: file.size)
        case .failure(let error):
            if case .httpError(404, _) = error.type {
                self = .notFound
            } else {
                self = .failed
            }
        }
    }
}

final class PlaceholderDownloadEnricher {
    typealias LookUpFile = (Int, @escaping (PlaceholderFileLookup) -> Void) -> Void

    static let shared = PlaceholderDownloadEnricher()

    private static let missingFileIDsKey = "PutioRealm.missingPlaceholderFileIDs"

    private let lookUpFile: LookUpFile
    private let defaults: UserDefaults
    private var attemptedFileIDs = Set<Int>()

    init(defaults: UserDefaults = .standard, lookUpFile: @escaping LookUpFile = PlaceholderDownloadEnricher.lookUpWithAPI) {
        self.defaults = defaults
        self.lookUpFile = lookUpFile
    }

    static func lookUpWithAPI(fileID: Int, completion: @escaping (PlaceholderFileLookup) -> Void) {
        api.getFile(fileID: fileID) { completion(PlaceholderFileLookup($0)) }
    }

    func enrich(in realm: Realm? = nil) {
        guard let realm = realm ?? PutioRealm.open(context: "enrichPlaceholderDownloads") else { return }

        let videoFormat = NSLocalizedString("Video %d", comment: "")
        let audioFormat = NSLocalizedString("Audio %d", comment: "")
        let candidates = realm.objects(Download.self).filter(
            NSPredicate(
                format: "name == %@ OR name BEGINSWITH %@ OR name BEGINSWITH %@",
                PutioRealm.localizedRecoveringPlaceholder,
                Self.prefix(of: videoFormat),
                Self.prefix(of: audioFormat)
            )
        )
        let placeholders: [(id: Int, fallbackName: String)] = candidates.compactMap { download in
            let placeholderNames = [PutioRealm.localizedRecoveringPlaceholder] + [videoFormat, audioFormat].flatMap { format in
                [Self.fallbackName(format: format, fileID: download.id), String(format: format, download.id)]
            }
            guard placeholderNames.contains(download.name) else { return nil }
            let format = download.fileType == .video ? videoFormat : audioFormat
            return (download.id, Self.fallbackName(format: format, fileID: download.id))
        }

        let missingFileIDs = self.missingFileIDs.intersection(placeholders.map(\.id))
        self.missingFileIDs = missingFileIDs

        let pending = placeholders.filter { !attemptedFileIDs.contains($0.id) && !missingFileIDs.contains($0.id) }
        guard !pending.isEmpty else { return }

        log.info("[PutioRealm] Enriching \(pending.count) download(s) with placeholder names")

        for placeholder in pending {
            attemptedFileIDs.insert(placeholder.id)
            lookUpFile(placeholder.id) { [weak self] lookup in
                self?.finish(placeholder.id, fallbackName: placeholder.fallbackName, lookup: lookup, in: realm)
            }
        }
    }

    private var missingFileIDs: Set<Int> {
        get { Set(defaults.array(forKey: Self.missingFileIDsKey) as? [Int] ?? []) }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.missingFileIDsKey)
            } else {
                defaults.set(newValue.sorted(), forKey: Self.missingFileIDsKey)
            }
        }
    }

    private func finish(_ fileID: Int, fallbackName: String, lookup: PlaceholderFileLookup, in realm: Realm) {
        switch lookup {
        case .found:
            break
        case .notFound:
            missingFileIDs.insert(fileID)
        case .failed:
            attemptedFileIDs.remove(fileID)
        }

        guard let download = realm.object(ofType: Download.self, forPrimaryKey: fileID) else { return }

        switch lookup {
        case .found(let name, let size):
            PutioRealm.write(realm, context: "enrichPlaceholderDownloads.found") {
                download.name = name
                download.size = size
            }
            log.info("[PutioRealm] Enriched download \(fileID)")
        case .notFound, .failed:
            if download.name == PutioRealm.localizedRecoveringPlaceholder {
                PutioRealm.write(realm, context: "enrichPlaceholderDownloads.fallback") {
                    download.name = fallbackName
                }
            }
            log.warning("[PutioRealm] Could not fetch file info for \(fileID)")
        }
    }

    private static func prefix(of format: String) -> String {
        format.components(separatedBy: "%d").first ?? format
    }

    private static func fallbackName(format: String, fileID: Int) -> String {
        format.replacingOccurrences(of: "%d", with: String(fileID))
    }
}
