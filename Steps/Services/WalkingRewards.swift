import Foundation

/// Calendar ordinals keep adjacent days consecutive across daylight saving changes.
struct WalkingLedger: Codable {
    struct Credit: Codable, Equatable {
        var thousands: Int
        var goal: Int
        var reached: Bool
        // Build 23 only kept whole thousands. Health rechecks ambiguous 10,000–10,999 days.
        var exactSteps: Int? = nil
        var overTenK: Bool? = nil
        var qualifies: Bool { overTenK ?? (thousands > 10) }
    }

    struct Totals: Equatable {
        var streak = 0
        var longest = 0
        var awardsByMilestone: [Int: Int] = [:]
        var awards: Int { awardsByMilestone.values.reduce(0, +) }
        var badgeDays: [Event: Set<Int>] = [:]
        var days = 0
        var base = 0
        var goals = 0
        var bonus = 0
        var countedToday = false
        var priorCoins = 0
        var earned: Int { base + goals * 5 + bonus + priorCoins }
    }

    static func qualifies(_ steps: Int) -> Bool {
        steps > 10_000 && StepGoal.possible(steps)
    }

    static let milestones = [7: 25, 30: 100, 100: 500]
    private var credits: [Int: Credit] = [:]
    private var stormDay: Int?
    private var earlyMorningDay: Int?

    enum Event: String, Codable, Hashable, CaseIterable {
        case early, weekend, storm, cheer, back, double
        case lunch, night, photoFinish, together, response, personalBest
        case comebackKid, week, month, century, firstCoin, nestEgg, spender, walkingBuddies
    }

    // Build 62 saved just the most recent date for each timed or social award.
    private var eventDays: [Event: Int]?
    private var recordedDays: [Event: Set<Int>]?

    mutating func unlock(_ event: Event, day: Int, today: Int) {
        guard let firstDay, day >= firstDay, day <= today else { return }
        if recordedDays == nil { recordedDays = [:] }
        recordedDays?[event, default: []].insert(day)
    }

    mutating func revoke(_ event: Event) {
        recordedDays?[event] = nil
        eventDays?[event] = nil
    }

    static func groupFinished(_ members: [String], completed: Set<String>) -> Bool {
        !members.isEmpty && members.allSatisfy(completed.contains)
    }

    static func responded(to nudge: Date, timeline: [(date: Date, steps: Double)]) -> Bool {
        // Each sample is stamped at the end of its minute. Count a partial
        // minute before the nudge to avoid crediting an earlier crossing.
        var total = 0.0
        for sample in timeline {
            total += sample.steps
            if total >= 10_000 { return sample.date.addingTimeInterval(-60) >= nudge }
        }
        return false
    }

    struct TimedAwards {
        var earned: [Event: Set<Int>] = [:]
        private var day: Int?
        private var morningSteps = 0.0
        private var wetSteps = 0.0
        private var wetHours = 0
        private var lunchSteps = 0.0
        private var nightSteps = 0.0
        private var total = 0.0
        private var beforeFive = 0.0

        // HealthKit supplies local quarter-hour buckets in chronological order.
        mutating func add(day index: Int, hour: Int, minute: Int = 0, steps: Double, rainy: Bool) {
            if index != day {
                day = index
                morningSteps = 0
                wetSteps = 0
                wetHours = 0
                lunchSteps = 0
                nightSteps = 0
                total = 0
                beforeFive = 0
            }
            let previous = total
            total += steps
            if hour < 17 { beforeFive = total }
            if hour == 23 && minute == 45 && previous < 10_000 && total >= 10_000 {
                earned[.photoFinish, default: []].insert(index)
            }
            if hour >= 17 && beforeFive < 2_000 && total > 10_000 { earned[.comebackKid, default: []].insert(index) }
            if (12..<14).contains(hour) {
                lunchSteps += steps
                if lunchSteps >= 3_000 { earned[.lunch, default: []].insert(index) }
            }
            if hour >= 21 {
                nightSteps += steps
                if nightSteps >= 2_000 { earned[.night, default: []].insert(index) }
            }
            if (5..<8).contains(hour) {
                morningSteps += steps
                if morningSteps >= 2_000 { earned[.early, default: []].insert(index) }
            }
            if rainy {
                wetSteps += steps
                if minute == 0 { wetHours += 1 }
                if wetSteps >= 2_000 && wetHours >= 6 { earned[.storm, default: []].insert(index) }
            }
        }
    }

    func qualifies(on day: Int) -> Bool { credits[day]?.qualifies == true }

    func recordedSteps(on date: Date) -> Int {
        guard let credit = credits[Self.index(date)] else { return 0 }
        if let exact = credit.exactSteps { return exact }
        return credit.thousands * 1_000
    }


    mutating func recordTimedAwards(_ events: TimedAwards, today: Int) {
        for (event, days) in events.earned {
            for day in days where event != .storm || qualifies(on: day) {
                unlock(event, day: day, today: today)
            }
        }
    }

    private var earnedBonus = 0
    private(set) var firstDay: Int?
    private var priorCoins: Int?

    // Older ledgers used the UTC date at local midnight. East of UTC this
    // can put every saved day one key behind. Align once before account pruning.
    private var usesLocalDays: Bool?
    mutating func alignSavedDays(accountStart: Date, zone: TimeZone = .current) {
        guard usesLocalDays != true else { return }
        usesLocalDays = true
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let midnight = calendar.startOfDay(for: accountStart)
        let local = Self.index(midnight, zone: zone)
        let legacy = calendar.ordinality(of: .day, in: .era, for: midnight)
        guard firstDay == local - 1, firstDay == legacy else { return }
        credits = Dictionary(uniqueKeysWithValues: credits.map { ($0.key + 1, $0.value) })
        firstDay = local
        ruleStart = ruleStart.map { $0 + 1 }
    }

    mutating func startCounting(on first: Int, today: Int) {
        guard firstDay != first else { return }
        // Keep previously awarded coins without keeping pre-account daily records.
        let earlier = credits.filter { $0.key < first }
        priorCoins = (priorCoins ?? 0) + earlier.values.reduce(0) { $0 + $1.thousands + ($1.reached ? 5 : 0) }
        credits = credits.filter { $0.key >= first }
        firstDay = first
        ruleStart = today + 1
        priorBonus = earnedBonus
    }
    private var ruleStart: Int?
    private var priorBonus: Int?

    static func index(_ date: Date, zone: TimeZone = .current) -> Int {
        WalkingDay.index(date, zone: zone)
    }

    @discardableResult
    mutating func add(_ steps: Int, day: Int, today: Int, goal: Int) -> Bool {
        guard day >= (firstDay ?? 1), day <= today, steps > 0, StepGoal.possible(steps) else { return false }
        let old = credits[day]
        let target = day == today ? goal : (old?.goal ?? goal)
        let next = Credit(thousands: max(old?.thousands ?? 0, steps / 1000),
                          goal: target, reached: old?.reached == true || steps >= target,
                          exactSteps: max(old?.exactSteps ?? 0, steps),
                          overTenK: old?.qualifies == true || Self.qualifies(steps))
        guard next != old else { return false }
        credits[day] = next
        return true
    }

    struct Progress {
        let date: Date
        let streak: Int
        let days: Int
    }

    func recentProgress(today: Date) -> [Progress] {
        guard let firstDay else { return [] }
        let end = Self.index(today)
        let start = max(firstDay, end - 6)
        return progress(from: start, through: end, today: today)
    }

    /// Streak length on each day in the last `months` months. A missed past day is 0.
    func streakHistory(today: Date, months: Int = 3) -> [Progress] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: today)
        guard let windowStart = calendar.date(byAdding: .month, value: -months, to: todayStart) else { return [] }
        return progress(from: Self.index(windowStart), through: Self.index(todayStart), today: todayStart)
    }

    private func progress(from start: Int, through end: Int, today: Date) -> [Progress] {
        guard start <= end else { return [] }
        var days = credits.lazy.filter { $0.key < start && $0.value.qualifies }.count
        var run = 0
        while credits[start - run - 1]?.qualifies == true { run += 1 }
        return (start...end).compactMap { day in
            guard let date = Calendar.current.date(byAdding: .day, value: day - end, to: today) else { return nil }
            if credits[day]?.qualifies == true {
                days += 1
                run += 1
            } else if day != end {
                // A streak can still be extended until today's local midnight.
                run = 0
            }
            return Progress(date: date, streak: run, days: days)
        }
    }

    mutating func totals(today: Int) -> Totals {
        if ruleStart == nil {
            ruleStart = today
            priorBonus = earnedBonus
        }
        var historicalBonus = 0
        var result = Totals()
        result.priorCoins = priorCoins ?? 0
        var recorded = recordedDays ?? [:]
        for (event, day) in eventDays ?? [:] { recorded[event, default: []].insert(day) }
        if let stormDay { recorded[.storm, default: []].insert(stormDay) }
        if let earlyMorningDay { recorded[.early, default: []].insert(earlyMorningDay) }
        for (event, days) in recorded {
            result.badgeDays[event] = days.filter { $0 >= (firstDay ?? 1) && $0 <= today }
        }
        var best = 0
        var last = -1
        var run = 0
        for key in credits.keys.sorted() where key <= today {
            guard let credit = credits[key] else { continue }
            if let steps = credit.exactSteps {
                if best > 0 && steps > best { result.badgeDays[.personalBest, default: []].insert(key) }
                best = max(best, steps)
            } else {
                // Old ledgers have only thousands until Health history refreshes.
                best = max(best, credit.thousands * 1_000 + 999)
            }
            result.base += credit.thousands
            if credit.reached { result.goals += 1 }
            guard credit.qualifies else { continue }
            // Gregorian ordinal 1 was Monday, so Sundays are multiples of seven.
            if last > 0 && key > last + 1 { result.badgeDays[.back, default: []].insert(key) }
            if key % 7 == 0 && last == key - 1 { result.badgeDays[.weekend, default: []].insert(key) }
            if credit.thousands >= 20 { result.badgeDays[.double, default: []].insert(key) }
            result.days += 1
            run = key == last + 1 ? run + 1 : 1
            last = key
            result.longest = max(result.longest, run)
            guard let prize = Self.milestones[run] else { continue }
            result.awardsByMilestone[run, default: 0] += 1
            if let badge = [7: Event.week, 30: .month, 100: .century][run] {
                result.badgeDays[badge, default: []].insert(key)
            }
            if key < (ruleStart ?? today) { historicalBonus += prize }
            else { result.bonus += prize }
        }
        result.countedToday = last == today
        result.streak = last >= today - 1 ? run : 0
        // Late Health imports can join two previously separate runs.
        // Keep previous awards without making new milestones work off the old balance.
        earnedBonus = max(earnedBonus, max(historicalBonus, priorBonus ?? 0) + result.bonus)
        result.bonus = earnedBonus
        return result
    }
}

enum WalkStyle: String, CaseIterable, Codable, Identifiable {
    case halo, tide, aurora
    var id: String { rawValue }
    var cost: Int {
        switch self { case .halo: 100; case .tide: 150; case .aurora: 250 }
    }
    var title: String {
        switch self { case .halo: "Gold profile frame"; case .tide: "Mint chart line"; case .aurora: "Aurora confetti" }
    }
}

/// Only game currency and cosmetic entitlements are carried between devices.
struct WalkWallet: Codable, Equatable {
    var earned = 0
    var owned = Set<WalkStyle>()
    var stepSpends = 0
    var balance: Int { max(0, earned - owned.reduce(0) { $0 + $1.cost } - stepSpends) }

    init(earned: Int = 0, owned: Set<WalkStyle> = [], stepSpends: Int = 0) {
        self.earned = earned
        self.owned = owned
        self.stepSpends = stepSpends
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        earned = try container.decodeIfPresent(Int.self, forKey: .earned) ?? 0
        owned = try container.decodeIfPresent(Set<WalkStyle>.self, forKey: .owned) ?? []
        stepSpends = try container.decodeIfPresent(Int.self, forKey: .stepSpends) ?? 0
    }

    mutating func buy(_ style: WalkStyle) -> Bool {
        guard !owned.contains(style), balance >= style.cost else { return false }
        owned.insert(style)
        return true
    }

    mutating func spendCoinForStep() -> Bool {
        guard balance >= 1 else { return false }
        stepSpends += 1
        return true
    }

    func merged(with other: Self) -> Self {
        Self(
            earned: max(earned, other.earned),
            owned: owned.union(other.owned),
            stepSpends: max(stepSpends, other.stepSpends)
        )
    }
}
