import Foundation

enum WalkingDay {
    /// Count local calendar dates. Foundation's day-in-era on an instant can
    /// advance at UTC midnight, hours before the local walking day ends.
    static func index(_ date: Date, zone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let local = date.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: date)))
        return calendar.ordinality(of: .day, in: .era, for: local)!
    }
}
