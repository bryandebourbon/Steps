import Foundation

struct DaySteps: Identifiable, Hashable {
    var date: Date
    var steps: Int
    var id: Date { date }
}

struct MemberProfile: Identifiable, Hashable {
    var recordName: String
    var code: String
    var name: String
    var email: String
    var goal: Int
    var days: [DaySteps]

    var id: String { recordName }

    var listTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return email
    }

    static func from(recordName: String, fields: AccountFields) -> MemberProfile? {
        let code = FriendCode.normalize(fields.code)
            ?? FriendCode.normalize(recordName.replacingOccurrences(of: "account-", with: ""))
        guard let code else { return nil }
        let name = fields.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = fields.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || !email.isEmpty else { return nil }
        return MemberProfile(
            recordName: recordName,
            code: code,
            name: name,
            email: email,
            goal: fields.goal,
            days: WeekSteps.decode(fields.week)
        )
    }
}

struct AccountFields {
    var name: String
    var email: String
    var code: String
    var goal: Int
    var week: String
}

struct MemberDirectory {
    var members: [MemberProfile]
    var failed: Bool
}

enum ChartHistory {
    static func encode(_ days: [String: String]) -> String {
        days.keys.sorted().compactMap { key in
            guard let curve = days[key], !curve.isEmpty else { return nil }
            return "\(key)=\(curve)"
        }.joined(separator: ";")
    }

    static func decode(_ raw: String) -> [String: String] {
        var days: [String: String] = [:]
        for part in raw.split(separator: ";") where !part.isEmpty {
            let bits = part.split(separator: "=", maxSplits: 1)
            guard bits.count == 2 else { continue }
            days[String(bits[0])] = String(bits[1])
        }
        return days
    }
}

enum WeekSteps {
    static let historyDays = 31 // Today plus 30 completed days.

    /// Today’s count, kept with the saved week so the widget can draw without asking Health again.
    static func rememberToday(_ steps: Int) {
        guard steps > 0, StepGoal.possible(steps) else { return }
        let today = Calendar.current.startOfDay(for: Date())
        var stored = WeekTotalsCache.load()
        let key = dayKey(today)
        let held = stored[key] ?? 0
        if StepGoal.possible(held), steps <= held { return }
        stored[key] = steps
        WeekTotalsCache.save(stored, today: today)
    }

    /// The last saved week, with no sensor read. Finished days stay here between launches.
    static func cached(length: Int = 7) -> [DaySteps] {
        let today = Calendar.current.startOfDay(for: Date())
        return days(ending: today, totals: WeekTotalsCache.dates(WeekTotalsCache.load()), length: max(length, 1))
    }

    @MainActor
    static func fetch(countAll: Bool, todaySteps: Int?, length: Int = 7) async -> [DaySteps] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let span = max(length, 1)
        guard let start = calendar.date(byAdding: .day, value: -(span - 1), to: today) else {
            return placeholder(length: span)
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var stored = WeekTotalsCache.load()
        // Finished days do not change. Read them once, then only refresh yesterday and today.
        let queryFrom = WeekTotalsCache.covers(stored, from: start, until: yesterday) ? yesterday : start
        var fresh: [Date: Int] = [:]
        if countAll, HealthKitService.isAvailable {
            let health = HealthKitService()
            _ = await health.requestReadAccess()
            let end = calendar.date(byAdding: .day, value: 1, to: today) ?? Date()
            if let healthTotals = await health.dailyStepCounts(from: queryFrom, to: end) {
                fresh = healthTotals
            }
        }
        if fresh.isEmpty {
            let pedometer = await PedometerService.dailyStepCounts()
            for (date, steps) in pedometer {
                let day = calendar.startOfDay(for: date)
                guard day >= yesterday else { continue }
                fresh[day] = max(fresh[day] ?? 0, steps)
            }
        }
        stored = WeekTotalsCache.merge(stored, fresh: fresh)
        if let todaySteps, todaySteps > 0, StepGoal.possible(todaySteps) {
            let key = dayKey(today)
            let held = stored[key] ?? 0
            if !StepGoal.possible(held) || todaySteps > held {
                stored[key] = todaySteps
            }
        }
        WeekTotalsCache.save(stored, today: today)
        return days(ending: today, totals: WeekTotalsCache.dates(stored), length: span)
    }

    static func sample(todaySteps: Int, today: Date = Date(), length: Int = 7) -> [DaySteps] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: today)
        let span = max(length, 1)
        return (0..<span).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -(span - 1) + offset, to: start) else { return nil }
            if offset == span - 1 { return DaySteps(date: date, steps: todaySteps) }
            let seed = Int(date.timeIntervalSince1970 / 86_400)
            return DaySteps(date: date, steps: 4_000 + abs(seed &* 47) % 12_000)
        }
    }

    static func placeholder(today: Date = Date(), length: Int = 7) -> [DaySteps] {
        days(ending: Calendar.current.startOfDay(for: today), totals: [:], length: length)
    }

    static func encode(_ days: [DaySteps]) -> String {
        days.map { "\(dayKey($0.date)):\($0.steps)" }.joined(separator: ",")
    }

    static func decode(_ raw: String) -> [DaySteps] {
        raw.split(separator: ",").compactMap { part in
            let bits = part.split(separator: ":", maxSplits: 1)
            guard bits.count == 2, let steps = Int(bits[1]), let date = date(from: String(bits[0])) else { return nil }
            return DaySteps(date: date, steps: max(0, steps))
        }
        .sorted { $0.date < $1.date }
    }

    private static func days(ending today: Date, totals: [Date: Int], length: Int = 7) -> [DaySteps] {
        let calendar = Calendar.current
        let span = max(length, 1)
        return (0..<span).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -(span - 1) + offset, to: today) else { return nil }
            return DaySteps(date: date, steps: totals[date] ?? 0)
        }
    }

    fileprivate static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Signed-in profile packed into the existing Walker `samples` string.
    /// Production CloudKit rejects new record types, and the step decoder ignores this token.
    enum AccountBlob {
        static let marker = "#A#"

        struct Payload: Codable {
            var email: String = ""
            var userID: String = ""
            var goal: Int = 0
            var week: String = ""
            var photo: Data?
            /// Photos this account set for friends, keyed by their code. Kept in this JSON so no new CloudKit field is required.
            var friendPhotos: [String: Data]?
            /// Seven days of `yyyy-MM-dd=minute:steps,...` curves, joined by `;`.
            var history: String?
        }

        static func steps(from samples: String?) -> String {
            guard let samples else { return "" }
            return samples
                .split(separator: ",")
                .filter { !$0.hasPrefix(marker) }
                .joined(separator: ",")
        }

        static func payload(from samples: String?) -> Payload? {
            guard let samples,
                  let part = samples.split(separator: ",").first(where: { $0.hasPrefix(marker) }) else { return nil }
            let encoded = String(part.dropFirst(marker.count))
            guard let data = Data(base64URLEncoded: encoded) else { return nil }
            return try? JSONDecoder().decode(Payload.self, from: data)
        }

        static func compose(steps: String, payload: Payload?) -> String {
            let body = Self.steps(from: steps)
            guard let payload, let data = try? JSONEncoder().encode(payload) else { return body }
            let token = marker + data.base64URLEncodedString()
            return body.isEmpty ? token : body + "," + token
        }
    }

    fileprivate static func date(from key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }
}

/// Finished days live in the app group. A later Health read can raise a day, and a failed read cannot zero it.
private enum WeekTotalsCache {
    static let key = "steps.week.totals"
    private static let suite = "group.com.bryandebourbon.steps"

    static func load() -> [String: Int] {
        guard let data = UserDefaults(suiteName: suite)?.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return stored
    }

    static func save(_ days: [String: Int], today: Date) {
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -40, to: calendar.startOfDay(for: today)) ?? today
        let kept = days.filter { key, steps in
            guard StepGoal.possible(steps), let date = WeekSteps.date(from: key) else { return false }
            return date >= cutoff
        }
        guard let data = try? JSONEncoder().encode(kept),
              let defaults = UserDefaults(suiteName: suite) else { return }
        defaults.set(data, forKey: key)
        defaults.synchronize()
    }

    static func dates(_ stored: [String: Int]) -> [Date: Int] {
        var totals: [Date: Int] = [:]
        for (key, steps) in stored {
            guard let date = WeekSteps.date(from: key) else { continue }
            let day = Calendar.current.startOfDay(for: date)
            totals[day] = max(totals[day] ?? 0, steps)
        }
        return totals
    }

    /// True when every day from `start` up to, but not including, `end` is already stored.
    static func covers(_ stored: [String: Int], from start: Date, until end: Date) -> Bool {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: start)
        let stop = calendar.startOfDay(for: end)
        while day < stop {
            if stored[WeekSteps.dayKey(day)] == nil { return false }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
            day = next
        }
        return true
    }

    static func merge(_ stored: [String: Int], fresh: [Date: Int]) -> [String: Int] {
        var result = stored
        let calendar = Calendar.current
        for (date, steps) in fresh {
            guard StepGoal.possible(steps) else { continue }
            let key = WeekSteps.dayKey(calendar.startOfDay(for: date))
            let held = result[key]
            if let held, !StepGoal.possible(held) {
                result[key] = steps
            } else if steps > (held ?? -1) {
                result[key] = steps
            } else if held == nil {
                result[key] = steps
            }
        }
        return result
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded string: String) {
        var encoded = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = encoded.count % 4
        if remainder > 0 {
            encoded += String(repeating: "=", count: 4 - remainder)
        }
        self.init(base64Encoded: encoded)
    }
}
