import CoreLocation
import Foundation
import SwiftUI
import WeatherKit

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
    }

    private struct Cache: Codable {
        var fetchedAt: Date
        var hours: [StoredHour]
        var heatDays: [String]?
    }

    private struct StoredHour: Codable {
        var time: Date
        var tempF: Double
        var precip: Int
        var snowInches: Double
        var code: Int
        var feels: Double?
    }

    @MainActor
    private static func load(prompt: Bool) async -> Snapshot? {
        if let cached = readCache(),
           cached.heatDays != nil,
           Date().timeIntervalSince(cached.fetchedAt) < 3 * 60 * 60 {
            return snapshot(from: cached)
        }
        let fallback = recentCache()
        guard let place = await WalkPlace.shared.coordinate(prompt: prompt) else { return fallback }
        guard let fresh = await fetch(latitude: place.latitude, longitude: place.longitude) else { return fallback }
        let stored = Cache(
            fetchedAt: Date(),
            hours: fresh.hours.map {
                StoredHour(
                    time: $0.date,
                    tempF: $0.fahrenheit,
                    precip: $0.precipChance,
                    snowInches: $0.snowInches,
                    code: $0.code,
                    feels: $0.feelsLike
                )
            },
            heatDays: Array(fresh.heatDays)
        )
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        return fresh
    }

    private static func hour(_ stored: StoredHour) -> Hour {
        Hour(
            date: stored.time,
            fahrenheit: stored.tempF,
            feelsLike: stored.feels ?? stored.tempF,
            precipChance: stored.precip,
            snowInches: stored.snowInches,
            code: stored.code
        )
    }

    private static func snapshot(from cached: Cache) -> Snapshot {
        Snapshot(hours: cached.hours.map(hour), heatDays: Set(cached.heatDays ?? []))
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
        let start = Date()
        guard let end = Calendar.current.date(byAdding: .day, value: 7, to: start) else { return nil }
        guard let fetched = try? await WeatherService.shared.weather(
            for: place,
            including: .hourly(startDate: start, endDate: end),
            .alerts
        ) else { return nil }
        return Snapshot(
            hours: fetched.0.forecast.map(hour(from:)),
            heatDays: heatDays(from: fetched.1 ?? [])
        )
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
            code: code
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
    private var fixContinuation: CheckedContinuation<CLLocation?, Never>?
    private var authContinuation: CheckedContinuation<CLAuthorizationStatus, Never>?
    private let latKey = "steps.weather.lat"
    private let lonKey = "steps.weather.lon"
    private let locatedKey = "steps.weather.locatedAt"

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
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
            authContinuation = continuation
            manager.requestWhenInUseAuthorization()
        }
    }

    private func requestFix() async -> CLLocation? {
        await withCheckedContinuation { continuation in
            fixContinuation = continuation
            manager.requestLocation()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                self.resumeFix(nil)
            }
        }
    }

    private func resumeFix(_ location: CLLocation?) {
        guard let fixContinuation else { return }
        self.fixContinuation = nil
        fixContinuation.resume(returning: location)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard let authContinuation = self.authContinuation, status != .notDetermined else { return }
            self.authContinuation = nil
            authContinuation.resume(returning: status)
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
