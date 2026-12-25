import CoreLocation
import Foundation
import SwiftUI
import WeatherKit
import UserNotifications

/// Turns a local hourly forecast into the 9:00 line. Precipitation gets a time and a nudge to walk before it.
enum WalkForecast {
    struct Hour: Equatable {
        var date: Date
        var fahrenheit: Double
        /// What it feels like in the sun. Heat lines use this, not the thermometer alone.
        var feelsLike: Double
        var precipChance: Int
        var snowInches: Double
        var code: Int
        var uvIndex: Int? = nil
        var events: Set<ChartWeather>? = nil

        var sky: Sky {
            if code >= 95 { return .storm }
            if snowInches >= 0.05 || (71...77).contains(code) || code == 85 || code == 86 { return .snow }
            if precipChance >= 40 || (51...67).contains(code) || (80...82).contains(code) { return .rain }
            return .clear
        }
    }

    enum Sky: Equatable {
        case clear, rain, snow, storm
    }

    enum ChartWeather: String, CaseIterable, Codable {
        case storm, freezingRain, hail, rain, snow, wind, fog, heat, cold, highUV, alert

        var presentation: (label: String, symbol: String, color: Color) {
            switch self {
            case .storm: ("Thunderstorms", "cloud.bolt.rain.fill", .purple)
            case .freezingRain: ("Freezing rain", "cloud.sleet.fill", .indigo)
            case .hail: ("Hail", "cloud.hail.fill", .pink)
            case .rain: ("Rain", "cloud.rain.fill", .blue)
            case .snow: ("Snow", "cloud.snow.fill", .cyan)
            case .wind: ("Strong winds", "wind", .yellow)
            case .fog: ("Fog", "cloud.fog.fill", .gray)
            case .heat: ("Extreme heat", "thermometer.sun.fill", .red)
            case .cold: ("Extreme cold", "thermometer.snowflake", .teal)
            case .highUV: ("UV 6+", "sun.max.fill", .orange)
            case .alert: ("Weather alert", "exclamationmark.triangle.fill", .yellow)
            }
        }

        var label: String { presentation.label }
        var symbol: String { presentation.symbol }
        var color: Color { presentation.color }
        var isPrecipitation: Bool {
            switch self {
            case .rain, .snow, .freezingRain, .hail: true
            default: false
            }
        }

        static let coldThresholdF = -20

        static func classify(_ condition: WeatherCondition, feels: Double, speed: Double,
                             gust: Double, uv: Int, precipitation: Precipitation? = nil,
                             wet: Bool = false) -> Set<Self> {
            var result = Set<Self>()
            switch condition {
            case .thunderstorms, .strongStorms, .isolatedThunderstorms, .scatteredThunderstorms:
                result.insert(.storm)
            case .freezingRain, .freezingDrizzle: result.insert(.freezingRain)
            case .hail: result.insert(.hail)
            case .wintryMix: result.formUnion([.rain, .snow])
            case .snow, .heavySnow, .flurries, .blowingSnow, .blizzard, .sunFlurries, .sleet: result.insert(.snow)
            case .rain, .heavyRain, .drizzle, .sunShowers: result.insert(.rain)
            case .foggy: result.insert(.fog)
            case .windy, .hurricane, .tropicalStorm: result.insert(.wind)
            case .hot: result.insert(.heat)
            default: break
            }
            if !result.contains(where: { $0.isPrecipitation }) {
                switch precipitation {
                case .some(.hail): result.insert(.hail)
                case .some(.snow), .some(.sleet): result.insert(.snow)
                case .some(.mixed): result.formUnion([.rain, .snow])
                case .some(.rain): result.insert(.rain)
                default: if wet { result.insert(.rain) }
                }
            }
            if feels >= 95 { result.insert(.heat) }
            if feels <= Double(coldThresholdF) { result.insert(.cold) }
            if speed >= 20 || gust >= 30 { result.insert(.wind) }
            if uv >= 6 { result.insert(.highUV) }
            return result
        }

        func includes(_ hour: Hour) -> Bool {
            // Re-evaluate cached hours that were classified under the old cutoff.
            if self != .cold, let events = hour.events { return events.contains(self) }
            switch self {
            case .rain: return hour.sky == .rain || hour.code == 68
            case .storm: return hour.sky == .storm
            case .snow: return hour.sky == .snow || hour.code == 68
            case .highUV: return (hour.uvIndex ?? 0) >= 6
            case .heat: return hour.feelsLike >= 95
            case .cold: return hour.feelsLike <= Double(Self.coldThresholdF)
            default: return false
            }
        }

        func intervals(in hours: [Hour], day: Range<Date>) -> [Range<Date>] {
            var intervals: [Range<Date>] = []
            for hour in hours.sorted(by: { $0.date < $1.date }) where includes(hour) {
                let start = max(day.lowerBound, hour.date)
                let end = min(day.upperBound, hour.date.addingTimeInterval(3600))
                guard start < end else { continue }
                if let last = intervals.last, start <= last.upperBound {
                    intervals[intervals.count - 1] = last.lowerBound..<max(last.upperBound, end)
                } else {
                    intervals.append(start..<end)
                }
            }
            return intervals
        }
    }

    struct Advisory: Codable {
        let source: String
        let summary: String
        let url: URL
        let expires: Date
    }

    enum ChartConditions {
        case loading, locationNeeded, locationDenied, unavailable, loaded([Hour], [Advisory])
    }

    @MainActor
    static func chartConditions(for day: Range<Date>, prompt: Bool, forceRefresh: Bool = false) async -> ChartConditions {
        if Calendar.current.isDateInToday(day.lowerBound),
           let forecast = await load(prompt: prompt, forceRefresh: forceRefresh) {
            let hours = forecast.hours.filter {
                $0.date < day.upperBound && $0.date.addingTimeInterval(3600) > day.lowerBound
            }
            if !hours.isEmpty { return .loaded(hours, forecast.alerts.filter { $0.expires > Date() }) }
        }
        switch WalkPlace.shared.authorizationStatus {
        case .notDetermined: return .locationNeeded
        case .denied, .restricted: return .locationDenied
        default: return .unavailable
        }
    }

    private struct Block {
        var hours: [Hour]
        var wet: Bool
        var sky: Sky
        var start: Date { hours[0].date }
        var end: Date { hours[hours.count - 1].date }
    }

    /// One sentence for the walking hours of a day, written as if it is 9:00 that morning.
    static func message(for hours: [Hour], heatAlert: Bool = false, calendar: Calendar = .current) -> String {
        let walk = hours
            .filter { (9...18).contains(calendar.component(.hour, from: $0.date)) }
            .sorted { $0.date < $1.date }
        guard walk.count >= 6 else { return WalkReminder.plainBody }
        let grouped = blocks(from: walk)
        let clearBlocks = grouped.filter { !$0.wet }
        let wetBlocks = grouped.filter(\.wet)

        if wetBlocks.isEmpty {
            if let heat = heatLine(walk, alert: heatAlert, calendar: calendar) {
                return heat
            }
            return dryDay(walk, calendar: calendar)
        }
        if let firstWet = wetBlocks.first, calendar.component(.hour, from: firstWet.start) > 9 {
            return beforePrecip(firstWet, calendar: calendar)
        }
        if clearBlocks.isEmpty {
            return soakedDay(walk)
        }
        return afterPrecip(wetBlocks[0], calendar: calendar)
    }

    /// Sentences for each upcoming day, keyed `yyyy-MM-dd` in the current calendar.
    @MainActor
    static func adviceByDay(prompt: Bool) async -> [String: String] {
        guard let forecast = await load(prompt: prompt) else { return [:] }
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: forecast.hours) { dayKey($0.date, calendar: calendar) }
        var advice: [String: String] = [:]
        for (key, hours) in grouped {
            advice[key] = message(for: hours, heatAlert: forecast.heatDays.contains(key), calendar: calendar)
        }
        return advice
    }

    private static func dryDay(_ hours: [Hour], calendar: Calendar) -> String {
        let average = hours.map(\.fahrenheit).reduce(0, +) / Double(hours.count)
        if average < 35 {
            return "Dry and cold today. A short walk is plenty."
        }
        let morning = hours.filter { calendar.component(.hour, from: $0.date) <= 11 }
        let afternoon = hours.filter { calendar.component(.hour, from: $0.date) >= 14 }
        if let morningAvg = mean(morning), let afternoonAvg = mean(afternoon) {
            if morningAvg < 42, afternoonAvg >= morningAvg + 8 {
                return "Cold this morning. It feels easier this afternoon."
            }
            if afternoonAvg >= 88, morningAvg <= 80 {
                return "The morning looks like the comfortable walk."
            }
        }
        if let window = nicestStretch(hours, calendar: calendar),
           window.score > meanComfort(hours) + 8 {
            return "The nicest stretch looks like \(window.phrase)."
        }
        return "Dry today. Morning or afternoon both look good."
    }

    /// A dry day that gets hot enough to move the walk, or an official heat alert.
    private static func heatLine(_ hours: [Hour], alert: Bool, calendar: Calendar) -> String? {
        func hot(_ hour: Hour) -> Bool { hour.feelsLike >= (alert ? 86 : 90) }
        let hits = hours.filter(hot)
        if hits.isEmpty {
            guard alert else { return nil }
            return "Heatwave warning today. Get your steps in early! 🥵"
        }
        if let first = hits.first, calendar.component(.hour, from: first.date) > 9 {
            let when = casualClock(first.date, calendar: calendar)
            if alert {
                return "Heatwave warning. Get your steps in before the \(when) heat! 🥵"
            }
            return "Get your steps in before the \(when) heat! 🥵"
        }
        if let later = hours.first(where: { !hot($0) && calendar.component(.hour, from: $0.date) >= 16 }) {
            let until = casualClock(later.date, calendar: calendar)
            if alert {
                return "Heatwave warning until \(until). Get your steps in after that! 🥵"
            }
            return "Hot until \(until). Get your steps in after that! 🥵"
        }
        if alert {
            return "Heatwave warning today. A short walk is plenty! 🥵"
        }
        return "Too hot today. A short walk is plenty! 🥵"
    }

    private static func beforePrecip(_ wet: Block, calendar: Calendar) -> String {
        let when = casualClock(wet.start, calendar: calendar)
        let name = eventName(for: wet.hours)
        return "Get your steps in before the \(when) \(name)! \(mark(for: wet.hours))"
    }

    private static func afterPrecip(_ wet: Block, calendar: Calendar) -> String {
        let until = casualClock(calendar.date(byAdding: .hour, value: 1, to: wet.end) ?? wet.end, calendar: calendar)
        let name = eventName(for: wet.hours)
        let lead = name.prefix(1).uppercased() + name.dropFirst()
        return "\(lead) until \(until). Get your steps in after that! \(mark(for: wet.hours))"
    }

    private static func soakedDay(_ hours: [Hour]) -> String {
        switch eventName(for: hours) {
        case "snow":
            return "Snow all day. A short walk whenever you feel like it! ❄️"
        case "storm":
            return "Storms all day. A short walk whenever it lets up! ⛈️"
        case "rain and snow":
            return "Rain and snow all day. A short walk whenever it lets up! 🌧️"
        default:
            return "Showers all day. A short walk whenever it lets up! 🌧️"
        }
    }

    private static func eventName(for hours: [Hour]) -> String {
        let skies = Set(hours.map(\.sky))
        if skies.contains(.storm) { return "storm" }
        if hours.contains(where: { $0.code == 68 }) || (skies.contains(.rain) && skies.contains(.snow)) {
            return "rain and snow"
        }
        if skies.contains(.snow) { return "snow" }
        return "shower"
    }

    private static func mark(for hours: [Hour]) -> String {
        let skies = Set(hours.map(\.sky))
        if skies.contains(.storm) { return "⛈️" }
        if skies.contains(.snow), !skies.contains(.rain), !hours.contains(where: { $0.code == 68 }) { return "❄️" }
        return "🌧️"
    }

    private static func blocks(from hours: [Hour]) -> [Block] {
        var result: [Block] = []
        for hour in hours {
            let wet = hour.sky != .clear
            if let last = result.indices.last, result[last].wet == wet {
                result[last].hours.append(hour)
                if wet { result[last].sky = dominant(result[last].hours) }
            } else {
                result.append(Block(hours: [hour], wet: wet, sky: wet ? hour.sky : .clear))
            }
        }
        return result
    }

    private static func dominant(_ hours: [Hour]) -> Sky {
        let skies = hours.map(\.sky)
        if skies.contains(.storm) { return .storm }
        if skies.contains(.snow) && skies.contains(.rain) { return .rain }
        if skies.contains(.snow) { return .snow }
        if skies.contains(.rain) { return .rain }
        return .clear
    }

    private static func nicestStretch(_ hours: [Hour], calendar: Calendar) -> (score: Double, phrase: String)? {
        var best: (score: Double, phrase: String)?
        for index in hours.indices.dropLast() {
            let next = hours[index + 1]
            let gap = next.date.timeIntervalSince(hours[index].date)
            guard gap > 3_000, gap < 5_000 else { continue }
            let pair = [hours[index], next]
            let score = (comfort(pair[0]) + comfort(pair[1])) / 2
            let phrase = span(Block(hours: pair, wet: false, sky: .clear), calendar: calendar)
            if best == nil || score > best!.score {
                best = (score, phrase)
            }
        }
        return best
    }

    private static func span(_ block: Block, calendar: Calendar) -> String {
        let startHour = calendar.component(.hour, from: block.start)
        let endHour = calendar.component(.hour, from: block.end)
        if startHour <= 9, endHour <= 11 { return "this morning" }
        if startHour <= 9, endHour >= 15 { return "most of the day" }
        if startHour >= 12, endHour >= 16 { return "this afternoon" }
        if startHour == endHour { return "around \(clock(block.start, calendar: calendar))" }
        let until = calendar.date(byAdding: .hour, value: 1, to: block.end) ?? block.end
        return "\(clock(block.start, calendar: calendar)) to \(clock(until, calendar: calendar))"
    }

    private static func comfort(_ hour: Hour) -> Double {
        var score = 100 - abs(hour.fahrenheit - 64)
        if hour.fahrenheit < 40 { score -= (40 - hour.fahrenheit) * 1.5 }
        if hour.fahrenheit > 85 { score -= (hour.fahrenheit - 85) * 1.5 }
        if hour.sky != .clear { score -= 40 }
        return score
    }

    private static func meanComfort(_ hours: [Hour]) -> Double {
        guard !hours.isEmpty else { return 0 }
        return hours.map(comfort).reduce(0, +) / Double(hours.count)
    }

    private static func mean(_ hours: [Hour]) -> Double? {
        guard !hours.isEmpty else { return nil }
        return hours.map(\.fahrenheit).reduce(0, +) / Double(hours.count)
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        if calendar.component(.hour, from: date) == 12 { return "noon" }
        return date.formatted(
            .dateTime
                .hour(.defaultDigits(amPM: .abbreviated))
                .locale(Locale.current)
        ).replacingOccurrences(of: "\u{202f}", with: " ")
    }

    /// "2pm" or "noon", the shape used in the precipitation nudge.
    private static func casualClock(_ date: Date, calendar: Calendar) -> String {
        if calendar.component(.hour, from: date) == 12 { return "noon" }
        let compact = date.formatted(
            .dateTime
                .hour(.defaultDigits(amPM: .abbreviated))
                .locale(Locale.current)
        )
        .replacingOccurrences(of: "\u{202f}", with: "")
        .replacingOccurrences(of: " ", with: "")
        .lowercased()
        if compact.allSatisfy(\.isNumber) {
            return "\(compact):00"
        }
        return compact
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static let cacheKey = "steps.weather.forecast"

    private struct Snapshot {
        var hours: [Hour]
        var heatDays: Set<String>
        var alerts: [Advisory]
    }

    private struct Cache: Codable {
        var fetchedAt: Date
        var hours: [StoredHour]
        var heatDays: [String]?
        var alerts: [Advisory]?
    }

    private struct StoredHour: Codable {
        var time: Date
        var tempF: Double
        var precip: Int
        var snowInches: Double
        var code: Int
        var feels: Double?
        var uvIndex: Int?
        var events: Set<ChartWeather>?
    }

    @MainActor
    static func backgroundRefresh() async -> Bool {
        await load(prompt: false, forceRefresh: true, background: true) != nil
    }

    @MainActor
    private static func load(prompt: Bool, forceRefresh: Bool = false, background: Bool = false) async -> Snapshot? {
        if !forceRefresh, let cached = readCache(),
           cached.heatDays != nil,
           cached.hours.first?.events != nil,
           Calendar.current.isDateInToday(cached.fetchedAt),
           Date().timeIntervalSince(cached.fetchedAt) < 30 * 60 {
            let saved = snapshot(from: cached)
            await WeatherWalkWarnings.update(hours: saved.hours)
            return saved
        }
        let fallback = forceRefresh ? nil : recentCache()
        let place = background ? WalkPlace.shared.backgroundCoordinate : await WalkPlace.shared.coordinate(prompt: prompt)
        guard let place, !Task.isCancelled else { return fallback }
        guard let fresh = await fetch(latitude: place.latitude, longitude: place.longitude) else { return fallback }
        guard !Task.isCancelled else { return fallback }
        let stored = Cache(
            fetchedAt: Date(),
            hours: fresh.hours.map {
                StoredHour(
                    time: $0.date,
                    tempF: $0.fahrenheit,
                    precip: $0.precipChance,
                    snowInches: $0.snowInches,
                    code: $0.code,
                    feels: $0.feelsLike,
                    uvIndex: $0.uvIndex, events: $0.events
                )
            },
            heatDays: Array(fresh.heatDays), alerts: fresh.alerts
        )
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        await WeatherWalkWarnings.update(hours: fresh.hours)
        return fresh
    }

    private static func hour(_ stored: StoredHour) -> Hour {
        Hour(
            date: stored.time,
            fahrenheit: stored.tempF,
            feelsLike: stored.feels ?? stored.tempF,
            precipChance: stored.precip,
            snowInches: stored.snowInches,
            code: stored.code,
            uvIndex: stored.uvIndex, events: stored.events
        )
    }

    private static func snapshot(from cached: Cache) -> Snapshot {
        Snapshot(hours: cached.hours.map(hour), heatDays: Set(cached.heatDays ?? []), alerts: cached.alerts ?? [])
    }

    private static func readCache() -> Cache? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(Cache.self, from: data)
    }

    /// Yesterday's forecast is still a fair guide. Older than that, leave the reminder plain.
    private static func recentCache() -> Snapshot? {
        guard let cached = readCache(),
              cached.heatDays != nil,
              Date().timeIntervalSince(cached.fetchedAt) < 24 * 60 * 60 else { return nil }
        return snapshot(from: cached)
    }

    private static func fetch(latitude: Double, longitude: Double) async -> Snapshot? {
        let place = CLLocation(latitude: latitude, longitude: longitude)
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return nil }
        do {
            let fetched = try await WeatherService.shared.weather(
                for: place,
                including: .hourly(startDate: start, endDate: end),
                .alerts, .current
            )
            let alerts = (fetched.1 ?? []).filter { $0.metadata.expirationDate > Date() }.map {
                Advisory(source: $0.source, summary: $0.summary, url: $0.detailsURL, expires: $0.metadata.expirationDate)
            }
            let current = fetched.2
            var kinds = ChartWeather.classify(current.condition,
                feels: current.apparentTemperature.converted(to: .fahrenheit).value,
                speed: current.wind.speed.converted(to: .milesPerHour).value,
                gust: current.wind.gust?.converted(to: .milesPerHour).value ?? 0,
                uv: current.uvIndex.value, wet: current.precipitationIntensity.value > 0)
            if !Task.isCancelled {
                var observed = kinds
                if !alerts.isEmpty { observed.insert(.alert) }
                await StationHistory.shared.recordCurrent(observed, at: current.date)
            }
            var hours = fetched.0.forecast.map(hour(from:))
            if let i = hours.firstIndex(where: { $0.date <= current.date && current.date < $0.date.addingTimeInterval(3600) }) {
                kinds.formUnion(hours[i].events ?? [])
                hours[i].events = kinds
            }
            return Snapshot(hours: hours, heatDays: heatDays(from: fetched.1 ?? []), alerts: alerts)
        } catch {
            // Attribution can succeed while hourly is denied or offline. Keep any recent cache.
            return nil
        }
    }

    private static func heatDays(from alerts: [WeatherAlert], calendar: Calendar = .current) -> Set<String> {
        var days: Set<String> = []
        for alert in alerts where alert.summary.localizedCaseInsensitiveContains("heat") {
            var day = calendar.startOfDay(for: alert.metadata.date)
            let last = calendar.startOfDay(for: alert.metadata.expirationDate)
            while day <= last {
                days.insert(dayKey(day, calendar: calendar))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return days
    }

    private static func hour(from sample: HourWeather) -> Hour {
        let code = conditionCode(sample)
        let chance = Int((sample.precipitationChance * 100).rounded())
        let snow: Double
        if #available(iOS 18.0, *) {
            snow = sample.snowfallAmount.converted(to: .inches).value
        } else {
            snow = 0
        }
        return Hour(
            date: sample.date,
            fahrenheit: sample.temperature.converted(to: .fahrenheit).value,
            feelsLike: sample.apparentTemperature.converted(to: .fahrenheit).value,
            precipChance: code == 0 ? chance : max(chance, 40),
            snowInches: snow,
            code: code,
            uvIndex: sample.uvIndex.value,
            events: ChartWeather.classify(sample.condition,
                feels: sample.apparentTemperature.converted(to: .fahrenheit).value,
                speed: sample.wind.speed.converted(to: .milesPerHour).value,
                gust: sample.wind.gust?.converted(to: .milesPerHour).value ?? 0,
                uv: sample.uvIndex.value, precipitation: sample.precipitation, wet: chance >= 40)
                .union(snow >= 0.05 ? [.snow] : [])
        )
    }

    /// Weather codes the sentence builder already understands. 68 means rain mixed with snow.
    private static func conditionCode(_ sample: HourWeather) -> Int {
        switch sample.condition {
        case .thunderstorms, .strongStorms, .isolatedThunderstorms, .scatteredThunderstorms, .hurricane, .tropicalStorm:
            return 95
        case .wintryMix:
            return 68
        case .snow, .heavySnow, .flurries, .blowingSnow, .blizzard, .sunFlurries, .sleet, .hail, .freezingDrizzle, .freezingRain:
            return 71
        case .rain, .heavyRain, .drizzle, .sunShowers:
            return 61
        default:
            switch sample.precipitation {
            case .hail, .sleet, .snow:
                return 71
            case .mixed:
                return 68
            case .rain:
                return 61
            case .none:
                return sample.precipitationChance >= 0.4 ? 61 : 0
            @unknown default:
                return sample.precipitationChance >= 0.4 ? 61 : 0
            }
        }
    }
}

@MainActor
enum WeatherWalkWarnings {
    static let enabledKey = "steps.weather.walkWarnings"
    private static let prefix = "steps.walk.weather."
    private static var revision = 0

    static func update(hours: [WalkForecast.Hour]) async {
        revision += 1
        let current = revision
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
        let settings = await center.notificationSettings()
        guard revision == current else { return }
        let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        let permitted = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        let now = Date()
        let horizon = now.addingTimeInterval(48 * 3600)
        var events: [Date: [String]] = [:]
        if enabled && permitted {
            let bounds = Calendar.current.startOfDay(for: now)..<horizon
            for kind in [WalkForecast.ChartWeather.rain, .snow, .highUV] {
                for interval in kind.intervals(in: hours, day: bounds) {
                    guard interval.lowerBound > now else { continue }
                    let name = kind == .highUV ? "high UV" : kind.label.lowercased()
                    events[interval.lowerBound, default: []].append(name)
                }
            }
        }
        var requests: [UNNotificationRequest] = []
        for (start, kinds) in events.sorted(by: { $0.key < $1.key }) {
            let eventID = prefix + String(Int(start.timeIntervalSince1970))
            for minutes in [30, 15] {
                let fire = start.addingTimeInterval(-Double(minutes * 60))
                guard fire > now else { continue }
                let lastChance = minutes == 15
                let id = lastChance ? eventID + ".lastChance" : eventID
                let content = UNMutableNotificationContent()
                content.title = lastChance ? "LAST CHANCE!" : "Time for a walk?"
                let weather = kinds.joined(separator: " and ")
                let time = start.formatted(date: .omitted, time: .shortened)
                content.body = "Go for a walk now. Forecast: \(weather) around \(time)."
                content.sound = .default
                requests.append(request(id: id, content: content, fire: fire))
            }
        }
        if enabled && permitted {
            requests += clearingRequests(hours: hours, now: now, horizon: horizon)
        }
        let wanted = Set(requests.map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { !wanted.contains($0) })
        for request in requests {
            guard revision == current else { return }
            if pending.contains(where: { $0.identifier == request.identifier && $0.content.body == request.content.body }) { continue }
            do {
                try await center.add(request)
            } catch {
                NSLog("Weather notification scheduling failed: %@", error.localizedDescription)
            }
        }
    }

    static func clearingRequests(hours: [WalkForecast.Hour], now: Date, horizon: Date) -> [UNNotificationRequest] {
        let sorted = hours.sorted { $0.date < $1.date }
        var requests: [UNNotificationRequest] = []
        for (previous, next) in zip(sorted, sorted.dropFirst()) {
            let end = next.date
            guard end > now, end <= horizon, end.timeIntervalSince(previous.date) == 3600 else { continue }
            let kinds = WalkForecast.ChartWeather.allCases
            guard !kinds.contains(where: { $0.includes(next) }) else { continue }
            let ending = kinds.filter { $0.includes(previous) }
            guard ending.contains(where: { $0 == .rain || $0 == .snow || $0 == .highUV }) else { continue }

            let subject: String
            switch ending {
            case [.rain]: subject = "Rain"
            case [.snow]: subject = "Snow"
            case [.highUV]: subject = "High UV"
            default: subject = "Rough weather"
            }
            let precipitationOnly = ending == [.rain] || ending == [.snow]
            let verb = precipitationOnly ? "stop" : "ease"
            let past = precipitationOnly ? "stopped" : "eased"
            let time = end.formatted(date: .omitted, time: .shortened)
            for minutes in [30, 0] {
                let fire = end.addingTimeInterval(-Double(minutes * 60))
                guard fire > now else { continue }
                let content = UNMutableNotificationContent()
                if minutes == 30 {
                    content.title = "\(subject) should \(verb) in 30 minutes"
                    content.body = "Plan your walk for around \(time), when the forecast clears."
                } else {
                    content.title = "Time to get outside!"
                    content.body = "\(subject) should have \(past) by now. Head out for a walk."
                }
                content.sound = .default
                let id = prefix + "clear.\(Int(end.timeIntervalSince1970)).\(minutes)"
                requests.append(request(id: id, content: content, fire: fire))
            }
        }
        return requests
    }

    private static func request(id: String, content: UNNotificationContent, fire: Date) -> UNNotificationRequest {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}

/// Apple requires this mark wherever WeatherKit data is shown.
struct WeatherCredit: View {
    @State private var mark: URL?
    @State private var legal = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!

    var body: some View {
        Link(destination: legal) {
            if let mark {
                AsyncImage(url: mark) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else {
                        creditText
                    }
                }
                .frame(width: 110, height: 18, alignment: .leading)
            } else {
                creditText
            }
        }
        .accessibilityLabel("Apple Weather")
        .task {
            guard let attribution = try? await WeatherService.shared.attribution else { return }
            mark = attribution.combinedMarkDarkURL
            legal = attribution.legalPageURL
        }
    }

    private var creditText: some View {
        Text("\u{F8FF} Weather")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.55))
    }
}

@MainActor
final class WalkPlace: NSObject, CLLocationManagerDelegate {
    static let shared = WalkPlace()

    private let manager = CLLocationManager()
    private var fixContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var fixTimeout: Task<Void, Never>?
    private var authContinuations: [CheckedContinuation<CLAuthorizationStatus, Never>] = []

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
    private let latKey = "steps.weather.lat"
    private let lonKey = "steps.weather.lon"
    private let locatedKey = "steps.weather.locatedAt"

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var backgroundCoordinate: CLLocationCoordinate2D? {
        guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse else { return nil }
        return cachedCoordinate(maxAge: 24 * 60 * 60)
    }

    func coordinate(prompt: Bool) async -> CLLocationCoordinate2D? {
        if let cached = cachedCoordinate(maxAge: 6 * 60 * 60) {
            return cached
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return await freshFix() ?? cachedCoordinate(maxAge: 14 * 24 * 60 * 60)
        case .notDetermined:
            guard prompt else { return cachedCoordinate(maxAge: 14 * 24 * 60 * 60) }
            let status = await requestAuthorization()
            guard status == .authorizedAlways || status == .authorizedWhenInUse else { return nil }
            return await freshFix()
        default:
            return cachedCoordinate(maxAge: 14 * 24 * 60 * 60)
        }
    }

    private func freshFix() async -> CLLocationCoordinate2D? {
        guard let fix = await requestFix() else { return nil }
        let defaults = UserDefaults.standard
        defaults.set(fix.coordinate.latitude, forKey: latKey)
        defaults.set(fix.coordinate.longitude, forKey: lonKey)
        defaults.set(Date(), forKey: locatedKey)
        return fix.coordinate
    }

    private func cachedCoordinate(maxAge: TimeInterval) -> CLLocationCoordinate2D? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: latKey) != nil, defaults.object(forKey: lonKey) != nil else { return nil }
        if let saved = defaults.object(forKey: locatedKey) as? Date, Date().timeIntervalSince(saved) > maxAge {
            return nil
        }
        return CLLocationCoordinate2D(latitude: defaults.double(forKey: latKey), longitude: defaults.double(forKey: lonKey))
    }

    private func requestAuthorization() async -> CLAuthorizationStatus {
        await withCheckedContinuation { continuation in
            authContinuations.append(continuation)
            if authContinuations.count == 1 { manager.requestWhenInUseAuthorization() }
        }
    }

    private func requestFix() async -> CLLocation? {
        await withCheckedContinuation { continuation in
            fixContinuations.append(continuation)
            guard fixContinuations.count == 1 else { return }
            manager.requestLocation()
            fixTimeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                self.resumeFix(nil)
            }
        }
    }

    private func resumeFix(_ location: CLLocation?) {
        fixTimeout?.cancel()
        fixTimeout = nil
        let continuations = fixContinuations
        fixContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: location)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard status != .notDetermined else { return }
            let continuations = self.authContinuations
            self.authContinuations.removeAll()
            for continuation in continuations {
                continuation.resume(returning: status)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in
            self.resumeFix(location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.resumeFix(nil)
        }
    }
}
