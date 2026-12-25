import Foundation

/// A walking-day classification, joined to the existing step history by local date.
/// Never save locations, hourly readings or a second copy of the user's steps.
struct WalkingWeather: Codable, Equatable {
    struct Window: Codable, Equatable {
        let kind: WalkForecast.ChartWeather
        let start: Date
        let end: Date

        var label: String {
            let calendar = Calendar.current
            let a = calendar.component(.hour, from: start)
            let b = calendar.component(.hour, from: end)
            func time(_ date: Date, _ h: Int, suffix: Bool) -> String {
                let m = calendar.component(.minute, from: date)
                let minutes = m == 0 ? "" : String(format: ":%02d", m)
                return String(h % 12 == 0 ? 12 : h % 12) + minutes + (suffix ? (h < 12 ? " AM" : " PM") : "")
            }
            let first = time(start, a, suffix: (a < 12) != (b < 12))
            let last = calendar.isDate(start, inSameDayAs: end) ? time(end, b, suffix: true) : "midnight"
            return "\(kind.label) \(first)–\(last)"
        }
    }

    // Keep older clients able to decode the same private record.
    private let legacyWindows: [Window]
    private let additionalWindows: [Window]?
    private enum CodingKeys: String, CodingKey {
        case legacyWindows = "windows", additionalWindows, missingHours, sampledHours
    }

    var windows: [Window] {
        (legacyWindows + (additionalWindows ?? [])).sorted {
            $0.start == $1.start ? $0.kind.rawValue < $1.kind.rawValue : $0.start < $1.start
        }
    }

    init(windows: [Window], missingHours: Int, sampledHours: UInt32? = nil) {
        let original: Set<WalkForecast.ChartWeather> = [.rain, .snow, .highUV]
        legacyWindows = windows.filter { original.contains($0.kind) }
        let extra = windows.filter { !original.contains($0.kind) }
        additionalWindows = extra.isEmpty ? nil : extra
        self.missingHours = missingHours
        self.sampledHours = sampledHours
    }

    let missingHours: Int
    // A bit per sampled hour, including repeated hours on the fall clock change.
    // Older station records have no mask.
    var sampledHours: UInt32? = nil

    static func recording(_ kinds: Set<WalkForecast.ChartWeather>, at date: Date,
                          previous: Self?, calendar: Calendar) -> Self? {
        guard let day = calendar.dateInterval(of: .day, for: date),
              let hour = calendar.dateInterval(of: .hour, for: date) else { return nil }
        let index = Int(hour.start.timeIntervalSince(day.start) / 3600)
        let count = Int(ceil(day.duration / 3600))
        guard (0..<count).contains(index), count <= 32 else { return nil }
        let mask = (previous?.sampledHours ?? 0) | (UInt32(1) << index)
        var windows = previous?.windows ?? []
        for kind in kinds {
            windows.append(Window(kind: kind, start: max(day.start, hour.start), end: min(hour.end, day.end)))
        }
        return Self(windows: coalesce(windows), missingHours: count - mask.nonzeroBitCount, sampledHours: mask)
    }

    func combined(with other: Self) -> Self {
        guard let a = sampledHours, let b = other.sampledHours else { return self }
        let total = max(missingHours + a.nonzeroBitCount, other.missingHours + b.nonzeroBitCount)
        let mask = a | b
        return Self(windows: Self.coalesce(windows + other.windows),
                    missingHours: max(0, total - mask.nonzeroBitCount), sampledHours: mask)
    }

    private static func coalesce(_ windows: [Window]) -> [Window] {
        var merged: [Window] = []
        for kind in WalkForecast.ChartWeather.allCases {
            for item in windows.filter({ $0.kind == kind }).sorted(by: { $0.start < $1.start }) {
                if let last = merged.last, last.kind == kind, item.start <= last.end {
                    merged[merged.count - 1] = Window(kind: kind, start: last.start, end: max(item.end, last.end))
                } else {
                    merged.append(item)
                }
            }
        }
        return merged.sorted { $0.start < $1.start }
    }

    var isWet: Bool { windows.contains { $0.kind.isPrecipitation } }
    var label: String {
        let text = windows.isEmpty ? (sampledHours == nil ? "No rain or snow reported" : "No significant conditions recorded") : windows.map(\.label).joined(separator: " · ")
        return missingHours > 0 ? text + " · Partial" : text
    }
    var symbol: String {
        let kinds = Set(windows.map(\.kind))
        if kinds.contains(.alert) { return WalkForecast.ChartWeather.alert.symbol }
        return WalkForecast.ChartWeather.allCases.first(where: kinds.contains)?.symbol ?? "cloud.sun"
    }

    typealias Journal = [String: WalkingWeather]

    struct Entry: Identifiable {
        let day: DaySteps
        let condition: WalkingWeather
        var id: Date { day.date }
    }

    struct Summary {
        let entries: [Entry]
        let dry: [Int]
        let wet: [Int]

        init(days: [DaySteps], journal: Journal, now: Date = Date()) {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: now)
            let first = calendar.date(byAdding: .day, value: 1 - WeekSteps.historyDays, to: today) ?? today
            var seen = Set<String>()
            entries = days.sorted { $0.date > $1.date }.compactMap { day in
                let key = WalkForecast.dayKey(day.date)
                guard day.date >= first, day.date < today, day.steps > 0, StepGoal.possible(day.steps),
                      let condition = journal[key], seen.insert(key).inserted else { return nil }
                return Entry(day: day, condition: condition)
            }
            dry = entries.filter { !$0.condition.isWet && $0.condition.missingHours == 0 }.map { $0.day.steps }
            wet = entries.filter { $0.condition.isWet }.map { $0.day.steps }
        }

        func steps(for kind: WalkForecast.ChartWeather) -> [Int] {
            entries.compactMap { entry in
                entry.condition.windows.contains { $0.kind == kind } ? entry.day.steps : nil
            }
        }

        func comparison(for kind: WalkForecast.ChartWeather) -> String? {
            let values = steps(for: kind)
            let others = entries.compactMap { entry -> Int? in
                let day = entry.condition
                guard day.sampledHours != nil, day.missingHours == 0,
                      !day.windows.contains(where: { $0.kind == kind }) else { return nil }
                return entry.day.steps
            }
            guard values.count >= 3, others.count >= 3,
                  let a = Self.mean(values), let b = Self.mean(others) else { return nil }
            let gap = abs(a - b)
            if gap <= max(a, b) / 20 { return "Within 5% of days without this condition." }
            return "\(gap.formatted()) \(a > b ? "more" : "fewer") steps than on days without this condition."
        }

        static func mean(_ values: [Int]) -> Int? {
            guard !values.isEmpty else { return nil }
            return Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        }

        var insight: String {
            guard dry.count >= 3, wet.count >= 3,
                  let d = Self.mean(dry), let w = Self.mean(wet) else {
                return "Compare your steps after 3 dry days and 3 days with precipitation reported."
            }
            let gap = abs(d - w)
            if gap <= max(d, w) / 20 {
                return "Your averages are within 5% of each other. You’re keeping a steady pace in different weather."
            }
            if w > d {
                return "You averaged \(gap.formatted()) more steps on days with precipitation reported. What helped you keep moving?"
            }
            return "You averaged \(gap.formatted()) more steps on dry days. Next rainy day, try a short indoor walk after lunch."
        }
    }
}
