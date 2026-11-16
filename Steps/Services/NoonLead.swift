import Foundation
import UIKit
import UserNotifications

/// Local noon banner naming whoever is ahead. The clock lives on the phone, same as the morning reminder.
/// The words are rewritten whenever today's steps change, so the banner matches the latest board.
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

    /// Noon still ahead today. After noon the alert is left alone so a late delivery can still show.
    private static func nextNoon(after now: Date, calendar: Calendar) -> Date? {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        guard let noon = calendar.date(from: parts), noon > now else { return nil }
        return noon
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

    private static func message(for board: [Racer]) -> Copy? {
        let friends = board.filter { !$0.isYou }
        guard !friends.isEmpty else { return nil }
        let yourSteps = board.first(where: \.isYou)?.steps ?? 0
        let top = board.map(\.steps).max() ?? 0
        if top == 0 {
            return Copy(title: "The noon lead is open", body: "Nobody has a step yet.")
        }
        let leaders = board.filter { $0.steps == top }
        if leaders.count > 1 {
            return tie(leaders, steps: top, yourSteps: yourSteps, pool: board)
        }
        guard let leader = leaders.first else { return nil }
        if leader.isYou {
            return youLead(yourSteps: yourSteps, board: board)
        }
        return friendLead(leader, yourSteps: yourSteps, board: board)
    }

    private static func youLead(yourSteps: Int, board: [Racer]) -> Copy {
        let rivals = board.filter { !$0.isYou && $0.steps > 0 }
        guard let nextSteps = rivals.map(\.steps).max(), nextSteps > 0,
              let next = rivals.filter({ $0.steps == nextSteps }).sorted(by: nameOrder(board)).first else {
            return Copy(title: "You have the noon lead", body: "\(stepText(yourSteps)). Nobody else has started.")
        }
        let gap = yourSteps - next.steps
        let rival = spokenName(next, pool: board)
        if gap <= 250 {
            return Copy(title: "You barely have the noon lead", body: "\(stepText(gap)) ahead of \(rival).")
        }
        if gap >= 2_000 {
            return Copy(title: "You're way ahead at noon", body: "\(stepText(yourSteps)). \(rival) is \(stepText(gap)) back.")
        }
        return Copy(title: "You have the noon lead", body: "\(stepText(yourSteps)). \(rival) is \(stepText(gap)) behind.")
    }

    private static func friendLead(_ leader: Racer, yourSteps: Int, board: [Racer]) -> Copy {
        let name = spokenName(leader, pool: board)
        let gap = leader.steps - yourSteps
        if yourSteps == 0 {
            return Copy(title: "\(name) has the noon lead", body: "\(stepText(leader.steps)). You haven't started.")
        }
        let rank = place(ofYouIn: board)
        if rank > 2 {
            return Copy(
                title: "\(name) has the noon lead",
                body: "\(stepText(leader.steps)). You're \(ordinal(rank)), \(stepText(gap)) behind."
            )
        }
        if gap <= 250 {
            return Copy(title: "\(name) barely has the noon lead", body: "\(stepText(gap)) ahead of you.")
        }
        if gap >= 2_000 {
            return Copy(title: "\(name) is way ahead at noon", body: "\(stepText(leader.steps)). You're \(stepText(gap)) back.")
        }
        return Copy(title: "\(name) has the noon lead", body: "\(stepText(leader.steps)). You're \(stepText(gap)) behind.")
    }

    private static func tie(_ leaders: [Racer], steps: Int, yourSteps: Int, pool: [Racer]) -> Copy {
        let youTied = leaders.contains(where: \.isYou)
        if leaders.count >= 4 {
            if youTied {
                return Copy(title: "Noon lead is tied", body: "You're in a \(leaders.count)-way tie at \(stepText(steps)).")
            }
            if yourSteps == 0 {
                return Copy(title: "Noon lead is tied", body: "\(leaders.count) friends are even at \(stepText(steps)). You haven't started.")
            }
            return Copy(
                title: "Noon lead is tied",
                body: "\(leaders.count) friends are even at \(stepText(steps)). You're \(stepText(steps - yourSteps)) behind."
            )
        }
        let names = joined(leaders, pool: pool)
        if youTied {
            return Copy(title: "Noon lead is tied", body: "\(names) are even at \(stepText(steps)).")
        }
        if yourSteps == 0 {
            return Copy(title: "\(names) are tied at noon", body: "\(stepText(steps)). You haven't started.")
        }
        return Copy(title: "\(names) are tied at noon", body: "\(stepText(steps)). You're \(stepText(steps - yourSteps)) behind.")
    }

    private static func place(ofYouIn board: [Racer]) -> Int {
        let sorted = board.sorted { lhs, rhs in
            if lhs.steps != rhs.steps { return lhs.steps > rhs.steps }
            if lhs.isYou != rhs.isYou { return lhs.isYou }
            return lhs.name < rhs.name
        }
        return (sorted.firstIndex(where: \.isYou) ?? 0) + 1
    }

    private static func ordinal(_ rank: Int) -> String {
        switch rank {
        case 1: return "1st"
        case 2: return "2nd"
        case 3: return "3rd"
        default: return "\(rank)th"
        }
    }

    private static func joined(_ people: [Racer], pool: [Racer]) -> String {
        let names = people.sorted { lhs, rhs in
            if lhs.isYou != rhs.isYou { return lhs.isYou }
            return spokenName(lhs, pool: pool).localizedCaseInsensitiveCompare(spokenName(rhs, pool: pool)) == .orderedAscending
        }.map { $0.isYou ? "You" : spokenName($0, pool: pool) }
        switch names.count {
        case 0: return "Everyone"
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
