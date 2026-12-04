import PutioSDK
import UIKit

enum AccountNotice: Equatable {
    case deactivated(filesDeletedAt: Date?)
    case familyPlanExpired

    init?(account: PutioAccount) {
        self.init(
            status: account.accountStatus,
            isSubAccount: account.isSubAccount,
            filesWillBeDeletedAt: account.filesWillBeDeletedAt
        )
    }

    init?(status: PutioAccountStatus?, isSubAccount: Bool, filesWillBeDeletedAt: String) {
        guard status == .inactive else { return nil }

        self = isSubAccount
            ? .familyPlanExpired
            : .deactivated(filesDeletedAt: Self.timestamp(from: filesWillBeDeletedAt))
    }

    var title: String {
        switch self {
        case .deactivated:
            return NSLocalizedString("Your account has been deactivated 😢", comment: "")
        case .familyPlanExpired:
            return NSLocalizedString("Your family plan is no longer active.", comment: "")
        }
    }

    func message(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard case .deactivated(let filesDeletedAt) = self else { return nil }

        let renewal = NSLocalizedString("Renew your plan at put.io to keep your files.", comment: "")
        guard let filesDeletedAt else { return renewal }

        let days = Self.calendarDays(from: now, to: filesDeletedAt, calendar: calendar)
        let deletion = days == 1
            ? NSLocalizedString("Your files are still here, but they are scheduled to be deleted in 1 day.", comment: "")
            : String(
                format: NSLocalizedString("Your files are still here, but they are scheduled to be deleted in %d days.", comment: ""),
                days
            )
        return "\(deletion) \(renewal)"
    }

    static func calendarDays(from start: Date, to end: Date, calendar: Calendar) -> Int {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: start),
            to: calendar.startOfDay(for: end)
        ).day ?? 0
        return abs(days)
    }

    static func timestamp(from value: String) -> Date? {
        guard !value.isEmpty else { return nil }

        for options in timestampFormats {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            if let date = formatter.date(from: value) {
                return date
            }
        }

        return nil
    }

    private static let timestampFormats: [ISO8601DateFormatter.Options] = [
        [.withInternetDateTime],
        [.withInternetDateTime, .withFractionalSeconds],
        [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime]
    ]
}

extension Notification.Name {
    static let accountNoticeDidChange = Notification.Name("PutioAccountNoticeDidChange")
}

final class AccountNoticeStore {
    static let shared = AccountNoticeStore()

    private(set) var notice: AccountNotice?

    private(set) var session = 0

    private var timeChangeObserver: NSObjectProtocol?

    init() {
        timeChangeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self, let notice = self.notice else { return }
            self.replace(with: notice)
        }
    }

    deinit {
        if let timeChangeObserver {
            NotificationCenter.default.removeObserver(timeChangeObserver)
        }
    }

    func update(with account: PutioAccount) {
        replace(with: AccountNotice(account: account))
    }

    func update(with account: PutioAccount, startedIn session: Int) {
        guard session == self.session else { return }
        update(with: account)
    }

    func clear() {
        session += 1
        replace(with: nil)
    }

    private func replace(with notice: AccountNotice?) {
        self.notice = notice
        NotificationCenter.default.post(name: .accountNoticeDidChange, object: self)
    }
}
