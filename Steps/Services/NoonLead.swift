import Foundation
import UIKit
import UserNotifications

/// Local noon banner about who is out walking. Cooperative on purpose: no ranks, gaps, or “lead.”
/// The clock lives on the phone, same as the morning reminder. The words rewrite as steps change.
@MainActor
enum NoonLead {
    static let id = "steps.lead.noon"
    static let enabledKey = "steps.noonLead.enabled"
    static let hour = 12
    static let minute = 0

    struct Racer: Equatable {
        var name: String
        var steps: Int
        var isYou: Bool
    }

    private struct Copy {
        var title: String
        var body: String
    }

    private static var rememberedSteps: Int?
    private static var rememberedDay: Date?
    private static var scheduledSignature: String?
    private static var wait: Task<Void, Never>?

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

    static func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        await flush(ask: enabled)
    }

    /// Stores the step count on screen and refreshes the pending noon alert shortly after.
    static func remember(yourSteps: Int) {
        rememberedSteps = min(max(0, yourSteps), StepGoal.maxInOneDay)
        rememberedDay = Calendar.current.startOfDay(for: Date())
    }

    static func schedule(yourSteps: Int) {
        remember(yourSteps: yourSteps)
        guard isEnabled, wait == nil else { return }
        wait = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            wait = nil
            await commit(ask: false)
        }
    }

    /// Writes the pending alert immediately. `readSensors` is for a background wake, when the on-screen count may be old.
    static func flush(ask: Bool = false, readSensors: Bool = false) async {
        wait?.cancel()
        wait = nil
        if readSensors {
            let live = await sensedSteps()
            let today = Calendar.current.startOfDay(for: Date())
            let rememberedIsToday = rememberedDay.map { Calendar.current.isDate($0, inSameDayAs: today) } ?? false
            if !rememberedIsToday || live > (rememberedSteps ?? -1) {
                remember(yourSteps: live)
            }
        }
        await commit(ask: ask)
    }

    private static func commit(ask: Bool) async {
        let center = UNUserNotificationCenter.current()
        guard isEnabled else {
            clearPending(center)
            return
        }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            guard ask else { return }
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard isEnabled else {
                clearPending(center)
                return
            }
            guard granted else { return }
            UIApplication.shared.registerForRemoteNotifications()
            await write(center)
        case .authorized, .provisional, .ephemeral:
            await write(center)
        case .denied:
            clearPending(center)
        @unknown default:
            break
        }
    }

    private static func write(_ center: UNUserNotificationCenter) async {
        let now = Date()
        let calendar = Calendar.current
        guard let fire = nextNoon(after: now, calendar: calendar) else { return }
        let board = racers(yourSteps: await resolvedSteps())
        guard let copy = message(for: board) else {
            clearPending(center)
            return
        }
        let signature = "\(fire.timeIntervalSince1970)|\(copy.title)|\(copy.body)"
        if signature == scheduledSignature { return }
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.sound = .default
        content.threadIdentifier = id
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        do {
            try await center.add(request)
            scheduledSignature = signature
        } catch {
            scheduledSignature = nil
        }
    }

    private static func clearPending(_ center: UNUserNotificationCenter) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        scheduledSignature = nil
    }

    /// Next noon that has not started yet. After today's noon, that is tomorrow.
    private static func nextNoon(after now: Date, calendar: Calendar) -> Date? {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        guard let noon = calendar.date(from: parts) else { return nil }
        if noon > now { return noon }
        return calendar.date(byAdding: .day, value: 1, to: noon)
    }

    /// Fires the noon note right away so the copy can be checked without waiting for 12:00.
    /// Always returns the text that was sent, or nil only when notifications are blocked.
    @discardableResult
    static func previewNow(ask: Bool = true) async -> String? {
        let center = UNUserNotificationCenter.current()
        guard await WalkReminder.allowAlertsForPreview(center, ask: ask) else { return nil }
        let board = racers(yourSteps: await resolvedSteps())
        let copy = message(for: board) ?? Copy(
            title: "Noon note",
            body: FriendStore.shared.friends.isEmpty
                ? "Add a friend to get a noon note."
                : "No noon note for this board yet."
        )
        await WalkReminder.postPreview(
            center,
            id: "\(id).preview.\(Int(Date().timeIntervalSince1970))",
            title: copy.title,
            subtitle: nil,
            body: copy.body
        )
        return "\(copy.title)\n\(copy.body)"
    }

    private static func resolvedSteps() async -> Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if let rememberedSteps, let rememberedDay, calendar.isDate(rememberedDay, inSameDayAs: today) {
            return rememberedSteps
        }
        if let saved = WidgetSnapshot.storedStepsToday() {
            return min(saved, StepGoal.maxInOneDay)
        }
        return await sensedSteps()
    }

    private static func sensedSteps() async -> Int {
        let start = Calendar.current.startOfDay(for: Date())
        let now = Date()
        var steps = await PedometerService().query(from: start, to: now)?.steps ?? 0
        if StepSource.countsAll(), let health = await HealthKitService.shared.totals(from: start, to: now)?.steps {
            steps = max(steps, health)
        }
        return min(max(0, steps), StepGoal.maxInOneDay)
    }

    /// The whole friend list, including anyone the folder on screen is hiding.
    private static func racers(yourSteps: Int) -> [Racer] {
        var board = [Racer(name: "You", steps: min(max(0, yourSteps), StepGoal.maxInOneDay), isYou: true)]
        for friend in FriendStore.shared.friends {
            let steps = friend.samples.map(\.steps).filter { $0 <= StepGoal.maxInOneDay }.max() ?? 0
            board.append(Racer(name: friend.name, steps: steps, isYou: false))
        }
        return board
    }

    /// Shared totals and who’s out. No ranks, gaps, or “ahead.”
    private static func message(for board: [Racer]) -> Copy? {
        let friends = board.filter { !$0.isYou }
        guard !friends.isEmpty else { return nil }
        let walking = board.filter { $0.steps > 0 }
        if walking.isEmpty {
            return Copy(title: "Noon walk", body: "Good time to step outside.")
        }
        let you = board.first(where: \.isYou)
        let yourSteps = you?.steps ?? 0
        let friendsOut = walking.filter { !$0.isYou }
        let total = walking.reduce(0) { $0 + $1.steps }
        if friendsOut.isEmpty, yourSteps > 0 {
            return Copy(title: "You're out walking", body: "\(stepText(yourSteps)) today.")
        }
        if yourSteps == 0, let only = friendsOut.sorted(by: nameOrder(board)).first, friendsOut.count == 1 {
            let name = spokenName(only, pool: board)
            return Copy(title: "\(name)'s out walking", body: "\(name) got a walk in this morning.")
        }
        if yourSteps == 0, friendsOut.count > 1 {
            let names = joined(friendsOut, pool: board)
            return Copy(title: "Friends are out", body: "\(names) have been walking this morning.")
        }
        if friendsOut.count == 1, let friend = friendsOut.first {
            let name = spokenName(friend, pool: board)
            return Copy(
                title: "Walking together",
                body: "You and \(name) have \(stepText(total)) today."
            )
        }
        let names = joined(walking, pool: board)
        if walking.count <= 3 {
            return Copy(title: "The group is out", body: "\(stepText(total)) between \(names).")
        }
        return Copy(
            title: "The group is out",
            body: "\(stepText(total)) between you and \(friendsOut.count) friends."
        )
    }

    private static func joined(_ people: [Racer], pool: [Racer]) -> String {
        let names = people.sorted { lhs, rhs in
            if lhs.isYou != rhs.isYou { return lhs.isYou }
            return spokenName(lhs, pool: pool).localizedCaseInsensitiveCompare(spokenName(rhs, pool: pool)) == .orderedAscending
        }.map { $0.isYou ? "You" : spokenName($0, pool: pool) }
        switch names.count {
        case 0: return "everyone"
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default:
            return names.dropLast().joined(separator: ", ") + ", and " + (names.last ?? "")
        }
    }

    private static func nameOrder(_ pool: [Racer]) -> (Racer, Racer) -> Bool {
        { lhs, rhs in
            spokenName(lhs, pool: pool).localizedCaseInsensitiveCompare(spokenName(rhs, pool: pool)) == .orderedAscending
        }
    }

    private static func spokenName(_ person: Racer, pool: [Racer]) -> String {
        if person.isYou { return "You" }
        let trimmed = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || FriendCode.normalize(trimmed) != nil { return "A friend" }
        let first = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
        let sharesFirst = pool.filter { other in
            guard !other.isYou else { return false }
            let otherName = other.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let otherFirst = otherName.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? otherName
            return otherFirst.caseInsensitiveCompare(first) == .orderedSame
        }
        return sharesFirst.count > 1 ? trimmed : first
    }

    private static func stepText(_ value: Int) -> String {
        let value = max(0, value)
        let digits = Formatters.steps(value)
        return value == 1 ? "\(digits) step" : "\(digits) steps"
    }
}
