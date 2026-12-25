import Foundation
import HealthKit
import UIKit

struct HealthStepReading {
    /// Deduped steps from every source Health has saved.
    var steps: Int
    /// Steps Health has already saved from this iPhone. Nil if that source could not be picked out.
    var phoneSteps: Int?
}

@MainActor
final class HealthKitService {
    static let shared = HealthKitService()

    private let store = HKHealthStore()
    private var stepObserver: HKObserverQuery?
    private var onSteps: (() async -> Void)?

    static var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    /// Wakes the app when Health saves new steps, including while it is suspended.
    func enableStepDelivery(onUpdate: @escaping () async -> Void) async {
        onSteps = onUpdate
        _ = await requestReadAccess()
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return }
        if stepObserver == nil {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, error in
                let finish = completion
                if error != nil {
                    finish()
                    return
                }
                Task { @MainActor in
                    await self?.onSteps?()
                    finish()
                }
            }
            stepObserver = query
            store.execute(query)
        }
        store.enableBackgroundDelivery(for: type, frequency: .immediate) { _, _ in }
    }

    func requestReadAccess() async -> Bool {
        guard Self.isAvailable else { return false }
        var types: Set<HKObjectType> = []
        if let steps = HKQuantityType.quantityType(forIdentifier: .stepCount) {
            types.insert(steps)
        }
        if let distance = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning) {
            types.insert(distance)
        }
        if let flights = HKQuantityType.quantityType(forIdentifier: .flightsClimbed) {
            types.insert(flights)
        }
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
            types.insert(energy)
        }
        if let exercise = HKQuantityType.quantityType(forIdentifier: .appleExerciseTime) {
            types.insert(exercise)
        }
        do {
            try await store.requestAuthorization(toShare: [], read: types)
            return true
        } catch {
            return false
        }
    }

    func todayTotals() async -> LiveTotals? {
        let start = Calendar.current.startOfDay(for: Date())
        return await totals(from: start, to: Date())
    }

    /// Deduped Health total, and the portion Health has already stored for this iPhone.
    func stepReading(from start: Date, to end: Date) async -> HealthStepReading? {
        guard Self.isAvailable, end > start else { return nil }
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let phoneName = UIDevice.current.name
        async let steps = cumulativeSteps(type, predicate: predicate)
        async let phone = phoneSteps(type, predicate: predicate, phoneName: phoneName)
        guard let steps = await steps else { return nil }
        switch await phone {
        case .failed:
            return nil
        case .unknown:
            return HealthStepReading(steps: steps, phoneSteps: nil)
        case .steps(let phoneSteps):
            return HealthStepReading(steps: steps, phoneSteps: phoneSteps)
        }
    }

    func totals(from start: Date, to end: Date) async -> LiveTotals? {
        guard Self.isAvailable else { return nil }
        async let steps = sum(.stepCount, unit: .count(), from: start, to: end)
        async let meters = sum(.distanceWalkingRunning, unit: .meter(), from: start, to: end)
        async let flights = sum(.flightsClimbed, unit: .count(), from: start, to: end)
        async let exercise = sum(.appleExerciseTime, unit: .minute(), from: start, to: end)
        let stepCount = Int(await steps)
        guard stepCount > 0 else { return nil }
        return LiveTotals(
            steps: stepCount,
            meters: await meters,
            floors: Int(await flights),
            activeSeconds: (await exercise) * 60
        )
    }

    func todayStepTimeline() async -> [(date: Date, steps: Double)] {
        let start = Calendar.current.startOfDay(for: Date())
        return await stepTimeline(from: start, to: Date())
    }

    /// Keep only badge dates. Quarter-hour samples never leave this query.
    func walkingEvents(from start: Date, to end: Date, rainyHours: Set<Date>) async -> WalkingLedger.TimedAwards {
        guard start < end, let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return .init() }
        let calendar = Calendar.current
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum,
                anchorDate: calendar.startOfDay(for: end), intervalComponents: DateComponents(minute: 15)
            )
            query.initialResultsHandler = { _, collection, _ in
                var events = WalkingLedger.TimedAwards()
                collection?.enumerateStatistics(from: start, to: end) { stat, _ in
                    let date = stat.startDate
                    guard date < end else { return }
                    let parts = calendar.dateComponents([.hour, .minute], from: date)
                    guard let hour = parts.hour, let minute = parts.minute else { return }
                    let hourStart = date.addingTimeInterval(-Double(minute * 60))
                    events.add(day: WalkingLedger.index(date, zone: calendar.timeZone),
                               hour: hour, minute: minute,
                               steps: stat.sumQuantity()?.doubleValue(for: .count()) ?? 0,
                               rainy: rainyHours.contains(hourStart))
                }
                continuation.resume(returning: events)
            }
            store.execute(query)
        }
    }

    func stepTimeline(from start: Date, to end: Date) async -> [(date: Date, steps: Double)] {
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return [] }
        let interval = DateComponents(minute: 1)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: start,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, _ in
                var samples: [(date: Date, steps: Double)] = []
                collection?.enumerateStatistics(from: start, to: end) { statistic, _ in
                    let value = statistic.sumQuantity()?.doubleValue(for: .count()) ?? 0
                    if statistic.startDate < end { samples.append((min(statistic.endDate, end), value)) }
                }
                continuation.resume(returning: samples)
            }
            store.execute(query)
        }
    }

    /// Nil means the read failed. An empty dictionary is not used for that, so a locked
    /// phone cannot be mistaken for a week of zero steps.
    func dailyStepCounts(from start: Date, to end: Date) async -> [Date: Int]? {
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return nil }
        let anchor = Calendar.current.startOfDay(for: start)
        let interval = DateComponents(day: 1)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: anchor,
                intervalComponents: interval
            )
            query.initialResultsHandler = { _, collection, error in
                guard error == nil, let collection else {
                    continuation.resume(returning: nil)
                    return
                }
                var totals: [Date: Int] = [:]
                collection.enumerateStatistics(from: start, to: end) { statistic, _ in
                    let steps = Int(statistic.sumQuantity()?.doubleValue(for: .count()) ?? 0)
                    totals[Calendar.current.startOfDay(for: statistic.startDate)] = steps
                }
                continuation.resume(returning: totals)
            }
            store.execute(query)
        }
    }

    private func cumulativeSteps(_ type: HKQuantityType, predicate: NSPredicate) async -> Int? {
        await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                if error != nil {
                    continuation.resume(returning: nil)
                    return
                }
                let value = stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0
                continuation.resume(returning: Int(value))
            }
            store.execute(query)
        }
    }

    private enum PhoneHealthCount {
        case failed
        case unknown
        case steps(Int)
    }

    /// Steps Health attributed to this iPhone. Watch and other phones stay out of this number.
    private func phoneSteps(
        _ type: HKQuantityType,
        predicate: NSPredicate,
        phoneName: String
    ) async -> PhoneHealthCount {
        await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum, .separateBySource]
            ) { _, stats, error in
                if error != nil || stats == nil {
                    continuation.resume(returning: .failed)
                    return
                }
                let sources = stats?.sources ?? []
                if sources.isEmpty {
                    continuation.resume(returning: .steps(0))
                    return
                }
                let exact = sources.filter { Self.isThisPhone($0, phoneName: phoneName) }
                let iphones = sources.filter { $0.bundleIdentifier == "com.apple.health" }
                let chosen: [HKSource]
                if !exact.isEmpty {
                    chosen = exact
                } else if iphones.count == 1 {
                    chosen = iphones
                } else if iphones.isEmpty {
                    continuation.resume(returning: .steps(0))
                    return
                } else {
                    continuation.resume(returning: .unknown)
                    return
                }
                let steps = chosen.reduce(0) { sum, source in
                    let value = stats?.sumQuantity(for: source)?.doubleValue(for: .count()) ?? 0
                    return sum + Int(value)
                }
                continuation.resume(returning: .steps(steps))
            }
            store.execute(query)
        }
    }

    /// The iPhone recorder uses this bundle id. A watch uses the same prefix plus a device id.
    private nonisolated static func isThisPhone(_ source: HKSource, phoneName: String) -> Bool {
        guard source.bundleIdentifier == "com.apple.health" else { return false }
        return source.name == phoneName
    }

    private func sum(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async -> Double {
        guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { return 0 }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, _ in
                let value = stats?.sumQuantity()?.doubleValue(for: unit) ?? 0
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }
}
