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
    private(set) var importing = false
    private(set) var healthStatus = "Checking Apple Health…"
    private(set) var cloudStatus = "Checking private iCloud…"
    private(set) var syncing = false
    private var ledger = WalkingLedger()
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
        lastImport = now
        healthStatus = "Apple Health history updated."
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
                    cloudStatus = "Coin balance and unlocks synced with private iCloud."
                    return
                }
            } catch {
                cloudStatus = purchase == nil ? "Coins saved locally. Tap to retry iCloud." : "Couldn’t confirm unlock. Reconnect to iCloud and retry."
            }
        }
    }
}
