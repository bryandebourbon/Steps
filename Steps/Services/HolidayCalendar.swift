import CoreLocation
import Foundation

/// Public holidays for the weather location's region. Dates are local calendar days.
enum HolidayCalendar {
    struct Region: Equatable {
        var country: String
        var area: String?
    }

    static func region() async -> Region {
        if let coordinate = await WalkPlace.shared.coordinate(prompt: false) {
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            if let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first,
               let country = mark.isoCountryCode, !country.isEmpty {
                return Region(country: country.uppercased(), area: mark.administrativeArea)
            }
        }
        let fallback = Locale.current.region?.identifier ?? "US"
        return Region(country: fallback.uppercased(), area: nil)
    }

    static func holidays(in year: Int, region: Region) -> [Date] {
        let calendar = Calendar(identifier: .gregorian)
        let days = dates(in: year, region: region, calendar: calendar)
        return Array(Set(days)).sorted()
    }

    private static func dates(in year: Int, region: Region, calendar: Calendar) -> [Date] {
        switch region.country {
        case "US": us(year, calendar)
        case "CA": canada(year, calendar)
        case "GB": britain(year, calendar)
        case "AU": australia(year, region.area, calendar)
        case "NZ": newZealand(year, calendar)
        case "IE": ireland(year, calendar)
        case "FR": france(year, calendar)
        case "DE": germany(year, calendar)
        case "MX": mexico(year, calendar)
        case "JP": japan(year, calendar)
        default: fallback(year, calendar)
        }
    }

    private static func us(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            nthWeekday(year, month: 1, weekday: 2, n: 3, calendar),
            nthWeekday(year, month: 2, weekday: 2, n: 3, calendar),
            lastWeekday(year, month: 5, weekday: 2, calendar),
            day(year, 6, 19, calendar),
            day(year, 7, 4, calendar),
            nthWeekday(year, month: 9, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 10, weekday: 2, n: 2, calendar),
            day(year, 11, 11, calendar),
            nthWeekday(year, month: 11, weekday: 5, n: 4, calendar),
            day(year, 12, 25, calendar)
        ].compactMap { $0 }
    }

    private static func canada(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            easter(year, offset: -2, calendar),
            victoriaDay(year, calendar),
            day(year, 7, 1, calendar),
            nthWeekday(year, month: 9, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 10, weekday: 2, n: 2, calendar),
            day(year, 11, 11, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ].compactMap { $0 }
    }

    private static func britain(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            easter(year, offset: -2, calendar),
            easter(year, offset: 1, calendar),
            nthWeekday(year, month: 5, weekday: 2, n: 1, calendar),
            lastWeekday(year, month: 5, weekday: 2, calendar),
            lastWeekday(year, month: 8, weekday: 2, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ].compactMap { $0 }
    }

    private static func australia(_ year: Int, _ area: String?, _ calendar: Calendar) -> [Date] {
        var days = [
            day(year, 1, 1, calendar),
            day(year, 1, 26, calendar),
            easter(year, offset: -2, calendar),
            easter(year, offset: 1, calendar),
            day(year, 4, 25, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ]
        let queens = ["WA", "Western Australia"].contains(area ?? "")
            ? nthWeekday(year, month: 9, weekday: 2, n: 4, calendar)
            : nthWeekday(year, month: 6, weekday: 2, n: 2, calendar)
        days.append(queens)
        return days.compactMap { $0 }
    }

    private static func newZealand(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            day(year, 1, 2, calendar),
            day(year, 2, 6, calendar),
            easter(year, offset: -2, calendar),
            easter(year, offset: 1, calendar),
            day(year, 4, 25, calendar),
            nthWeekday(year, month: 6, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 10, weekday: 2, n: 4, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ].compactMap { $0 }
    }

    private static func ireland(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            day(year, 3, 17, calendar),
            easter(year, offset: 1, calendar),
            nthWeekday(year, month: 5, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 6, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 8, weekday: 2, n: 1, calendar),
            lastWeekday(year, month: 10, weekday: 2, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ].compactMap { $0 }
    }

    private static func france(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            easter(year, offset: 1, calendar),
            day(year, 5, 1, calendar),
            day(year, 5, 8, calendar),
            easter(year, offset: 39, calendar),
            easter(year, offset: 50, calendar),
            day(year, 7, 14, calendar),
            day(year, 8, 15, calendar),
            day(year, 11, 1, calendar),
            day(year, 11, 11, calendar),
            day(year, 12, 25, calendar)
        ].compactMap { $0 }
    }

    private static func germany(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            easter(year, offset: -2, calendar),
            easter(year, offset: 1, calendar),
            day(year, 5, 1, calendar),
            easter(year, offset: 39, calendar),
            easter(year, offset: 50, calendar),
            day(year, 10, 3, calendar),
            day(year, 12, 25, calendar),
            day(year, 12, 26, calendar)
        ].compactMap { $0 }
    }

    private static func mexico(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            nthWeekday(year, month: 2, weekday: 2, n: 1, calendar),
            nthWeekday(year, month: 3, weekday: 2, n: 3, calendar),
            day(year, 5, 1, calendar),
            day(year, 9, 16, calendar),
            nthWeekday(year, month: 11, weekday: 2, n: 3, calendar),
            day(year, 12, 25, calendar)
        ].compactMap { $0 }
    }

    private static func japan(_ year: Int, _ calendar: Calendar) -> [Date] {
        [
            day(year, 1, 1, calendar),
            nthWeekday(year, month: 1, weekday: 2, n: 2, calendar),
            day(year, 2, 11, calendar),
            day(year, 2, 23, calendar),
            day(year, 3, 20, calendar),
            day(year, 4, 29, calendar),
            day(year, 5, 3, calendar),
            day(year, 5, 4, calendar),
            day(year, 5, 5, calendar),
            nthWeekday(year, month: 7, weekday: 2, n: 3, calendar),
            day(year, 8, 11, calendar),
            nthWeekday(year, month: 9, weekday: 2, n: 3, calendar),
            day(year, 9, 23, calendar),
            nthWeekday(year, month: 10, weekday: 2, n: 2, calendar),
            day(year, 11, 3, calendar),
            day(year, 11, 23, calendar)
        ].compactMap { $0 }
    }

    private static func fallback(_ year: Int, _ calendar: Calendar) -> [Date] {
        [day(year, 1, 1, calendar), day(year, 12, 25, calendar)].compactMap { $0 }
    }

    private static func day(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day)).map(calendar.startOfDay(for:))
    }

    private static func nthWeekday(_ year: Int, month: Int, weekday: Int, n: Int, _ calendar: Calendar) -> Date? {
        guard let first = day(year, month, 1, calendar) else { return nil }
        let firstWeekday = calendar.component(.weekday, from: first)
        let delta = (weekday - firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: delta + (n - 1) * 7, to: first)
    }

    private static func lastWeekday(_ year: Int, month: Int, weekday: Int, _ calendar: Calendar) -> Date? {
        guard let start = day(year, month, 1, calendar),
              let next = calendar.date(byAdding: .month, value: 1, to: start),
              let last = calendar.date(byAdding: .day, value: -1, to: next) else { return nil }
        let lastWeekday = calendar.component(.weekday, from: last)
        let delta = (lastWeekday - weekday + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: last)
    }

    /// Monday on or before May 24.
    private static func victoriaDay(_ year: Int, _ calendar: Calendar) -> Date? {
        guard let may24 = day(year, 5, 24, calendar) else { return nil }
        let weekday = calendar.component(.weekday, from: may24)
        let delta = (weekday - 2 + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: may24)
    }

    private static func easter(_ year: Int, offset: Int, _ calendar: Calendar) -> Date? {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let dayNumber = ((h + l - 7 * m + 114) % 31) + 1
        guard let sunday = day(year, month, dayNumber, calendar) else { return nil }
        return calendar.date(byAdding: .day, value: offset, to: sunday)
    }
}
