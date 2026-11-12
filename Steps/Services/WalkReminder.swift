import Foundation
import UIKit
import UserNotifications

/// Daily 9:00 reminder. CloudKit only pushes when a record changes, so the clock lives on the phone.
enum WalkReminder {
    static let id = "steps.walk.morning"
    static let enabledKey = "steps.walkReminder.enabled"
    static let hour = 9
    static let minute = 0

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    static var timeLabel: String {
        var parts = DateComponents()
        parts.hour = hour
        parts.minute = minute
        let date = Calendar.current.date(from: parts) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Keeps the repeating alert in sync with the switch. Pass `ask` when the user should see the system prompt.
    static func refresh(ask: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        guard isEnabled else {
            center.removePendingNotificationRequests(withIdentifiers: [id])
            return
        }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            guard ask else { return }
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard isEnabled else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                return
            }
            if granted {
                await schedule()
                UIApplication.shared.registerForRemoteNotifications()
            }
        case .authorized, .provisional, .ephemeral:
            await schedule()
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            center.removePendingNotificationRequests(withIdentifiers: [id])
        @unknown default:
            break
        }
    }

    static func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        await refresh(ask: enabled)
    }

    static func isSystemDenied() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .denied
    }

    private static func schedule() async {
        let content = UNMutableNotificationContent()
        content.title = "Time for a walk"
        content.body = "Go for a walk today."
        content.sound = .default
        var parts = DateComponents()
        parts.hour = hour
        parts.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: true)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
