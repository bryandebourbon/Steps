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

    /// Cumulative steps at each mark. Used when Health has no intraday breakdown, so the chart is not one vertical jump.
    func cumulativeSteps(from start: Date, to end: Date, every seconds: TimeInterval) async -> [(date: Date, steps: Int)] {
        guard Self.isAvailable, end > start, seconds >= 60 else { return [] }
        var marks: [(date: Date, steps: Int)] = [(start, 0)]
        var cursor = start.addingTimeInterval(seconds)
        var previous = 0
        while cursor < end.addingTimeInterval(-30) {
            let steps = await query(from: start, to: cursor)?.steps ?? previous
            let value = max(steps, previous)
            marks.append((cursor, value))
            previous = value
            cursor = cursor.addingTimeInterval(seconds)
        }
        if let last = await query(from: start, to: end)?.steps {
            marks.append((end, max(last, previous)))
        }
        return marks
    }

    /// Steps sensed by this phone only, in 15-minute slices. HealthKit totals include every phone on the iCloud account.
    func stepBuckets(from start: Date, to end: Date) async -> [(date: Date, steps: Double)] {
        let width: TimeInterval = 15 * 60
        var cursor = start
        var previous = 0
        var samples: [(date: Date, steps: Double)] = []
        while cursor < end {
            let sliceEnd = min(cursor.addingTimeInterval(width), end)
            let cumulative = await query(from: start, to: sliceEnd)?.steps ?? previous
            let delta = max(0, cumulative - previous)
            samples.append((date: sliceEnd, steps: Double(delta)))
            previous = cumulative
            cursor = sliceEnd
        }
        return samples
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
