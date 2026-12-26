import CloudKit
import Foundation
import Observation
import WidgetKit

@MainActor @Observable
final class RewardStore {
    static let shared = RewardStore()
    private(set) var totals = WalkingLedger.Totals()
    private(set) var wallet = WalkWallet()
    private(set) var equipped = Set<WalkStyle>()
    private(set) var coinSteps = 0
    private(set) var importing = false
    private(set) var healthStatus = "Checking Apple Health…"
    private(set) var cloudStatus = "Checking private iCloud…"
    private(set) var syncing = false
    private var ledger = WalkingLedger()

    func recentRewards() -> [WalkingLedger.Progress] {
        guard countingFrom != nil else { return [] }
        return ledger.recentProgress(today: Date())
    }

    func streakHistory(months: Int = 3) -> [WalkingLedger.Progress] {
        guard countingFrom != nil else { return [] }
        return ledger.streakHistory(today: Date(), months: months)
    }

    func qualified(on date: Date) -> Bool {
        if ledger.qualifies(on: WalkingLedger.index(date)) { return true }
        return WalkingLedger.qualifies(max(ledger.recordedSteps(on: date), cachedSteps(on: date)))
    }

    private func cachedSteps(on date: Date) -> Int {
        WeekSteps.cached(length: 40).first { Calendar.current.isDate($0.date, inSameDayAs: date) }?.steps ?? 0
    }

    func savedDailySteps(length: Int) -> [DaySteps] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let span = max(length, 1)
        let cached = Dictionary(uniqueKeysWithValues: WeekSteps.cached(length: span).map { ($0.date, $0.steps) })
        return (0..<span).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -(span - 1) + offset, to: today) else { return nil }
            let steps = max(ledger.recordedSteps(on: date), cached[date] ?? 0)
            return DaySteps(date: date, steps: steps)
        }
    }

    func loadDailySteps(length: Int) async -> [DaySteps] {
        var days = savedDailySteps(length: length)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = days.first?.date,
              let end = calendar.date(byAdding: .day, value: 1, to: today),
              HealthKitService.isAvailable else { return days }
        _ = await HealthKitService.shared.requestReadAccess()
        guard let fresh = await HealthKitService.shared.dailyStepCounts(from: start, to: end) else { return days }
        days = days.map { day in
            DaySteps(date: day.date, steps: max(day.steps, fresh[day.date] ?? 0))
        }
        return days
    }
    private var owner = UserDefaults.standard.string(forKey: "rewards.owner") ?? ""
    private var pending = false
    private var revision = 0
    private var lastImport: Date?
    private(set) var countingFrom: Date?
    private var activeCode: String?
    private var lastDay = 0
    private let container = CKContainer(identifier: "iCloud.com.bryandebourbon.steps")
    private let directory: URL
    private var file: URL { directory.appending(path: "credits-" + (activeCode ?? "pending") + ".plist") }
    private var walletKey: String { "rewards.wallet." + owner }
    private var styleKey: String { "rewards.style." + owner }

    private init() {
        var dir = URL.applicationSupportDirectory.appending(path: "LocalWalkingCredits", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        directory = dir
        loadWallet()
        loadCoinSteps()
    }

    private func prepareAccount() -> Bool {
        let friends = FriendStore.shared
        guard let code = FriendCode.normalize(friends.code), let created = friends.accountCreated else {
            totals = .init()
            publishAccessories(clear: true)
            activeCode = nil
            countingFrom = nil
            healthStatus = "Waiting for the Steps account creation date. Connect to iCloud and retry."
            return false
        }
        let start = Calendar.current.startOfDay(for: created)
        if activeCode == code && countingFrom == start { return true }
        activeCode = code
        countingFrom = start
        lastImport = nil
        lastDay = WalkingLedger.index(Date())
        let old = directory.appending(path: "credits.plist")
        let migrate = !FileManager.default.fileExists(atPath: file.path) &&
            FileManager.default.fileExists(atPath: old.path) &&
            UserDefaults.standard.string(forKey: "rewards.migratedAccount") == nil
        let source = migrate ? old : file
        ledger = WalkingLedger()
        if let data = try? Data(contentsOf: source),
           let saved = try? PropertyListDecoder().decode(WalkingLedger.self, from: data) {
            ledger = saved
        }
        ledger.alignSavedDays(accountStart: start)
        ledger.startCounting(on: WalkingLedger.index(start), today: lastDay)
        totals = ledger.totals(today: lastDay)
        noteExistingSpends()
        publishAccessories()
        if persistLedger(), migrate {
            UserDefaults.standard.set(code, forKey: "rewards.migratedAccount")
            try? FileManager.default.removeItem(at: old)
        }
        return true
    }

    @discardableResult
    private func persistLedger() -> Bool {
        do {
            try PropertyListEncoder().encode(ledger).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            healthStatus = "Couldn’t save walking days on this device."
            return false
        }
    }

    /// Share only the account-scoped counters and rollover information with WidgetKit.
    private func publishAccessories(clear: Bool = false) {
        guard let group = UserDefaults(suiteName: StepGoal.suite) else { return }
        let key = "steps.accessories.v1"
        let snapshot: [String: Int]? = clear ? nil : [
            "day": lastDay, "days": totals.days, "streak": totals.streak,
            "qualified": totals.countedToday ? 1 : 0
        ]
        guard (group.dictionary(forKey: key) as? [String: Int]) != snapshot else { return }
        group.set(snapshot, forKey: key)
        group.synchronize()
        for kind in ["StepsOverTenK", "StepsWalkingStreak"] {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    private func loadWallet() {
        wallet = UserDefaults.standard.data(forKey: walletKey).flatMap {
            try? JSONDecoder().decode(WalkWallet.self, from: $0)
        } ?? WalkWallet()
        wallet.earned = max(wallet.earned, totals.earned)
        equipped = Set((UserDefaults.standard.stringArray(forKey: styleKey) ?? []).compactMap(WalkStyle.init(rawValue:))).intersection(wallet.owned)
    }

    private func saveWallet() {
        if let data = try? JSONEncoder().encode(wallet) { UserDefaults.standard.set(data, forKey: walletKey) }
        UserDefaults.standard.set(equipped.map(\.rawValue), forKey: styleKey)
    }

    private func loadCoinSteps() {
        let today = WalkCache.dayKey(Date())
        if UserDefaults.standard.string(forKey: "rewards.coinSteps.day") == today {
            coinSteps = UserDefaults.standard.integer(forKey: "rewards.coinSteps.count")
        } else {
            coinSteps = 0
        }
    }

    private func saveCoinSteps() {
        UserDefaults.standard.set(WalkCache.dayKey(Date()), forKey: "rewards.coinSteps.day")
        UserDefaults.standard.set(coinSteps, forKey: "rewards.coinSteps.count")
    }

    func record(_ days: [DaySteps], goal: Int) {
        guard prepareAccount() else { return }
        let today = WalkingLedger.index(Date())
        var changed = today != lastDay
        for day in days {
            if ledger.add(day.steps, day: WalkingLedger.index(day.date), today: today, goal: goal) { changed = true }
        }
        guard changed else { return }
        lastDay = today
        totals = ledger.totals(today: today)
        publishAccessories()
        persistLedger()
        if totals.earned > wallet.earned {
            wallet.earned = totals.earned
            saveWallet()
            sync()
        }
        noteExistingSpends()
    }

    func refresh(force: Bool = false) async {
        guard !importing else { return }
        if FriendStore.shared.accountCreated == nil { await FriendStore.shared.ensureIdentity() }
        guard prepareAccount(), let earliest = countingFrom, !importing else { return }
        let account = activeCode
        let now = Date()
        let calendar = Calendar.current
        let goal = StepGoal.load()
        record([], goal: goal)
        if !force, let lastImport, calendar.isDateInToday(lastImport), now.timeIntervalSince(lastImport) < 3600 { return }
        importing = true
        defer { importing = false }
        guard HealthKitService.isAvailable, await HealthKitService.shared.requestReadAccess() else {
            healthStatus = "Apple Health unavailable. Saved walking days still count."
            return
        }
        let start: Date
        if !force, let lastImport, let recent = calendar.date(byAdding: .day, value: -2, to: lastImport) {
            start = max(earliest, calendar.startOfDay(for: recent))
        } else {
            start = earliest
        }
        guard let counts = await HealthKitService.shared.dailyStepCounts(from: start, to: now),
              counts.values.contains(where: { $0 > 0 && StepGoal.possible($0) }) else {
            healthStatus = "Couldn’t read Apple Health. Your saved rewards are still here."
            return
        }
        guard account == FriendStore.shared.code, earliest == countingFrom else { return }
        record(counts.map { DaySteps(date: $0.key, steps: $0.value) }, goal: goal)
        await checkWalkingEvents(since: start)
        guard account == activeCode, earliest == countingFrom else { return }
        lastImport = now
        healthStatus = "Apple Health history updated."
    }

    func checkWalkingEvents(since start: Date = Calendar.current.startOfDay(for: Date())) async {
        guard let account = activeCode, let earliest = countingFrom, HealthKitService.isAvailable else { return }
        let now = Date()
        var rainyHours = Set<Date>()
        for weather in StationHistory.shared.journal.values {
            for window in weather.windows where window.kind == .rain {
                var date = window.start
                while date < min(now, window.end) {
                    if date >= earliest, ledger.qualifies(on: WalkingLedger.index(date)) { rainyHours.insert(date) }
                    date = date.addingTimeInterval(3600)
                }
            }
        }
        let firstRain = rainyHours.min().map { Calendar.current.startOfDay(for: $0) }
        let from = min(firstRain ?? start, start)
        let events = await HealthKitService.shared.walkingEvents(from: max(earliest, from), to: now, rainyHours: rainyHours)
        guard activeCode == account, account == FriendStore.shared.code, earliest == countingFrom,
              !events.earned.isEmpty else { return }
        let previous = totals
        ledger.recordTimedAwards(events, today: WalkingLedger.index(now))
        totals = ledger.totals(today: lastDay)
        if previous != totals { persistLedger() }
    }

    func recordCongrats(from account: String, sentAt date: Date) {
        guard account == FriendStore.shared.code, prepareAccount(), activeCode == account else { return }
        let day = WalkingLedger.index(date)
        guard totals.badgeDays[.cheer]?.contains(day) != true else { return }
        ledger.unlock(.cheer, day: day, today: WalkingLedger.index(Date()))
        totals = ledger.totals(today: lastDay)
        persistLedger()
    }

    struct SocialCheck: Equatable {
        let account: String
        let day: Int
        let allFinished: Bool
        let nudge: Date?
    }

    func socialCheck(for day: WalkDay, friends: FriendStore) -> SocialCheck? {
        let now = Date()
        guard day.source == .live, Calendar.current.isDate(day.date, inSameDayAs: now),
              day.stats.steps >= 10_000, StepGoal.possible(day.stats.steps),
              let account = activeCode, account == friends.code else { return nil }
        let completed = Set(friends.friends.compactMap { friend -> String? in
            guard let sample = friend.samples.last, Calendar.current.isDate(sample.date, inSameDayAs: now),
                  sample.steps >= 10_000, StepGoal.possible(sample.steps) else { return nil }
            return friend.id
        })
        let allFinished = friends.folders.contains {
            WalkingLedger.groupFinished($0.codes.filter { $0 != account }, completed: completed)
        }
        return SocialCheck(account: account, day: WalkingLedger.index(now), allFinished: allFinished,
                           nudge: friends.receivedToday.nudges.map(\.date).min())
    }

    func checkSocialAwards(_ check: SocialCheck) async {
        guard check.account == activeCode, check.day == WalkingLedger.index(Date()) else { return }
        if check.allFinished && totals.badgeDays[.together]?.contains(check.day) != true {
            ledger.unlock(.together, day: check.day, today: check.day)
            totals = ledger.totals(today: check.day)
            persistLedger()
        }
        guard let nudge = check.nudge, totals.badgeDays[.response]?.contains(check.day) != true,
              Calendar.current.isDateInToday(nudge), HealthKitService.isAvailable else { return }
        let timeline = await HealthKitService.shared.todayStepTimeline()
        guard check.account == activeCode, check.account == FriendStore.shared.code,
              check.day == WalkingLedger.index(Date()), !Task.isCancelled,
              WalkingLedger.responded(to: nudge, timeline: timeline) else { return }
        ledger.unlock(.response, day: check.day, today: check.day)
        totals = ledger.totals(today: check.day)
        persistLedger()
    }

    func spendCoinForStep() -> Bool {
        guard wallet.spendCoinForStep() else { return false }
        saveWallet()
        recordSpend()
        sync()
        return true
    }

    func recordSpend() {
        guard prepareAccount() else { return }
        noteExistingSpends()
    }

    private func coinsSpent() -> Int {
        wallet.stepSpends + wallet.owned.reduce(0) { $0 + $1.cost }
    }

    private func noteExistingSpends() {
        let today = WalkingLedger.index(Date())
        let spent = coinsSpent()
        var changed = false
        func keep(_ event: WalkingLedger.Event, earned: Bool) {
            guard earned, totals.badgeDays[event]?.isEmpty != false else { return }
            ledger.unlock(event, day: today, today: today)
            changed = true
        }
        keep(.firstCoin, earned: spent >= 1)
        keep(.nestEgg, earned: wallet.earned >= 100 && spent < 10)
        if spent > 100 {
            keep(.spender, earned: true)
        } else if totals.badgeDays[.spender]?.isEmpty == false {
            ledger.revoke(.spender)
            changed = true
        }
        guard changed else { return }
        totals = ledger.totals(today: lastDay)
        persistLedger()
    }

    func creditCoinStep() {
        loadCoinSteps()
        coinSteps += 1
        saveCoinSteps()
    }

    @discardableResult
    func recordWalkingBuddies(on date: Date, account: String) -> Bool {
        guard account == FriendStore.shared.code, prepareAccount(), activeCode == account else { return false }
        let day = WalkingLedger.index(date)
        let today = WalkingLedger.index(Date())
        guard let firstDay = ledger.firstDay, day >= firstDay, day <= today else { return false }
        if totals.badgeDays[.walkingBuddies]?.contains(day) == true { return true }
        let previous = ledger
        ledger.unlock(.walkingBuddies, day: day, today: today)
        let updated = ledger.totals(today: today)
        guard persistLedger() else {
            ledger = previous
            return false
        }
        totals = updated
        return true
    }

    func select(_ item: WalkStyle) {
        if wallet.owned.contains(item) {
            if equipped.contains(item) { equipped.remove(item) } else { equipped.insert(item) }
            saveWallet()
        } else if !syncing && wallet.balance >= item.cost {
            sync(purchase: item)
        }
    }

    func accountChanged() {
        publishAccessories(clear: true)
        activeCode = nil
        countingFrom = nil
        totals = .init()
        coinSteps = 0
        UserDefaults.standard.removeObject(forKey: "rewards.coinSteps.day")
        UserDefaults.standard.removeObject(forKey: "rewards.coinSteps.count")
        revision += 1
        owner = ""
        UserDefaults.standard.removeObject(forKey: "rewards.owner")
        loadWallet()
        sync()
    }

    func sync(purchase: WalkStyle? = nil) {
        guard !syncing else { pending = true; return }
        syncing = true
        cloudStatus = "Syncing private iCloud…"
        let stamp = revision
        Task {
            defer {
                syncing = false
                if pending { pending = false; sync() }
            }
            do {
                let account = try await container.userRecordID().recordName
                guard stamp == revision else { return }
                if owner != account {
                    owner = account
                    UserDefaults.standard.set(account, forKey: "rewards.owner")
                    loadWallet()
                }
                let db = container.privateCloudDatabase
                let id = CKRecord.ID(recordName: "walking-wallet-v1")
                for attempt in 0..<3 {
                    let row: CKRecord
                    do { row = try await db.record(for: id) }
                    catch let error as CKError where error.code == .unknownItem {
                        row = CKRecord(recordType: "DayChart", recordID: id)
                    }
                    guard stamp == revision else { return }
                    var remote = WalkWallet()
                    if row.recordChangeTag != nil {
                        guard let raw = row["samples"] as? String else { throw CocoaError(.coderReadCorrupt) }
                        remote = try JSONDecoder().decode(WalkWallet.self, from: Data(raw.utf8))
                    }
                    var next = wallet.merged(with: remote)
                    if let purchase, !next.owned.contains(purchase), !next.buy(purchase) {
                        wallet = next
                        saveWallet()
                        cloudStatus = "Balance updated. You need more coins."
                        return
                    }
                    if next != remote {
                        row["samples"] = String(decoding: try JSONEncoder().encode(next), as: UTF8.self) as NSString
                        do { _ = try await db.save(row) }
                        catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 { continue }
                    }
                    guard stamp == revision else { return }
                    wallet = wallet.merged(with: next)
                    if let purchase { equipped.insert(purchase) }
                    saveWallet()
                    noteExistingSpends()
                    cloudStatus = "Coin balance and unlocks synced with private iCloud."
                    return
                }
            } catch {
                cloudStatus = purchase == nil ? "Coins saved locally. Tap to retry iCloud." : "Couldn’t confirm unlock. Reconnect to iCloud and retry."
            }
        }
    }
}
