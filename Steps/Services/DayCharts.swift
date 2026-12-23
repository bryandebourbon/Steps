import CloudKit
import Foundation

struct FriendChartWeek: Identifiable, Equatable {
    var id: String
    var name: String
    var colorIndex: Int
    var totals: [DaySteps]
    var curves: [String: [FriendSample]]
}

/// One CloudKit row per person per day. Record name is `code#yyyy-MM-dd`.
@MainActor
enum DayCharts {
    static let recordType = "DayChart"

    private static let container = CKContainer(identifier: "iCloud.com.bryandebourbon.steps")
    private static let savedKey = "steps.daycharts.saved.minute.v1"
    private static var lastSaved: [String: String] = DayCharts.storedCurves()

    static func recordName(code: String, day: String) -> String {
        "\(code)#\(day)"
    }

    /// Writes this phone's last 7 day charts. Today is refreshed; older days are filled once.
    /// The returned curves are also stored on the Walker record, which is what friends already read.
    @MainActor
    static func publishRecent(code: String, countAll: Bool) async -> [String: String] {
        guard let code = FriendCode.normalize(code) else { return [:] }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var curves: [String: String] = [:]
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = dayKey(day)
            // Today and yesterday can still change. Older curves stay on disk.
            if let encoded = await publish(code: code, day: day, countAll: countAll, force: offset <= 1) {
                curves[key] = encoded
            }
        }
        if let expired = calendar.date(byAdding: .day, value: -7, to: today) {
            let name = recordName(code: code, day: dayKey(expired))
            _ = try? await container.publicCloudDatabase.deleteRecord(withID: CKRecord.ID(recordName: name))
            remember(name, curve: nil)
        }
        return curves
    }

    /// A stored minute:steps curve placed on `day` in `zone`.
    static func samples(encoded: String, day: String, zone: TimeZone) -> [FriendSample] {
        let cleaned = WeekSteps.AccountBlob.steps(from: encoded)
        guard let start = startOfDay(day, zone: zone) else { return [] }
        let points = decode(cleaned, start: start)
        guard points.contains(where: { $0.steps > 0 }) else { return [] }
        return points
    }

    @MainActor
    static func ownDay(on date: Date, steps total: Int?, average: [AverageSample], countAll: Bool) async -> WalkDay {
        let start = Calendar.current.startOfDay(for: date)
        let end = Calendar.current.isDateInToday(start)
            ? Date()
            : Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        let deltas = await buckets(from: start, to: end, countAll: countAll)
        return walkDay(start: start, deltas: deltas, total: total, average: average)
    }

    static func sampleDay(on date: Date, steps: Int, average: [AverageSample]) -> WalkDay {
        let start = Calendar.current.startOfDay(for: date)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-60) ?? start
        let points = [
            point(id: 0, date: start, steps: 0),
            point(id: 1, date: end, steps: steps)
        ]
        return WalkDay(
            date: start,
            points: points,
            average: average,
            stats: DayStats(steps: steps, meters: Double(steps) * 0.712, activeSeconds: 0, flights: 0, calories: Int(Double(steps) * 0.0465)),
            source: .sample
        )
    }

    static func emptyDay(on date: Date, average: [AverageSample]) -> WalkDay {
        WalkDay(
            date: Calendar.current.startOfDay(for: date),
            points: [],
            average: average,
            stats: DayStats(steps: 0, meters: 0, activeSeconds: 0, flights: 0, calories: 0),
            source: .live
        )
    }

    /// Every stored friend curve from the last 7 days. Missing days are left out.
    static func loadWeek(_ friends: [FriendCurve]) async -> [FriendChartWeek] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        var ids: [CKRecord.ID] = []
        var owner: [CKRecord.ID: (FriendCurve, Date)] = [:]
        for friend in friends {
            guard let code = FriendCode.normalize(friend.id) else { continue }
            for day in days {
                let id = CKRecord.ID(recordName: recordName(code: code, day: dayKey(day)))
                ids.append(id)
                owner[id] = (friend, day)
            }
        }
        guard !ids.isEmpty else { return [] }
        let fetched = await fetchCharts(ids)
        var grouped: [String: FriendChartWeek] = [:]
        for (id, record) in fetched {
            guard let pair = owner[id] else { continue }
            let start = calendar.startOfDay(for: pair.1)
            let steps = (record["steps"] as? NSNumber)?.intValue ?? 0
            let samples = (record["samples"] as? String).map { decode($0, start: start) } ?? []
            var week = grouped[pair.0.id] ?? FriendChartWeek(
                id: pair.0.id,
                name: pair.0.name,
                colorIndex: pair.0.colorIndex,
                totals: [],
                curves: [:]
            )
            if steps > 0 {
                week.totals.append(DaySteps(date: start, steps: steps))
            }
            if samples.contains(where: { $0.steps > 0 }) {
                week.curves[dayKey(start)] = samples
            }
            grouped[pair.0.id] = week
        }
        return grouped.values
            .map { week in
                var copy = week
                copy.totals.sort { $0.date < $1.date }
                return copy
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Friend lines for one day, from the rows those phones have published.
    static func friendCurves(_ friends: [FriendCurve], on date: Date) async -> [FriendCurve] {
        let key = dayKey(date)
        let start = Calendar.current.startOfDay(for: date)
        var curves: [FriendCurve] = []
        for friend in friends {
            guard let code = FriendCode.normalize(friend.id) else { continue }
            guard let samples = await samples(code: code, day: key, start: start), !samples.isEmpty else { continue }
            curves.append(FriendCurve(id: friend.id, name: friend.name, colorIndex: friend.colorIndex, samples: samples))
        }
        return curves
    }

    @MainActor
    private static func publish(code: String, day: Date, countAll: Bool, force: Bool) async -> String? {
        let key = dayKey(day)
        let name = recordName(code: code, day: key)
        if !force, let saved = lastSaved[name], peak(saved) > 0 { return saved }
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.isDateInToday(start)
            ? Date()
            : Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        let deltas = await buckets(from: start, to: end, countAll: countAll)
        let encoded = encode(start: start, deltas: deltas)
        let steps = peak(encoded)
        guard steps > 0 else { return nil }
        if !force, lastSaved[name] == encoded { return encoded }
        let database = container.publicCloudDatabase
        let recordID = CKRecord.ID(recordName: name)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: recordType, recordID: recordID)
        } catch {
            return encoded
        }
        record["code"] = code as NSString
        record["day"] = key as NSString
        record["zone"] = TimeZone.current.identifier as NSString
        record["samples"] = encoded as NSString
        record["steps"] = NSNumber(value: steps)
        do {
            _ = try await database.save(record)
            remember(name, curve: encoded)
        } catch {
            return encoded
        }
        return encoded
    }

    private static func storedCurves() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: savedKey),
              let stored = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return stored
    }

    private static func remember(_ name: String, curve: String?) {
        if let curve {
            lastSaved[name] = curve
        } else {
            lastSaved.removeValue(forKey: name)
        }
        guard let data = try? JSONEncoder().encode(lastSaved) else { return }
        UserDefaults.standard.set(data, forKey: savedKey)
    }

    /// Missing days are normal. One absent row must not throw away the days that did save.
    private static func fetchCharts(_ ids: [CKRecord.ID]) async -> [CKRecord.ID: CKRecord] {
        let box = ChartRecordBox()
        let database = container.publicCloudDatabase
        return await withCheckedContinuation { continuation in
            let operation = CKFetchRecordsOperation(recordIDs: ids)
            operation.desiredKeys = ["samples", "steps", "day"]
            operation.perRecordResultBlock = { id, result in
                if case .success(let record) = result {
                    box.add(id, record)
                }
            }
            operation.fetchRecordsResultBlock = { _ in
                continuation.resume(returning: box.records)
            }
            database.add(operation)
        }
    }

    private static func peak(_ encoded: String) -> Int {
        encoded.split(separator: ",").compactMap { part -> Int? in
            Int(part.split(separator: ":").last ?? "")
        }.max() ?? 0
    }

    private static func startOfDay(_ key: String, zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: key)
    }

    private static func samples(code: String, day: String, start: Date) async -> [FriendSample]? {
        let name = recordName(code: code, day: day)
        let record: CKRecord
        do {
            record = try await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: name))
        } catch {
            return nil
        }
        guard let encoded = record["samples"] as? String else { return nil }
        return decode(encoded, start: start)
    }

    private static func buckets(from start: Date, to end: Date, countAll: Bool) async -> [(date: Date, steps: Double)] {
        if countAll, HealthKitService.isAvailable {
            let health = HealthKitService()
            _ = await health.requestReadAccess()
            let samples = await health.stepTimeline(from: start, to: end)
            if samples.contains(where: { $0.steps > 0 }) { return samples }
        }
        guard PedometerService.isAvailable else { return [] }
        let pedometer = PedometerService()
        return await pedometer.stepBuckets(from: start, to: end)
    }

    private static func walkDay(
        start: Date,
        deltas: [(date: Date, steps: Double)],
        total: Int?,
        average: [AverageSample]
    ) -> WalkDay {
        var points = [point(id: 0, date: start, steps: 0)]
        var cumulative = 0.0
        for sample in deltas {
            cumulative += sample.steps
            points.append(point(id: points.count, date: sample.date, steps: Int(cumulative.rounded())))
        }
        // A second point at the same instant draws as a gap: the line stays on the buckets and the photo jumps to the total.
        if let total, let last = points.indices.last, total > points[last].cumulativeSteps {
            let when = Calendar.current.isDateInToday(start) ? Date() : points[last].date
            if when.timeIntervalSince(points[last].date) < 1 {
                points[last] = point(id: points[last].id, date: points[last].date, steps: total)
            } else {
                points.append(point(id: points.count, date: when, steps: total))
            }
        }
        let steps = points.last?.cumulativeSteps ?? 0
        return WalkDay(
            date: start,
            points: points,
            average: average,
            stats: DayStats(
                steps: steps,
                meters: Double(steps) * 0.712,
                activeSeconds: 0,
                flights: 0,
                calories: Int(Double(steps) * 0.0465)
            ),
            source: .live
        )
    }

    private static func point(id: Int, date: Date, steps: Int) -> TrackPoint {
        TrackPoint(
            id: id,
            date: date,
            latitude: 0,
            longitude: 0,
            cumulativeSteps: steps,
            cumulativeMeters: Double(steps) * 0.712,
            isMoving: steps > 0
        )
    }

    private static func encode(start: Date, deltas: [(date: Date, steps: Double)]) -> String {
        var buckets: [Int: Int] = [:]
        var cumulative = 0.0
        for sample in deltas {
            cumulative += sample.steps
            let minute = max(0, Int(sample.date.timeIntervalSince(start) / 60))
            buckets[minute] = Int(cumulative.rounded())
        }
        return buckets.keys.sorted().map { "\($0):\(buckets[$0] ?? 0)" }.joined(separator: ",")
    }

    private static func decode(_ encoded: String, start: Date) -> [FriendSample] {
        var points: [(date: Date, steps: Int)] = [(start, 0)]
        for part in encoded.split(separator: ",") {
            let bits = part.split(separator: ":")
            guard bits.count == 2, let minute = Int(bits[0]), let steps = Int(bits[1]), steps <= StepGoal.maxInOneDay else { continue }
            points.append((start.addingTimeInterval(TimeInterval(minute * 60)), steps))
        }
        points.sort { $0.date < $1.date }
        return points.enumerated().map {
            FriendSample(id: $0.offset, date: $0.element.date, steps: $0.element.steps)
        }
    }

    private static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

private final class ChartRecordBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CKRecord.ID: CKRecord] = [:]

    func add(_ id: CKRecord.ID, _ record: CKRecord) {
        lock.lock()
        stored[id] = record
        lock.unlock()
    }

    var records: [CKRecord.ID: CKRecord] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
