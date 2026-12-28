import Foundation
import UserNotifications

@MainActor
final class FriendMilestoneNotifications {
    private static let category = "steps.friend-milestone"
    private static let congratsAction = "steps.friend-milestone.congrats"
    private static let recentCrossingWindow: TimeInterval = 30 * 60
    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private var pending = Set<String>()

    static func registerCategory() {
        let action = UNNotificationAction(
            identifier: congratsAction, title: NSLocalizedString("Send Congrats", comment: ""), options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [action], intentIdentifiers: [], options: [])
        ])
    }

    func observe(
        _ friend: FriendCurve, account: String, day: String, interval: Range<Date>, reaction: FriendReaction, now: Date
    ) {
        let pair = "\(account).\(friend.id)"
        let baselineKey = "steps.milestone.below.\(pair)"
        let deliveredKey = "steps.milestone.delivered.\(pair)"
        guard defaults.string(forKey: deliveredKey) != day else { return }
        guard reaction == .congrats else {
            defaults.set(day, forKey: baselineKey)
            return
        }
        guard defaults.string(forKey: baselineKey) == day
                || Self.crossedRecently(friend.samples, within: interval, now: now) else { return }

        let identifier = "\(Self.category).\(pair).\(day)"
        guard pending.insert(identifier).inserted else { return }
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("Steps with Friends", comment: "")
        content.body = String(format: NSLocalizedString("FRIEND_TEN_K_ALERT", comment: ""), friend.name)
        content.sound = .default
        content.categoryIdentifier = Self.category
        content.userInfo = [
            "accountCode": account,
            "friendCode": friend.id,
            "dayStart": interval.lowerBound.timeIntervalSince1970,
            "dayEnd": interval.upperBound.timeIntervalSince1970
        ]
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.pending.remove(identifier)
                if error == nil, interval.contains(Date()) {
                    self.defaults.set(day, forKey: deliveredKey)
                }
            }
        }
    }

    static func sendCongrats(for response: UNNotificationResponse, using friends: FriendStore) async {
        let content = response.notification.request.content
        guard content.categoryIdentifier == category, response.actionIdentifier == congratsAction,
              let account = content.userInfo["accountCode"] as? String, account == friends.code,
              let friend = content.userInfo["friendCode"] as? String,
              let start = content.userInfo["dayStart"] as? Double,
              let end = content.userInfo["dayEnd"] as? Double else { return }
        let now = Date().timeIntervalSince1970
        guard start <= now, now < end else { return }
        _ = await friends.send(.congrats, to: friend)
    }

    private static func crossedRecently(_ samples: [FriendSample], within interval: Range<Date>, now: Date) -> Bool {
        let today = samples.filter { interval.contains($0.date) }
        guard let crossing = today.firstIndex(where: { $0.steps >= TenKCelebration.threshold }),
              crossing > today.startIndex else { return false }
        let age = now.timeIntervalSince(today[crossing].date)
        return age >= 0 && age <= recentCrossingWindow
    }
}
