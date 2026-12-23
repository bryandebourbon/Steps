import Foundation

/// Calendar ordinals keep adjacent days consecutive across daylight saving changes.
struct WalkingLedger: Codable {
    struct Credit: Codable, Equatable {
        var thousands: Int
        var goal: Int
        var reached: Bool
        // Build 23 only kept whole thousands. Health rechecks ambiguous 10,000–10,999 days.
        var overTenK: Bool? = nil
        var qualifies: Bool { overTenK ?? (thousands > 10) }
    }

    struct Totals: Equatable {
        var streak = 0
        var longest = 0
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
                          overTenK: old?.qualifies == true || Self.qualifies(steps))
        guard next != old else { return false }
        credits[day] = next
        return true
    }

    mutating func totals(today: Int) -> Totals {
        if ruleStart == nil {
            ruleStart = today
            priorBonus = earnedBonus
        }
        var historicalBonus = 0
        var result = Totals()
        result.priorCoins = priorCoins ?? 0
        var last = -1
        var run = 0
        for key in credits.keys.sorted() where key <= today {
            guard let credit = credits[key] else { continue }
            result.base += credit.thousands
            if credit.reached { result.goals += 1 }
            guard credit.qualifies else { continue }
            result.days += 1
            run = key == last + 1 ? run + 1 : 1
            last = key
            result.longest = max(result.longest, run)
            let prize = Self.milestones[run] ?? 0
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
    var balance: Int { max(0, earned - owned.reduce(0) { $0 + $1.cost }) }

    mutating func buy(_ style: WalkStyle) -> Bool {
        guard !owned.contains(style), balance >= style.cost else { return false }
        owned.insert(style)
        return true
    }

    func merged(with other: Self) -> Self {
        Self(earned: max(earned, other.earned), owned: owned.union(other.owned))
    }
}
