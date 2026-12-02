import Foundation
import RealmSwift
import PutioSDK

class User: Object {
    @objc dynamic var id: Int = 0
    @objc dynamic var username: String = ""
    @objc dynamic var mail: String = ""

    @objc dynamic var downloadToken: String = ""
    @objc dynamic var disk: UserDisk?
    @objc dynamic var trashSize: Int64 = 0
    @objc dynamic var settings: UserSettings?

    convenience init?(account: PutioAccount) {
        self.init()
        self.id = account.id
        self.username = account.username
        self.mail = account.mail
        self.downloadToken = account.downloadToken
        self.disk = UserDisk(disk: account.disk)
        self.trashSize = account.trashSize
        self.settings = UserSettings(settings: account.settings)
    }

    override static func primaryKey() -> String? {
        return "id"
    }
}

class UserDisk: Object {
    @objc dynamic var available: Int64 = 0
    @objc dynamic var size: Int64 = 0
    @objc dynamic var used: Int64 = 0

    convenience init?(disk: PutioAccount.Disk) {
        self.init()
        self.available = disk.available
        self.size = disk.size
        self.used = disk.used
    }
}

class UserSettings: Object {
    @objc dynamic var routeName: String = ""
    @objc dynamic var suggestNextVideo: Bool = false
    @objc dynamic var rememberVideoTime: Bool = false
    @objc dynamic var historyEnabled: Bool = true
    @objc dynamic var trashEnabled: Bool = true
    @objc dynamic var sortBy: String = ""
    @objc dynamic var showOptimisticUsage: Bool = false
    @objc dynamic var twoFactorEnabled: Bool = false
    @objc dynamic var hideSubtitles: Bool = false
    @objc dynamic var dontAutoSelectSubtitles: Bool = false
    @objc dynamic var diagnosticsEnabled: Bool = true
    @objc dynamic var productAnalyticsEnabled: Bool = false
    @objc dynamic var playedThresholdPercent: Int = PlayedRule.defaultThresholdPercent

    convenience init?(settings: PutioAccount.Settings) {
        self.init()
        self.sortBy = settings.sortBy
        self.routeName = settings.routeName
        self.suggestNextVideo = settings.suggestNextVideo
        self.rememberVideoTime = settings.rememberVideoTime
        self.historyEnabled = settings.historyEnabled
        self.trashEnabled = settings.trashEnabled
        self.showOptimisticUsage = settings.showOptimisticUsage
        self.twoFactorEnabled = settings.twoFactorEnabled
        self.hideSubtitles = settings.hideSubtitles
        self.dontAutoSelectSubtitles = settings.dontAutoSelectSubtitles
        self.diagnosticsEnabled = settings.diagnosticsEnabled
        self.productAnalyticsEnabled = settings.productAnalyticsEnabled
        self.playedThresholdPercent = settings.playedThresholdPercent
    }
}

extension UserSettings {
    static func hidesSubtitles(context: PutioRealm.Context) -> Bool {
        PutioRealm.open(context: context)?.objects(User.self).first?.settings?.hideSubtitles ?? false
    }
}

class UserConfig: Object {
    @objc dynamic var chromecastPlaybackType: String = "hls"
    @objc dynamic var autoRotateVideo: Bool = true
    @objc dynamic var usesPutioCastReceiver: Bool = false

    convenience init?(config: AppConfig) {
        self.init()
        self.chromecastPlaybackType = config.chromecastPlaybackType.rawValue
        self.autoRotateVideo = config.autoRotateVideo
        self.usesPutioCastReceiver = config.usesPutioCastReceiver
    }
}
