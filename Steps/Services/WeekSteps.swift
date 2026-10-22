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

enum WeekSteps {
    @MainActor
    static func fetch(countAll: Bool, todaySteps: Int?) async -> [DaySteps] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -6, to: today) else { return placeholder() }
        var totals: [Date: Int] = [:]
        if countAll, HealthKitService.isAvailable {
            let health = HealthKitService()
            _ = await health.requestReadAccess()
            let end = calendar.date(byAdding: .day, value: 1, to: today) ?? Date()
            totals = await health.dailyStepCounts(from: start, to: end)
        }
        if totals.isEmpty {
            totals = await PedometerService.dailyStepCounts()
        }
        if let todaySteps {
            totals[today] = todaySteps
        }
        return days(ending: today, totals: totals)
    }

    static func sample(todaySteps: Int, today: Date = Date()) -> [DaySteps] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: today)
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -6 + offset, to: start) else { return nil }
            if offset == 6 { return DaySteps(date: date, steps: todaySteps) }
            let seed = Int(date.timeIntervalSince1970 / 86_400)
            return DaySteps(date: date, steps: 4_000 + abs(seed &* 47) % 12_000)
        }
    }

    static func placeholder(today: Date = Date()) -> [DaySteps] {
        days(ending: Calendar.current.startOfDay(for: today), totals: [:])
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

    private static func days(ending today: Date, totals: [Date: Int]) -> [DaySteps] {
        let calendar = Calendar.current
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -6 + offset, to: today) else { return nil }
            return DaySteps(date: date, steps: totals[date] ?? 0)
        }
    }

    private static func dayKey(_ date: Date) -> String {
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

    private static func date(from key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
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
