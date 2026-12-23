import Foundation
import CoreMotion

struct LiveTotals: Equatable, Codable {
    var steps: Int
    var meters: Double
    var floors: Int
    var activeSeconds: TimeInterval
}

/// Health’s deduped total, plus steps this phone has taken that Health has not saved yet.
/// Health writes steps in batches. The pedometer is what moves the number on each step.
struct StepClock {
    private(set) var healthSteps = 0
    private var healthPhoneSteps = 0
    private(set) var phoneSteps = 0
    private(set) var hasHealth = false
    private var base = 0
    private var phoneAtBase = 0

    var steps: Int {
        let total = hasHealth ? base + max(0, phoneSteps - phoneAtBase) : phoneSteps
        return StepGoal.possible(total) ? total : 0
    }

    mutating func recordPhone(_ steps: Int) {
        guard StepGoal.possible(steps) else { return }
        if !StepGoal.possible(phoneSteps) { phoneSteps = 0 }
        guard steps > phoneSteps else { return }
        phoneSteps = steps
    }

    /// `phoneStepsInHealth` is nil when this iPhone could not be picked out of Health.
    mutating func recordHealth(steps health: Int, phoneStepsInHealth: Int?) {
        guard StepGoal.possible(health) else { return }
        if !StepGoal.possible(phoneSteps) { phoneSteps = 0 }
        if hasHealth, !StepGoal.possible(healthSteps) {
            hasHealth = false
            healthSteps = 0
        }
        guard !hasHealth || health >= healthSteps else { return }
        if hasHealth, let phoneStepsInHealth, phoneStepsInHealth < healthPhoneSteps, health == healthSteps {
            return
        }
        let savedPhone: Int
        let missing: Int
        if let saved = phoneStepsInHealth, StepGoal.possible(saved) {
            savedPhone = max(0, saved)
            if saved == 0 {
                missing = max(0, phoneSteps - health)
            } else {
                missing = max(0, phoneSteps - saved)
            }
        } else {
            savedPhone = healthPhoneSteps
            missing = 0
        }
        let newBase = max(health, phoneSteps, health + missing)
        guard StepGoal.possible(newBase) else { return }
        guard !hasHealth || newBase >= steps else { return }
        hasHealth = true
        healthSteps = health
        healthPhoneSteps = savedPhone
        base = newBase
        phoneAtBase = phoneSteps
    }

    mutating func reset() {
        self = StepClock()
    }
}

@MainActor
final class PedometerService {
    private let pedometer = CMPedometer()
    private var updatesStarted = false
    private var updatesFrom: Date?

    static var isAvailable: Bool {
        CMPedometer.isStepCountingAvailable()
    }

    func queryToday() async -> LiveTotals? {
        let start = Calendar.current.startOfDay(for: Date())
        return await query(from: start, to: Date())
    }

    func query(from start: Date, to end: Date) async -> LiveTotals? {
        guard Self.isAvailable, end > start else { return nil }
        let reader = CMPedometer()
        return await withCheckedContinuation { continuation in
            let gate = FirstResume()
            reader.queryPedometerData(from: start, to: end) { data, error in
                _ = reader
                let totals: LiveTotals?
                if error == nil, let data {
                    totals = Self.totals(from: data, dayStart: start)
                } else {
                    totals = nil
                }
                gate.run { continuation.resume(returning: totals) }
            }
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                gate.run { continuation.resume(returning: nil) }
            }
        }
    }

    // Share completed minute boundaries between the live view and week history.
    // Keep the cache in memory only. Recheck the recent tail for late motion updates.
    private static var minutes: [Date: [Int: Int]] = [:]
    private static var pending: [Date: Task<[(date: Date, steps: Int)], Never>] = [:]

    func cumulativeSteps(from start: Date, to end: Date) async -> [(date: Date, steps: Int)] {
        guard Self.isAvailable, end > start else { return [] }
        if let task = Self.pending[start] { return await task.value }
        let task = Task { @MainActor in
            let now = Date()
            Self.minutes = Self.minutes.filter { now.timeIntervalSince($0.key) < 8 * 86400 }
            let cache = Self.minutes[start] ?? [:]
            let marks = await MinuteHistory.read(from: start, to: end, cached: cache) { date in
                await self.query(from: start, to: date)?.steps
            }
            if !marks.isEmpty {
                var completed = [Int: Int]()
                for mark in marks where now.timeIntervalSince(mark.date) >= 300 {
                    let elapsed = Int(mark.date.timeIntervalSince(start))
                    if elapsed.isMultiple(of: 60) && mark.date < end {
                        completed[elapsed / 60] = mark.steps
                    }
                }
                Self.minutes[start] = completed
            }
            return marks
        }
        Self.pending[start] = task
        defer { Self.pending[start] = nil }
        return await task.value
    }

    func stepBuckets(from start: Date, to end: Date) async -> [(date: Date, steps: Double)] {
        let marks = await cumulativeSteps(from: start, to: end)
        return zip(marks, marks.dropFirst()).map { ($1.date, Double($1.steps - $0.steps)) }
    }

    func startUpdates(from start: Date? = nil, handler: @escaping (LiveTotals) -> Void) {
        guard Self.isAvailable else { return }
        let dayStart = start ?? Calendar.current.startOfDay(for: Date())
        if updatesStarted, updatesFrom == dayStart { return }
        stop()
        updatesStarted = true
        updatesFrom = dayStart
        pedometer.startUpdates(from: dayStart) { data, _ in
            guard let data else { return }
            guard let totals = Self.totals(from: data, dayStart: dayStart) else { return }
            Task { @MainActor in
                handler(totals)
            }
        }
    }

    func restartUpdates(from start: Date, handler: @escaping (LiveTotals) -> Void) {
        stop()
        startUpdates(from: start, handler: handler)
    }

    func stop() {
        guard updatesStarted else { return }
        pedometer.stopUpdates()
        updatesStarted = false
        updatesFrom = nil
    }

    /// Average steps this phone had finished by each half hour, over the previous seven days.
    nonisolated static func weeklyAverageCurve(before dayStart: Date) async -> [AverageSample] {
        let calendar = Calendar.current
        let minutes = Array(stride(from: 30, through: 24 * 60, by: 30))
        var starts: [Date] = []
        for offset in 1...7 {
            if let start = calendar.date(byAdding: .day, value: -offset, to: dayStart) {
                starts.append(start)
            }
        }
        var curves: [[Int]] = []
        await withTaskGroup(of: [Int]?.self) { group in
            for start in starts {
                group.addTask {
                    await cumulativeDay(start: start, minutes: minutes)
                }
            }
            for await curve in group {
                if let curve { curves.append(curve) }
            }
        }
        var samples = [AverageSample(id: 0, date: dayStart, steps: 0)]
        guard !curves.isEmpty else { return samples }
        let count = curves.count
        for (index, minute) in minutes.enumerated() {
            let total = curves.reduce(0) { $0 + $1[index] }
            let date = dayStart.addingTimeInterval(TimeInterval(minute * 60))
            samples.append(AverageSample(id: index + 1, date: date, steps: total / count))
        }
        return samples
    }

    nonisolated static func dailyStepCounts(ending today: Date = Date()) async -> [Date: Int] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: today)
        var totals: [Date: Int] = [:]
        await withTaskGroup(of: (Date, Int)?.self) { group in
            for offset in 0..<7 {
                guard let start = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                let end = offset == 0 ? Date() : (calendar.date(byAdding: .day, value: 1, to: start) ?? start)
                group.addTask {
                    let pedometer = CMPedometer()
                    guard CMPedometer.isStepCountingAvailable() else { return nil }
                    guard let count = await steps(on: pedometer, from: start, to: end) else { return nil }
                    return (start, count)
                }
            }
            for await item in group {
                if let item { totals[item.0] = item.1 }
            }
        }
        return totals
    }

    private nonisolated static func cumulativeDay(start: Date, minutes: [Int]) async -> [Int]? {
        let pedometer = CMPedometer()
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        var totals: [Int] = []
        var previous = 0
        var any = false
        for minute in minutes {
            let end = start.addingTimeInterval(TimeInterval(minute * 60))
            if let steps = await steps(on: pedometer, from: start, to: end) {
                previous = steps
                any = true
            }
            totals.append(previous)
        }
        return any ? totals : nil
    }

    private nonisolated static func steps(on pedometer: CMPedometer, from start: Date, to end: Date) async -> Int? {
        await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, _ in
                guard let data, data.endDate >= start, data.startDate >= start.addingTimeInterval(-1) else {
                    continuation.resume(returning: nil)
                    return
                }
                let steps = data.numberOfSteps.intValue
                continuation.resume(returning: StepGoal.possible(steps) ? steps : nil)
            }
        }
    }

    private static func totals(from data: CMPedometerData, dayStart: Date) -> LiveTotals? {
        guard data.endDate >= dayStart else { return nil }
        if data.startDate < dayStart.addingTimeInterval(-90) { return nil }
        let steps = data.numberOfSteps.intValue
        guard StepGoal.possible(steps) else { return nil }
        let cap = max(0, data.endDate.timeIntervalSince(dayStart))
        return LiveTotals(
            steps: steps,
            meters: data.distance?.doubleValue ?? 0,
            floors: data.floorsAscended?.intValue ?? 0,
            activeSeconds: min(data.endDate.timeIntervalSince(data.startDate), cap)
        )
    }
}

/// Resumes a waiting call once. A slow sensor callback cannot resume it again after the timeout.
final class FirstResume: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let shouldRun = !done
        if shouldRun { done = true }
        lock.unlock()
        if shouldRun { body() }
    }
}

/// A cumulative count that is unchanged at both ends cannot have steps in between.
/// Query the midpoint only for ranges with motion, down to one-minute boundaries.
enum MinuteHistory {
    @MainActor
    static func read(from start: Date, to end: Date, cached: [Int: Int],
                     query: (Date) async -> Int?) async -> [(date: Date, steps: Int)] {
        let duration = end.timeIntervalSince(start)
        guard duration > 0, duration <= 26 * 3600, let total = await query(end),
              StepGoal.possible(total) else { return [] }
        let last = Int(ceil(duration / 60))
        var counts = Array(repeating: 0, count: last + 1)
        counts[last] = total
        var ranges = [(0, last)]
        while let (lo, hi) = ranges.popLast() {
            guard !Task.isCancelled else { return [] }
            if hi - lo <= 1 { continue }
            if counts[lo] == counts[hi] {
                for i in (lo + 1)..<hi { counts[i] = counts[lo] }
                continue
            }
            let mid = (lo + hi) / 2
            let bounds = counts[lo]...counts[hi]
            if let value = cached[mid], bounds.contains(value) {
                counts[mid] = value
            } else {
                let date = start.addingTimeInterval(Double(mid * 60))
                guard let value = await query(date), StepGoal.possible(value) else { return [] }
                counts[mid] = min(max(value, counts[lo]), counts[hi])
            }
            ranges.append((lo, mid))
            ranges.append((mid, hi))
        }
        return counts.indices.map { i in
            (i == last ? end : start.addingTimeInterval(Double(i * 60)), counts[i])
        }
    }
}
