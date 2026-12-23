import Foundation
import Observation
import UIKit
import WidgetKit

@MainActor
@Observable
final class WalkStore {
    var loadState: LoadState = .loading
    var day: WalkDay?
    var scrubDate: Date?
    var usingSample = false

    @ObservationIgnored private let pedometer = PedometerService()
    @ObservationIgnored private let health = HealthKitService.shared
    @ObservationIgnored private var liveTotals: LiveTotals?
    @ObservationIgnored private var latestPhone: LiveTotals?
    @ObservationIgnored private var healthSnapshot: LiveTotals?
    @ObservationIgnored private var stepClock = StepClock()
    @ObservationIgnored private var phonePoll: Task<Void, Never>?
    @ObservationIgnored private var healthPoll: Task<Void, Never>?
    @ObservationIgnored private var healthTimeline: [(date: Date, steps: Double)] = []
    @ObservationIgnored private var phoneShape: [(date: Date, steps: Int)] = []
    @ObservationIgnored private var phoneShapeBuiltAt: Date?
    @ObservationIgnored private var shapeFetch: Task<Void, Never>?
    @ObservationIgnored private var liveDay: WalkDay?
    @ObservationIgnored private var weeklyAverage: [AverageSample] = []
    @ObservationIgnored private var weeklyAverageDay: Date?
    @ObservationIgnored private var weeklyTask: Task<Void, Never>?

    @ObservationIgnored private var persistTask: Task<Void, Never>?
    @ObservationIgnored private var midnightTask: Task<Void, Never>?
    @ObservationIgnored private var dayChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var timeChangeObserver: NSObjectProtocol?
    @ObservationIgnored private var sessionDayStart = Calendar.current.startOfDay(for: Date())
    @ObservationIgnored private var lastWidgetReload = Date.distantPast
    @ObservationIgnored private var widgetExitTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        _ = restoreFromDisk()
        rollToTodayIfNeeded()
        if day == nil {
            showPublishedSteps()
        }
        listenForDayChanges()
        scheduleMidnightRollover()
        StepRefresh.storeRefresh = { [weak self] in
            await self?.refreshTodayFromSensors(showLoadingIfEmpty: false, flush: true)
        }
        StepRefresh.publishWidget = { [weak self] in
            self?.publishToWidget()
        }
        StepRefresh.pushWidgetOnExit = { [weak self] in
            self?.pushWidgetOnExit()
        }
    }

    var displayPoint: TrackPoint? {
        guard let day else { return nil }
        if let scrubDate {
            return day.point(nearestTo: scrubDate)
        }
        return day.points.last
    }

    var isScrubbing: Bool {
        scrubDate != nil
    }

    /// The usual pace, shifted onto another calendar day so a past chart can draw it.
    func averageCurve(on day: Date) -> [AverageSample] {
        let today = Calendar.current.startOfDay(for: Date())
        let target = Calendar.current.startOfDay(for: day)
        let shift = target.timeIntervalSince(today)
        return weeklyAverage.map {
            AverageSample(id: $0.id, date: $0.date.addingTimeInterval(shift), steps: $0.steps)
        }
    }

    func load() async {
        scrubDate = nil
        rollToTodayIfNeeded()
        let restored = restoreFromDisk()
        if !restored, day == nil, !showPublishedSteps() {
            loadState = .loading
            day = nil
        }

        startLivePolling()
        await refreshTodayFromSensors(showLoadingIfEmpty: !restored, flush: true)
    }

    func becameActive() async {
        rollToTodayIfNeeded()
        startLivePolling()
        await refreshTodayFromSensors(showLoadingIfEmpty: false, flush: true)
    }

    /// Writes the on-screen count into the file the widget reads.
    func publishToWidget() {
        publishWidgetSnapshot()
    }

    /// Writes today’s count, asks the home screen to reload, and stays awake long enough for that reload to run.
    func pushWidgetOnExit() {
        publishWidgetSnapshot()
        WidgetCenter.shared.reloadTimelines(ofKind: "StepsChart")
        WidgetCenter.shared.reloadTimelines(ofKind: "StepsWalkingStreak")
        WidgetCenter.shared.reloadTimelines(ofKind: "StepsOverTenK")
        beginWidgetExitWindow()
    }

    /// Stops the foreground step poll. The widget is updated separately when the app leaves.
    func pauseStepUpdates() {
        phonePoll?.cancel()
        phonePoll = nil
        healthPoll?.cancel()
        healthPoll = nil
    }

    func showSampleDay() {
        usingSample = true
        let sample = SampleWalkFactory.makeDay(for: Date())
        if sample.points.isEmpty {
            day = nil
            loadState = .failed("The sample walk could not be built. Try running again from Xcode.")
            return
        }
        day = sample
        loadState = .ready
        scrubDate = nil
        flushToDisk()
    }

    func useLiveWalk() {
        scrubDate = nil
        usingSample = false
        applyLiveDay()
    }

    func retry() async {
        await load()
    }

    func applyStepSource() async {
        stepClock.reset()
        healthSnapshot = nil
        await refreshTodayFromSensors(showLoadingIfEmpty: false, flush: true)
    }

    func flushToDisk() {
        persistTask?.cancel()
        persistNow()
    }

    func beginScrub(at date: Date) {
        scrubDate = clamped(date)
    }

    func updateScrub(at date: Date) {
        scrubDate = clamped(date)
    }

    func endScrub() {
        scrubDate = nil
    }

    private func clamped(_ date: Date) -> Date {
        guard let day else { return date }
        return min(max(date, day.startOfDay), day.points.last?.date ?? day.endOfDay)
    }

    private func rebuildLiveDay() {
        rollToTodayIfNeeded()
        guard !usingSample else { return }
        applyLiveDay()
    }

    @discardableResult
    private func rollToTodayIfNeeded() -> Bool {
        let today = Calendar.current.startOfDay(for: Date())
        let held = day.map { Calendar.current.startOfDay(for: $0.date) } ?? sessionDayStart

        guard held != today || sessionDayStart != today else {
            pruneTimeline(to: today)
            return false
        }

        if let day, !usingSample, Calendar.current.startOfDay(for: day.date) < today {
            persistNow()
        }

        sessionDayStart = today
        usingSample = false
        liveTotals = nil
        latestPhone = nil
        healthSnapshot = nil
        stepClock.reset()
        healthTimeline = []
        phoneShape = []
        phoneShapeBuiltAt = nil
        shapeFetch?.cancel()
        shapeFetch = nil
        liveDay = nil
        scrubDate = nil
        startPedometerUpdates()
        applyLiveDay()
        flushToDisk()
        scheduleMidnightRollover()
        return true
    }

    private func applyLiveDay() {
        liveDay = makeLiveDay()
        usingSample = false
        day = liveDay
        loadState = .ready
        if !timelineHasSpread(healthTimeline) {
            startPhoneShapeFetch()
        }
        schedulePersist()
    }

    /// The home screen already has today’s count. Show that immediately instead of a spinner.
    private func showPublishedSteps() -> Bool {
        guard !usingSample else { return false }
        guard let data = WidgetSnapshot.storedData(),
              let stored = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              Calendar.current.isDateInToday(stored.dayStart),
              stored.steps > 0,
              StepGoal.possible(stored.steps) else { return false }
        liveTotals = LiveTotals(steps: stored.steps, meters: 0, floors: 0, activeSeconds: 0)
        applyLiveDay()
        return true
    }

    @discardableResult
    private func restoreFromDisk() -> Bool {
        let today = Calendar.current.startOfDay(for: Date())
        guard let snap = WalkCache.loadToday() else { return false }
        guard Calendar.current.isDate(snap.dayStart, inSameDayAs: today) else { return false }
        // Live totals used to include every phone on the iCloud Health account.
        // Leave that cache unread so this phone shows only its own pedometer.
        guard snap.usingSample else { return false }
        usingSample = snap.usingSample
        liveTotals = snap.totals.map(clampedToToday).flatMap { StepGoal.possible($0.steps) ? $0 : nil }
        healthTimeline = snap.timeline
            .filter { Calendar.current.isDate($0.date, inSameDayAs: today) }
            .map { ($0.date, $0.steps) }
        if snap.usingSample || !Calendar.current.isDate(snap.day.date, inSameDayAs: today) {
            liveDay = nil
            day = snap.usingSample ? snap.day : nil
        } else {
            liveDay = snap.day
            day = snap.day
        }
        sessionDayStart = today
        let elapsed = Date().timeIntervalSince(today)
        let leakedDuration = (snap.totals?.activeSeconds ?? snap.day.stats.activeSeconds) > elapsed + 90
        let foreignCount = snap.day.points.filter { !Calendar.current.isDate($0.date, inSameDayAs: today) }.count
        let leakedPoints = !snap.day.points.isEmpty && foreignCount * 2 >= snap.day.points.count
        if !snap.usingSample, leakedDuration || leakedPoints {
            liveTotals = nil
            healthTimeline = []
            liveDay = nil
            day = nil
            return false
        }
        if day != nil {
            loadState = .ready
            return true
        }
        return false
    }

    private func clampedToToday(_ totals: LiveTotals) -> LiveTotals {
        let start = Calendar.current.startOfDay(for: Date())
        let cap = max(0, Date().timeIntervalSince(start))
        return LiveTotals(
            steps: totals.steps,
            meters: totals.meters,
            floors: totals.floors,
            activeSeconds: min(max(0, totals.activeSeconds), cap)
        )
    }

    private func pruneTimeline(to start: Date) {
        healthTimeline.removeAll { $0.date < start }
    }

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            persistNow()
            reloadWidget()
        }
    }

    private func reloadWidget(force: Bool = false) {
        let now = Date()
        if !force, now.timeIntervalSince(lastWidgetReload) < 60 { return }
        publishWidgetSnapshot()
        lastWidgetReload = now
        WidgetCenter.shared.reloadAllTimelines()
        WidgetCenter.shared.reloadTimelines(ofKind: "StepsChart")
    }

    private func beginWidgetExitWindow() {
        guard widgetExitTask == .invalid else { return }
        let application = UIApplication.shared
        let ticket = WidgetExitTicket()
        ticket.store(application.beginBackgroundTask(withName: "steps.widget") {
            let ending = ticket.take()
            if ending != .invalid {
                application.endBackgroundTask(ending)
            }
        })
        widgetExitTask = ticket.peek()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let ending = ticket.take()
            self.widgetExitTask = .invalid
            if ending != .invalid {
                application.endBackgroundTask(ending)
            }
        }
    }

    /// The widgets read Health on their own, which lags the pedometer count on screen.
    /// Hand them the number the app is actually showing.
    private func publishWidgetSnapshot() {
        guard let day, !usingSample, Calendar.current.isDateInToday(day.date) else { return }
        let start = Calendar.current.startOfDay(for: day.date)
        let steps = day.stats.steps
        guard StepGoal.possible(steps), steps > 0 else { return }
        var offsets = day.points.map { $0.date.timeIntervalSince(start) }
        var series = day.points.map(\.cumulativeSteps)
        let possible = series.indices.filter { StepGoal.possible(series[$0]) }
        offsets = possible.map { offsets[$0] }
        series = possible.map { series[$0] }
        if series.last != steps {
            offsets.append(Date().timeIntervalSince(start))
            series.append(steps)
        }
        let snapshotPoints = zip(offsets, series).map { (date: start.addingTimeInterval($0.0), steps: $0.1) }
        if WalkingLedger.qualifies(steps) {
            RewardStore.shared.record([DaySteps(date: start, steps: steps)], goal: StepGoal.load())
        }
        WidgetSnapshot.saveToday(dayStart: start, steps: steps, cumulative: snapshotPoints)
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite) else { return }
        if !weeklyAverage.isEmpty {
            let average = WidgetAveragePayload(
                dayStart: start,
                offsets: weeklyAverage.map { $0.date.timeIntervalSince(start) },
                steps: weeklyAverage.map(\.steps)
            )
            if let averageData = try? JSONEncoder().encode(average) {
                defaults.set(averageData, forKey: WidgetSnapshot.averageKey)
            }
        }
        defaults.synchronize()
    }

    private func persistNow() {
        guard let day else { return }
        let start = Calendar.current.startOfDay(for: day.date)
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "steps.persist") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let snapshot = WalkSnapshot(
            savedAt: Date(),
            dayStart: start,
            usingSample: usingSample && Calendar.current.isDateInToday(start),
            day: day,
            totals: Calendar.current.isDateInToday(start) ? liveTotals : nil,
            timeline: healthTimeline
                .filter { Calendar.current.isDate($0.date, inSameDayAs: start) }
                .map { StepBucket(date: $0.date, steps: $0.steps) },
            fixes: []
        )
        WalkCache.save(snapshot)
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func makeLiveDay() -> WalkDay? {
        let start = Calendar.current.startOfDay(for: Date())
        let totals = liveTotals.map(clampedToToday).flatMap { StepGoal.possible($0.steps) ? $0 : nil }
        let timeline = believableTimeline(healthTimeline.filter { $0.date >= start })
        let points = buildLivePoints(start: start, totals: totals, timeline: timeline, phoneShape: phoneShape)
        let stats: DayStats
        if let totals, StepGoal.possible(totals.steps) {
            stats = DayStats(
                steps: totals.steps,
                meters: totals.meters > 0 ? totals.meters : (points.last?.cumulativeMeters ?? 0),
                activeSeconds: totals.activeSeconds > 0
                    ? totals.activeSeconds
                    : movingDuration(points),
                flights: totals.floors,
                calories: max(1, Int(Double(totals.steps) * 0.0465))
            )
        } else if !points.isEmpty {
            let walked = points.last?.cumulativeSteps ?? 0
            stats = DayStats(
                steps: StepGoal.possible(walked) ? walked : 0,
                meters: points.last?.cumulativeMeters ?? 0,
                activeSeconds: movingDuration(points),
                flights: 0,
                calories: max(0, Int(Double(points.last?.cumulativeSteps ?? 0) * 0.0465))
            )
        } else {
            return WalkDay(
                date: start,
                points: [],
                average: weeklyAverage,
                stats: DayStats(steps: 0, meters: 0, activeSeconds: 0, flights: 0, calories: 0),
                source: .live
            )
        }

        return WalkDay(
            date: start,
            points: points,
            average: weeklyAverage,
            stats: stats,
            source: .live
        )
    }

    private func movingDuration(_ points: [TrackPoint]) -> TimeInterval {
        zip(points, points.dropFirst()).reduce(0) { sum, pair in
            pair.1.isMoving ? sum + pair.1.date.timeIntervalSince(pair.0.date) : sum
        }
    }

    /// True when the buckets actually span the day. One bucket with every step draws as a vertical line.
    private func timelineHasSpread(_ timeline: [(date: Date, steps: Double)]) -> Bool {
        let total = timeline.reduce(0) { $0 + $1.steps }
        guard total > 0 else { return false }
        let biggest = timeline.map(\.steps).max() ?? 0
        let nonzero = timeline.filter { $0.steps > 0 }.count
        return nonzero >= 3 && biggest < total * 0.85
    }

    private func buildLivePoints(
        start: Date,
        totals: LiveTotals?,
        timeline: [(date: Date, steps: Double)],
        phoneShape: [(date: Date, steps: Int)]
    ) -> [TrackPoint] {
        var points: [TrackPoint] = []
        if !timelineHasSpread(timeline) {
            guard let totals, StepGoal.possible(totals.steps), phoneShape.contains(where: { $0.steps > 0 }) else { return [] }
            // Never redistribute an unplaced live increase across earlier minutes.
            for (index, sample) in phoneShape.enumerated() {
                let steps = min(totals.steps, sample.steps)
                points.append(
                    TrackPoint(
                        id: index,
                        date: sample.date,
                        latitude: 0,
                        longitude: 0,
                        cumulativeSteps: steps,
                        cumulativeMeters: Double(steps) * 0.712,
                        isMoving: steps > 0
                    )
                )
            }
            if let last = points.last, last.cumulativeSteps < totals.steps {
                points.append(
                    TrackPoint(
                        id: points.count,
                        date: Date(),
                        latitude: 0,
                        longitude: 0,
                        cumulativeSteps: totals.steps,
                        cumulativeMeters: max(last.cumulativeMeters, totals.meters),
                        isMoving: true
                    )
                )
            }
            return points
        }

        var cumulative = 0.0
        for (index, sample) in timeline.enumerated() {
            cumulative += sample.steps
            points.append(
                TrackPoint(
                    id: index,
                    date: sample.date,
                    latitude: 0,
                    longitude: 0,
                    cumulativeSteps: Int(cumulative.rounded()),
                    cumulativeMeters: cumulative * 0.712,
                    isMoving: sample.steps > 8
                )
            )
        }

        guard let totals, StepGoal.possible(totals.steps), let lastPoint = points.last, lastPoint.cumulativeSteps < totals.steps else {
            return points
        }
        let meters = max(lastPoint.cumulativeMeters, totals.meters)
        let now = Date()
        let tail = TrackPoint(
            id: points.count,
            date: now,
            latitude: 0,
            longitude: 0,
            cumulativeSteps: totals.steps,
            cumulativeMeters: meters,
            isMoving: true
        )
        // Slide the live tip forward instead of adding a point on every step.
        if Calendar.current.isDate(now, equalTo: lastPoint.date, toGranularity: .minute) {
            points[points.count - 1] = TrackPoint(
                id: lastPoint.id,
                date: now,
                latitude: 0,
                longitude: 0,
                cumulativeSteps: totals.steps,
                cumulativeMeters: meters,
                isMoving: true
            )
        } else {
            points.append(tail)
        }
        return points
    }

    private func startPedometerUpdates() {
        let start = Calendar.current.startOfDay(for: Date())
        pedometer.restartUpdates(from: start) { [weak self] totals in
            guard let self else { return }
            guard self.sessionDayStart == start else {
                self.rollToTodayIfNeeded()
                return
            }
            guard !self.usingSample else { return }
            self.adoptPhone(totals)
        }
    }

    /// While the app is open, read this phone every second and Health often enough to catch a watch.
    private func startLivePolling() {
        if phonePoll == nil {
            phonePoll = Task { @MainActor in
                while !Task.isCancelled {
                    await self.pullPhone()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                }
            }
        }
        if healthPoll == nil {
            healthPoll = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard !Task.isCancelled else { return }
                    guard StepSource.countsAll(), !self.usingSample else { continue }
                    let start = Calendar.current.startOfDay(for: Date())
                    guard self.sessionDayStart == start else { continue }
                    await self.pullHealthBaseline(from: start)
                }
            }
        }
    }

    private func pullPhone() async {
        guard !usingSample, PedometerService.isAvailable else { return }
        let start = Calendar.current.startOfDay(for: Date())
        guard sessionDayStart == start else {
            rollToTodayIfNeeded()
            return
        }
        guard let phone = await pedometer.query(from: start, to: Date()) else { return }
        adoptPhone(phone)
    }

    private func adoptPhone(_ phone: LiveTotals) {
        guard !usingSample else { return }
        if let latestPhone, phone.steps <= latestPhone.steps {
            if !timelineHasSpread(healthTimeline) { startPhoneShapeFetch() }
            return
        }
        latestPhone = phone
        if StepSource.countsAll() {
            stepClock.recordPhone(phone.steps)
        }
        publishSteps()
    }

    /// Health’s total already includes every device. `phoneSteps` is the part from this iPhone,
    /// so only the pedometer’s lead over that part is added on top.
    /// A Health query that never calls back must not hold the loading screen.
    private func pullHealthBaseline(from start: Date) async {
        guard StepSource.countsAll(), !usingSample, sessionDayStart == start else { return }
        await stopWaiting(after: 2) {
            await self.readHealthBaseline(from: start)
        }
    }

    private func readHealthBaseline(from start: Date) async {
        guard StepSource.countsAll(), !usingSample, sessionDayStart == start else { return }
        _ = await health.requestReadAccess()
        async let readingTask = health.stepReading(from: start, to: Date())
        async let totalsTask = health.totals(from: start, to: Date())
        // Keep fast live totals separate from the more expensive daily curve.
        let now = Date()
        let needsCurve = healthTimeline.last.map {
            !Calendar.current.isDate($0.date, equalTo: now, toGranularity: .minute)
        } ?? true
        let reading = await readingTask
        let totals = await totalsTask
        if sessionDayStart == start, StepSource.countsAll(), let reading {
            stepClock.recordHealth(
                steps: max(reading.steps, totals?.steps ?? 0),
                phoneStepsInHealth: reading.phoneSteps
            )
            if let totals {
                healthSnapshot = totals
            }
            publishSteps()
        }
        guard needsCurve || healthTimeline.isEmpty ||
                reading?.steps != Int(healthTimeline.reduce(0.0) { $0 + $1.steps }.rounded()) else { return }
        let samples = await health.stepTimeline(from: start, to: now)
        guard sessionDayStart == start, StepSource.countsAll() else { return }
        // A finer trace can arrive after the total has already been published.
        if !samples.isEmpty, !samples.elementsEqual(healthTimeline, by: { $0.steps == $1.steps }) {
            healthTimeline = samples
            rebuildLiveDay()
        }
    }

    /// Runs the work, but stops waiting if it has not finished. The work itself keeps going.
    private func stopWaiting(after seconds: Double, _ work: @escaping @MainActor () async -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = FirstResume()
            Task { @MainActor in
                await work()
                gate.run { continuation.resume() }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                gate.run { continuation.resume() }
            }
        }
    }

    private func publishSteps() {
        guard !usingSample else { return }
        if !timelineHasSpread(healthTimeline) {
            startPhoneShapeFetch()
        }
        guard latestPhone != nil || healthSnapshot != nil || stepClock.hasHealth else { return }
        let steps = StepSource.countsAll() ? stepClock.steps : (latestPhone?.steps ?? 0)
        guard steps > 0, StepGoal.possible(steps) else {
            // An impossible total must not stay on screen. A later real reading replaces it.
            if let liveTotals, !StepGoal.possible(liveTotals.steps) {
                self.liveTotals = nil
                rebuildLiveDay()
            }
            return
        }
        let merged = LiveTotals(
            steps: steps,
            meters: max(latestPhone?.meters ?? 0, healthSnapshot?.meters ?? 0),
            floors: max(latestPhone?.floors ?? 0, healthSnapshot?.floors ?? 0),
            activeSeconds: max(latestPhone?.activeSeconds ?? 0, healthSnapshot?.activeSeconds ?? 0)
        )
        if let liveTotals, StepGoal.possible(liveTotals.steps), merged.steps < liveTotals.steps { return }
        if merged == liveTotals { return }
        liveTotals = merged
        rebuildLiveDay()
    }

    /// Bucket totals that no person can walk are a bad Health read. Leave them out of the line.
    private func believableTimeline(_ timeline: [(date: Date, steps: Double)]) -> [(date: Date, steps: Double)] {
        let total = timeline.reduce(0) { $0 + $1.steps }
        guard total <= Double(StepGoal.maxInOneDay) else { return [] }
        return timeline
    }

    /// Reads this phone’s steps through the day so the line has a shape before Health’s buckets arrive.
    private func startPhoneShapeFetch() {
        if let phoneShapeBuiltAt, Calendar.current.isDate(phoneShapeBuiltAt, equalTo: Date(), toGranularity: .minute) { return }
        guard shapeFetch == nil else { return }
        let start = Calendar.current.startOfDay(for: Date())
        shapeFetch = Task { @MainActor in
            let end = Date()
            let marks = await self.pedometer.cumulativeSteps(from: start, to: end)
            guard !Task.isCancelled, self.sessionDayStart == start else { return }
            self.shapeFetch = nil
            self.phoneShapeBuiltAt = end
            guard !self.timelineHasSpread(self.healthTimeline) else { return }
            let usable = marks.filter { StepGoal.possible($0.steps) }
            guard usable.contains(where: { $0.steps > 0 }) else { return }
            self.phoneShape = usable
            self.rebuildLiveDay()
        }
    }

    private func phoneToday(from start: Date) async -> LiveTotals? {
        guard PedometerService.isAvailable else { return nil }
        return await pedometer.query(from: start, to: Date())
    }

    private func refreshTodayFromSensors(showLoadingIfEmpty: Bool, flush: Bool = false) async {
        rollToTodayIfNeeded()
        let start = Calendar.current.startOfDay(for: Date())
        loadCachedWeeklyAverage(start)
        if flush {
            startPedometerUpdates()
        }
        await stopWaiting(after: 4) {
            if let phone = await self.phoneToday(from: start) {
                self.adoptPhone(phone)
            }
        }
        if !usingSample, loadState != .ready || day == nil {
            applyLiveDay()
        }
        await stopWaiting(after: 4) {
            await self.health.enableStepDelivery {
                await StepRefresh.persistLatest()
            }
        }

        let countAll = StepSource.countsAll()
        if countAll {
            await pullHealthBaseline(from: start)
        } else if PedometerService.isAvailable {
            if let phone = await pedometer.query(from: start, to: Date()) {
                adoptPhone(phone)
            }
            // The same minute history powers phone-only mode and Health fallback.
            if !healthTimeline.isEmpty {
                healthTimeline = []
                rebuildLiveDay()
            }
            startPhoneShapeFetch()
        }
        guard StepSource.countsAll() == countAll else { return }
        if !usingSample {
            if loadState != .ready || day == nil {
                applyLiveDay()
            }
        } else if showLoadingIfEmpty, day == nil {
            loadState = .empty
        }
        flushToDisk()
        reloadWidget(force: true)
        scheduleWeeklyAverage(for: start)
        reportDayBuilt()
    }

    /// What this phone ended up with after reading its sensors: the total, where it came from, and whether the line has a shape.
    private func reportDayBuilt() {
        guard !usingSample else {
            Telemetry.shared.checkpoint("day_built", "sample day")
            return
        }
        guard let day else {
            Telemetry.shared.checkpoint("day_built", ok: false, "no day state=\(loadState)")
            return
        }
        let points = day.points.count
        let shaped = FriendStore.hasWalkShape(day)
        let source = StepSource.countsAll() ? "all-devices" : "this-phone"
        let detail = "steps=\(day.stats.steps) pts=\(points) shape=\(shaped ? "Y" : "N") src=\(source) "
            + "health=\(stepClock.hasHealth) buckets=\(healthTimeline.count) spread=\(timelineHasSpread(healthTimeline)) "
            + "phoneShape=\(phoneShape.count) avg=\(weeklyAverage.last?.steps ?? -1)"
        Telemetry.shared.checkpoint("day_built", ok: shaped || day.stats.steps == 0, detail)
    }

    private func loadCachedWeeklyAverage(_ start: Date) {
        guard weeklyAverageDay != start else { return }
        guard let cached = WeeklyAverageCache.load(for: start) else { return }
        weeklyAverage = cached
        weeklyAverageDay = start
    }

    private func scheduleWeeklyAverage(for start: Date) {
        guard weeklyAverageDay != start else { return }
        guard weeklyTask == nil else { return }
        weeklyTask = Task { [weak self] in
            let curve = await PedometerService.weeklyAverageCurve(before: start)
            guard let self else { return }
            self.weeklyTask = nil
            guard Calendar.current.isDate(start, inSameDayAs: Date()) else { return }
            self.weeklyAverage = curve
            self.weeklyAverageDay = start
            WeeklyAverageCache.save(dayStart: start, samples: curve)
            if !self.usingSample {
                self.applyLiveDay()
            }
            self.reloadWidget(force: true)
        }
    }

    private func listenForDayChanges() {
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rollToTodayIfNeeded()
                await self?.refreshTodayFromSensors(showLoadingIfEmpty: false)
            }
        }
        timeChangeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rollToTodayIfNeeded()
                await self?.refreshTodayFromSensors(showLoadingIfEmpty: false)
            }
        }
    }

    private func scheduleMidnightRollover() {
        midnightTask?.cancel()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let nextMidnight = calendar.date(byAdding: .day, value: 1, to: today) else { return }
        let delay = max(nextMidnight.timeIntervalSinceNow, 1)
        midnightTask = Task { @MainActor in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            rollToTodayIfNeeded()
            await refreshTodayFromSensors(showLoadingIfEmpty: false)
            scheduleMidnightRollover()
        }
    }
}

struct WidgetSnapshot: Codable {
    static let suite = "group.com.bryandebourbon.steps"
    static let key = "steps.widget.published"
    static let averageKey = "steps.widget.average"

    var dayStart: Date
    var steps: Int
    var offsets: [TimeInterval]
    var stepsSeries: [Int]

    /// Writes today’s count into the shared app group the widget reads.
    /// A zero or failed read is ignored, so a saved day is not wiped.
    static func saveToday(dayStart: Date, steps: Int, cumulative: [(date: Date, steps: Int)]) {
        guard steps > 0, StepGoal.possible(steps) else { return }
        if let existing = decode(storedData()),
           Calendar.current.isDate(existing.dayStart, inSameDayAs: dayStart),
           existing.steps > steps,
           StepGoal.possible(existing.steps) {
            return
        }
        var offsets = cumulative.map { $0.date.timeIntervalSince(dayStart) }
        var series = cumulative.map(\.steps)
        if series.last != steps {
            offsets.append(max(0, Date().timeIntervalSince(dayStart)))
            series.append(steps)
        }
        if offsets.isEmpty {
            offsets = [0, max(0, Date().timeIntervalSince(dayStart))]
            series = [0, steps]
        }
        let snapshot = WidgetSnapshot(dayStart: dayStart, steps: steps, offsets: offsets, stepsSeries: series)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        store(data)
        WeekSteps.rememberToday(steps)
    }

    /// Today’s saved count, when the widget file is still for this day.
    static func storedStepsToday() -> Int? {
        guard let snapshot = decode(storedData()),
              Calendar.current.isDateInToday(snapshot.dayStart),
              snapshot.steps > 0,
              StepGoal.possible(snapshot.steps) else { return nil }
        return snapshot.steps
    }

    /// The widget keeps a stale UserDefaults cache. The file is what it reads from disk.
    static func storedData() -> Data? {
        if let url = fileURL, let data = try? Data(contentsOf: url), !data.isEmpty {
            return data
        }
        return UserDefaults(suiteName: suite)?.data(forKey: key)
    }

    static func store(_ data: Data) {
        if let url = fileURL {
            try? data.write(to: url, options: .atomic)
        }
        let defaults = UserDefaults(suiteName: suite)
        defaults?.set(data, forKey: key)
        defaults?.synchronize()
    }

    private static func decode(_ data: Data?) -> WidgetSnapshot? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: suite)?
            .appendingPathComponent("widget-today.json")
    }
}

/// One background assertion. Ending it twice crashes, so only the first caller gets the identifier.
private final class WidgetExitTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UIBackgroundTaskIdentifier = .invalid

    func store(_ id: UIBackgroundTaskIdentifier) {
        lock.lock()
        self.id = id
        lock.unlock()
    }

    func peek() -> UIBackgroundTaskIdentifier {
        lock.lock()
        let current = id
        lock.unlock()
        return current
    }

    func take() -> UIBackgroundTaskIdentifier {
        lock.lock()
        let ending = id
        id = .invalid
        lock.unlock()
        return ending
    }
}

/// Reads the latest steps and writes the shared app group. The widget loads that copy.
@MainActor
enum StepRefresh {
    static var storeRefresh: (() async -> Void)?
    static var publishWidget: (() -> Void)?
    static var pushWidgetOnExit: (() -> Void)?
    private static var running = false

    static func persistLatest() async {
        guard !running else { return }
        running = true
        defer { running = false }
        // Health or the app asked for a step refresh. In the background, this is the wake that keeps friends current.
        Telemetry.shared.checkpoint("step_refresh")
        if let storeRefresh {
            await storeRefresh()
            return
        }
        await persistReadingSensors()
    }

    private static func persistReadingSensors() async {
        let start = Calendar.current.startOfDay(for: Date())
        let now = Date()
        let phone = await PedometerService().query(from: start, to: now)?.steps ?? 0
        var steps = phone
        var cumulative: [(date: Date, steps: Int)] = []
        if StepSource.countsAll(),
           let totals = await HealthKitService.shared.totals(from: start, to: now),
           StepGoal.possible(totals.steps) {
            steps = max(steps, totals.steps)
            var running = 0.0
            for bucket in await HealthKitService.shared.stepTimeline(from: start, to: now) {
                running += bucket.steps
                guard running <= Double(StepGoal.maxInOneDay) else { break }
                cumulative.append((bucket.date, Int(running.rounded())))
            }
        }
        guard steps > 0, StepGoal.possible(steps) else { return }
        if WalkingLedger.qualifies(steps) {
            RewardStore.shared.record([DaySteps(date: start, steps: steps)], goal: StepGoal.load())
        }
        WidgetSnapshot.saveToday(dayStart: start, steps: steps, cumulative: cumulative)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

private struct WidgetAveragePayload: Codable {
    var dayStart: Date
    var offsets: [TimeInterval]
    var steps: [Int]
}

private enum WeeklyAverageCache {
    private struct Stored: Codable {
        var dayStart: Date
        var offsets: [TimeInterval]
        var steps: [Int]
    }

    private static let key = "steps.weeklyAverage"

    static func load(for dayStart: Date) -> [AverageSample]? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              Calendar.current.isDate(stored.dayStart, inSameDayAs: dayStart),
              stored.offsets.count == stored.steps.count,
              stored.steps.contains(where: { $0 > 0 }) else { return nil }
        return zip(stored.offsets, stored.steps).enumerated().map { index, pair in
            AverageSample(id: index, date: dayStart.addingTimeInterval(pair.0), steps: pair.1)
        }
    }

    static func save(dayStart: Date, samples: [AverageSample]) {
        let stored = Stored(
            dayStart: dayStart,
            offsets: samples.map { $0.date.timeIntervalSince(dayStart) },
            steps: samples.map(\.steps)
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
