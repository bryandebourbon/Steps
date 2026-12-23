import Foundation
import UIKit
import UserNotifications

/// Daily 9:00 reminder. The words include the day's rain, snow, and an easy time to walk when a forecast is on hand.
enum WalkReminder {
    static let id = "steps.walk.morning"
    static let enabledKey = "steps.walkReminder.enabled"
    static let previewKey = "steps.walkReminder.preview"
    static let plainBody = "Go for a walk today."
    static let hour = 9
    static let minute = 0
    private static let scheduledDays = 7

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

    /// Keeps the upcoming morning alerts in sync with the switch. Pass `ask` when the user should see the system prompt.
    static func refresh(ask: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        guard isEnabled else {
            await removePending(clearPreview: true)
            return
        }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            guard ask else { return }
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard isEnabled else {
                await removePending(clearPreview: true)
                return
            }
            if granted {
                await schedule(prompt: true)
                UIApplication.shared.registerForRemoteNotifications()
            }
        case .authorized, .provisional, .ephemeral:
            await schedule(prompt: ask)
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            await removePending(clearPreview: true)
        @unknown default:
            break
        }
    }

    static func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        await refresh(ask: enabled)
    }

    /// Fires one morning note right away so the weather line can be checked without waiting for 9:00.
    /// Returns the body that was sent, or nil only when notifications are blocked.
    @discardableResult
    static func previewNow(ask: Bool = true) async -> String? {
        let center = UNUserNotificationCenter.current()
        guard await allowAlertsForPreview(center, ask: ask) else { return nil }
        let today = Calendar.current.startOfDay(for: Date())
        // Wait for the real forecast. A short cutoff was what made every Try send the plain line.
        let advice = await WalkForecast.adviceByDay(prompt: ask)
        let body = advice[WalkForecast.dayKey(today)] ?? plainBody
        UserDefaults.standard.set(body, forKey: previewKey)
        await postPreview(
            center,
            id: "\(id).preview.\(Int(Date().timeIntervalSince1970))",
            title: "Time for a walk",
            subtitle: body == plainBody ? nil : "\u{F8FF} Weather",
            body: body
        )
        return body
    }

    static func allowAlertsForPreview(_ center: UNUserNotificationCenter, ask: Bool) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            guard ask else { return false }
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted { UIApplication.shared.registerForRemoteNotifications() }
            return granted
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    static func postPreview(
        _ center: UNUserNotificationCenter,
        id: String,
        title: String,
        subtitle: String?,
        body: String
    ) async {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        // A tiny delay lets the sheet finish its tap before the banner lands.
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await center.add(request)
    }

    static func isSystemDenied() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .denied
    }

    private static func schedule(prompt: Bool) async {
        let advice = await WalkForecast.adviceByDay(prompt: prompt)
        let center = UNUserNotificationCenter.current()
        await removePending(clearPreview: false)
        let calendar = Calendar.current
        let now = Date()
        var preview: String?
        for offset in 0..<scheduledDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { continue }
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = hour
            parts.minute = minute
            guard let fire = calendar.date(from: parts), fire > now else { continue }
            let key = WalkForecast.dayKey(day, calendar: calendar)
            let body = advice[key] ?? plainBody
            if preview == nil { preview = body }
            let content = UNMutableNotificationContent()
            content.title = "Time for a walk"
            content.body = body
            if body != plainBody {
                content.subtitle = "\u{F8FF} Weather"
            }
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: "\(id).\(key)", content: content, trigger: trigger)
            try? await center.add(request)
        }
        UserDefaults.standard.set(preview ?? "", forKey: previewKey)
    }

    private static func removePending(clearPreview: Bool) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        var ids = pending.map(\.identifier).filter { $0 == id || $0.hasPrefix("\(id).") }
        ids.append(id)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        if clearPreview {
            UserDefaults.standard.set("", forKey: previewKey)
        }
    }
}
