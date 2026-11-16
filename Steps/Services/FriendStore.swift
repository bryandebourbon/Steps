import CloudKit
import CoreImage
import Foundation
import Observation
import UIKit
import UserNotifications
import WidgetKit

struct FriendSample: Identifiable, Equatable {
    let id: Int
    let date: Date
    let steps: Int
}

struct FriendCurve: Identifiable, Equatable {
    let id: String
    var name: String
    var colorIndex: Int
    var samples: [FriendSample]

    var steps: Int { samples.last?.steps ?? 0 }
}

struct FriendHistory: Equatable {
    var totals: [DaySteps] = []
    var curves: [String: [FriendSample]] = [:]
}

private struct CachedCurve: Codable {
    var code: String
    var offsets: [TimeInterval]
    var steps: [Int]
}

private struct FriendDayCache: Codable {
    var day: String
    var curves: [CachedCurve]
}

private struct WidgetFriendSnapshot: Codable {
    var code: String
    var name: String
    var colorIndex: Int
    var offsets: [TimeInterval]
    var steps: [Int]
    var photo: Data? = nil
    var weekKeys: [String]? = nil
    var weekSteps: [Int]? = nil
    var savedDay: String? = nil
}

private struct SavedFriend: Codable, Equatable {
    var code: String
    var name: String
    var colorIndex: Int
}

struct FriendFolder: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var kind: Kind
    var codes: [String]

    enum Kind: String, Codable {
        case family
        case friends
        case custom
    }
}

@MainActor
@Observable
final class FriendStore {
    static let shared = FriendStore()
    static let friendLimit = 5

    private(set) var friends: [FriendCurve] = []
    /// Past days already shared on each friend's Walker record, plus any DayChart rows.
    private(set) var pastDays: [String: FriendHistory] = [:] {
        didSet { saveWeekTotals() }
    }
    private(set) var message: String?
    /// Set when this phone will not show a nudge until Steps is opened.
    private(set) var nudgeDeliveryNote: String?
    var displayName: String {
        didSet {
            defaults.set(displayName, forKey: Self.nameKey)
            UserDefaults(suiteName: WidgetSnapshot.suite)?.set(displayName, forKey: Self.widgetNameKey)
            guard !applyingCloud else { return }
            pushIdentityToICloud()
            namePublish?.cancel()
            namePublish = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                await self?.updatePublicName()
            }
        }
    }

    /// Home-screen widgets draw friend lines when this is on. Missing value means on.
    var showOnWidget: Bool {
        didSet {
            guard showOnWidget != oldValue else { return }
            publishWidgetFriends()
        }
    }

    private(set) var folders: [FriendFolder] = []
    var selectedFolderID: String? {
        didSet {
            guard selectedFolderID != oldValue else { return }
            defaults.set(selectedFolderID, forKey: Self.selectedFolderKey)
        }
    }

    private(set) var code: String

    private let defaults = UserDefaults.standard
    private let ubiquitous = NSUbiquitousKeyValueStore.default
    private let container = CKContainer(identifier: "iCloud.com.bryandebourbon.steps")
    private var saved: [SavedFriend] = []
    private var applyingCloud = false
    private var identityReady = false
    private var adoptedCloudName = false
    private var resolveTask: Task<Void, Never>?
    private var ubiquityObserver: NSObjectProtocol?
    private var poll: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var openFetch: Task<Void, Never>?
    private var namePublish: Task<Void, Never>?
    private var cloudChain: Task<Bool, Never>?
    private var lastUpload = Date.distantPast
    private var lastPayload = ""
    private(set) var memberPhotos: [String: UIImage] = [:]
    private(set) var profileShared = true
    private var directoryCache: [MemberProfile] = []
    private var directoryCachedAt = Date.distantPast
    private var photoMisses = Set<String>()
    private var nudgeSubscriptionFor: String?
    private var canonicalPhotos: [String: Data] = [:]
    private var canonicalFetchedAt = Date.distantPast

    private static let nameKey = "steps.friendName"
    private static let codeKey = "steps.friendCode"
    private static let savedKey = "steps.savedFriends"
    private static let showOnWidgetKey = "steps.widget.showFriends"
    private static let widgetFriendsKey = "steps.widget.friends"
    private static let curveKey = "steps.friendDayCache"
    private static let weekTotalsKey = "steps.friend.weekTotals"
    private static let widgetNameKey = "steps.displayName"
    private static let nudgeOwner = "nudge"
    private static let seenNudgesKey = "steps.nudges.seen"
    private static let friendPhotosKey = "steps.friendPhotos"
    private static let foldersKey = "steps.friendFolders"
    private static let selectedFolderKey = "steps.selectedFolder"
    private static let widgetFoldersKey = "steps.widget.folders"
    /// Public Walker row this account owns. Everyone reads friend photos from it.
    private static let portraitRecordName = "portraits"
    private static let alphabet = FriendCode.alphabet

    init() {
        if let existing = defaults.string(forKey: Self.codeKey), FriendCode.normalize(existing) != nil {
            code = existing
        } else {
            code = ""
        }
        let name = defaults.string(forKey: Self.nameKey) ?? ""
        displayName = name
        let shared = UserDefaults(suiteName: WidgetSnapshot.suite)
        shared?.set(name, forKey: Self.widgetNameKey)
        if let shared, shared.object(forKey: Self.showOnWidgetKey) != nil {
            showOnWidget = shared.bool(forKey: Self.showOnWidgetKey)
        } else {
            showOnWidget = true
        }
        applyStoredFriendPhotos()
        loadWeekTotals()
        if let data = defaults.data(forKey: Self.savedKey),
           let decoded = try? JSONDecoder().decode([SavedFriend].self, from: data) {
            saved = Array(decoded.prefix(Self.friendLimit))
            reloadSavedFriends()
            publishWidgetFriends()
        }
        loadFolders()
        ubiquityObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: ubiquitous,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applyExternalIdentity()
            }
        }
        ubiquitous.synchronize()
    }

    func start(day: WalkDay?) {
        Task {
            await self.ensureIdentity()
            await self.ensureSubscription()
        }
        if let day { scheduleUpload(day, force: true) }
        guard poll == nil else { return }
        poll = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                ticks += 1
                if ticks.isMultiple(of: 4) {
                    await self?.refresh()
                } else {
                    await self?.deliverRecentNudges()
                }
            }
        }
    }

    func note(_ day: WalkDay) {
        scheduleUpload(day, force: false)
    }

    func publishNow(_ day: WalkDay) {
        scheduleUpload(day, force: true)
    }

    func add(code raw: String) async -> Bool {
        await add(code: raw, announceFailure: true)
    }

    /// Nearby tap can arrive before the other phone’s first upload has finished.
    func addFromNearby(code: String) async -> Bool {
        for attempt in 0..<6 {
            if await add(code: code, announceFailure: false) {
                message = "Added."
                return true
            }
            if message == "Already added." || message == "That’s your code." || message == "Five friends is the limit." {
                return false
            }
            if attempt == 5 {
                message = "Couldn’t add them yet. Hold the phones together again."
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        return false
    }

    private func add(code raw: String, announceFailure: Bool) async -> Bool {
        guard let code = FriendCode.normalize(raw) else {
            if announceFailure { message = "Enter the 6-character code." }
            return false
        }
        guard code != self.code else {
            message = "That’s your code."
            return false
        }
        guard !saved.contains(where: { $0.code == code }) else {
            message = "Already added."
            return false
        }
        if let mine = await parties(of: self.code) {
            if mine.contains(code) {
                message = "Already added."
                return false
            }
            guard mine.count < Self.friendLimit else {
                message = "Five friends is the limit."
                return false
            }
        } else if saved.count >= Self.friendLimit {
            message = "Five friends is the limit."
            return false
        }
        if let theirs = await parties(of: code), !theirs.contains(self.code), theirs.count >= Self.friendLimit {
            if announceFailure { message = "They already have five friends." }
            return false
        }
        let record: CKRecord
        do {
            record = try await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: code))
        } catch let error as CKError where error.code == .unknownItem {
            if announceFailure { message = "No one is sharing that code yet." }
            return false
        } catch {
            if announceFailure { message = "Couldn’t look up that code. Check iCloud and try again." }
            return false
        }
        let name = (record["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? code
        let used = Set(saved.map(\.colorIndex))
        let color = (0..<Self.friendLimit).first { !used.contains($0) } ?? saved.count
        let friend = SavedFriend(code: code, name: name, colorIndex: color)
        guard await saveFriendship(friend) else {
            if announceFailure { message = "Couldn't save that friend to iCloud." }
            return false
        }
        saved.append(friend)
        persistSaved()
        message = "Added."
        await refresh()
        return true
    }

    /// Disconnects this phone. The old code, steps, and friendships stay in iCloud.
    func resetCode() async {
        await ensureIdentity()
        guard identityReady else { return }
        if let cloudChain { _ = await cloudChain.value }
        let previous = code
        await deleteAccount(code: previous)
        var made = previous
        repeat {
            made = String((0..<6).map { _ in Self.alphabet.randomElement()! })
        } while made == previous
        code = made
        defaults.set(made, forKey: Self.codeKey)
        lastPayload = ""
        lastUpload = .distantPast
        saved = []
        friends = []
        message = nil
        persistSaved()
        let start = Calendar.current.startOfDay(for: Date())
        remember([], day: Self.dayKey(start), start: start)
        publishWidgetFriends()
        pushIdentityToICloud()
        _ = await ensurePublicRecord()
    }

    /// This iCloud account’s code, name, and friends. A reinstall reads them back instead of minting a new code.
    func ensureIdentity() async {
        await resolveIdentity()
        guard identityReady else { return }
        _ = await ensurePublicRecord()
        guard !adoptedCloudName else { return }
        adoptedCloudName = true
        await adoptCloudName()
    }

    private func resolveIdentity() async {
        if identityReady { return }
        if let resolveTask {
            await resolveTask.value
            return
        }
        let task = Task { @MainActor in
            await self.resolveIdentityBody()
        }
        resolveTask = task
        await task.value
        resolveTask = nil
    }

    private func resolveIdentityBody() async {
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return }
        ubiquitous.synchronize()

        if let remote = FriendCode.normalize(ubiquitous.string(forKey: Self.codeKey) ?? "") {
            applyAccount(code: remote, name: ubiquitous.string(forKey: Self.nameKey), friendsData: ubiquitous.data(forKey: Self.savedKey))
            if let owned = await ownedRecords(),
               !owned.contains(where: { $0.recordID.recordName == remote }),
               let record = Self.established(owned) {
                let kept = record.recordID.recordName
                applyingCloud = true
                code = kept
                defaults.set(kept, forKey: Self.codeKey)
                applyingCloud = false
            }
            identityReady = true
            pushIdentityToICloud()
            _ = await ensurePublicRecord()
            return
        }

        let owned = await ownedRecords()
        guard let owned else { return }
        if let record = Self.established(owned) {
            let kept = record.recordID.recordName
            applyingCloud = true
            code = kept
            defaults.set(kept, forKey: Self.codeKey)
            let recordName = (record["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if displayName.isEmpty, !recordName.isEmpty, recordName.caseInsensitiveCompare(kept) != .orderedSame {
                displayName = recordName
            }
            applyingCloud = false
            identityReady = true
            pushIdentityToICloud()
            _ = await ensurePublicRecord()
            return
        }

        if FriendCode.normalize(code) == nil {
            let made = String((0..<6).map { _ in Self.alphabet.randomElement()! })
            code = made
            defaults.set(made, forKey: Self.codeKey)
        }
        identityReady = true
        pushIdentityToICloud()
        _ = await ensurePublicRecord()
        await ensureNudgeSubscription()
    }

    private func applyAccount(code remote: String, name: String?, friendsData: Data?) {
        applyingCloud = true
        code = remote
        defaults.set(remote, forKey: Self.codeKey)
        if let name {
            displayName = name
        }
        if let friendsData, let decoded = try? JSONDecoder().decode([SavedFriend].self, from: friendsData) {
            saved = Array(decoded.prefix(Self.friendLimit))
            if let data = try? JSONEncoder().encode(saved) {
                defaults.set(data, forKey: Self.savedKey)
            }
            reloadSavedFriends()
        }
        applyingCloud = false
    }

    private func applyExternalIdentity() {
        guard identityReady else { return }
        guard let remote = FriendCode.normalize(ubiquitous.string(forKey: Self.codeKey) ?? "") else { return }
        applyAccount(code: remote, name: ubiquitous.string(forKey: Self.nameKey), friendsData: ubiquitous.data(forKey: Self.savedKey))
        Task {
            _ = await self.ensurePublicRecord()
            await self.ensureNudgeSubscription()
        }
    }

    /// The account’s original code: a real name beats a code-named row, and the oldest of those wins.
    private static func established(_ records: [CKRecord]) -> CKRecord? {
        records.min { a, b in
            let an = hasRealName(a)
            let bn = hasRealName(b)
            if an != bn { return an && !bn }
            let ad = a.creationDate ?? .distantFuture
            let bd = b.creationDate ?? .distantFuture
            if ad != bd { return ad < bd }
            let aSteps = (a["steps"] as? NSNumber)?.intValue ?? 0
            let bSteps = (b["steps"] as? NSNumber)?.intValue ?? 0
            return aSteps > bSteps
        }
    }

    private static func hasRealName(_ record: CKRecord) -> Bool {
        let code = record.recordID.recordName
        let name = (record["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !name.isEmpty && name.caseInsensitiveCompare(code) != .orderedSame
    }

    /// nil means the lookup failed. An empty array means this account has no rows yet.
    private func ownedRecords() async -> [CKRecord]? {
        let userID: CKRecord.ID
        do {
            userID = try await container.userRecordID()
        } catch {
            return nil
        }
        let query = CKQuery(recordType: "Walker", predicate: NSPredicate(value: true))
        let matches: [(CKRecord.ID, Result<CKRecord, Error>)]
        do {
            let page = try await container.publicCloudDatabase.records(matching: query, resultsLimit: 200)
            matches = page.matchResults
        } catch {
            return nil
        }
        return matches.compactMap { _, result in
            guard case .success(let record) = result else { return nil }
            guard record.recordID.recordName != Self.portraitRecordName else { return nil }
            guard record.creatorUserRecordID?.recordName == userID.recordName else { return nil }
            return record
        }
    }

    private func pushIdentityToICloud() {
        guard identityReady, FriendCode.normalize(code) != nil else { return }
        ubiquitous.set(code, forKey: Self.codeKey)
        ubiquitous.set(displayName, forKey: Self.nameKey)
        if let data = try? JSONEncoder().encode(saved) {
            ubiquitous.set(data, forKey: Self.savedKey)
        }
        ubiquitous.synchronize()
    }

    private func reloadSavedFriends() {
        let start = Calendar.current.startOfDay(for: Date())
        let today = Self.dayKey(start)
        friends = saved.map { friend in
            FriendCurve(
                id: friend.code,
                name: friend.name,
                colorIndex: friend.colorIndex,
                samples: rememberedSamples(for: friend.code, day: today, start: start)
            )
        }
    }

    private func updatePublicName() async {
        await ensureIdentity()
        guard identityReady else { return }
        _ = await performCloud { record, _ in
            let visible = self.displayName.isEmpty ? self.code : self.displayName
            record["name"] = visible as NSString
            return true
        }
        await renameFriendships()
    }

    /// Creates this phone’s public row only when that code is not already in iCloud.
    private func ensurePublicRecord() async -> Bool {
        await performCloud { record, created in
            guard created else { return false }
            let visible = self.displayName.isEmpty ? self.code : self.displayName
            record["name"] = visible as NSString
            record["code"] = self.code as NSString
            record["zone"] = TimeZone.current.identifier as NSString
            record["day"] = Self.dayKey(Calendar.current.startOfDay(for: Date())) as NSString
            record["samples"] = "" as NSString
            record["steps"] = NSNumber(value: 0)
            return true
        }
    }

    /// The database name is what everyone sees. A later step upload does not overwrite it.
    private func adoptCloudName() async {
        guard FriendCode.normalize(code) != nil else { return }
        guard let record = try? await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: code)) else { return }
        let cloudName = (record["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cloudName.isEmpty else { return }
        applyingCloud = true
        displayName = cloudName.caseInsensitiveCompare(code) == .orderedSame ? "" : cloudName
        applyingCloud = false
    }

    func remove(code: String) {
        saved.removeAll { $0.code == code }
        friends.removeAll { $0.id == code }
        for index in folders.indices {
            folders[index].codes.removeAll { $0 == code }
        }
        persistFolders()
        persistSaved()
        let start = Calendar.current.startOfDay(for: Date())
        remember(friends, day: Self.dayKey(start), start: start)
        publishWidgetFriends()
        Task { await self.deleteFriendship(friend: code) }
    }

    /// First work on every open: pull friend curves, then reload widgets with that data.
    func fetchThenUpdateWidget() async {
        if let openFetch {
            await openFetch.value
            return
        }
        let task = Task { @MainActor in
            await self.refresh()
            WidgetCenter.shared.reloadAllTimelines()
        }
        openFetch = task
        await task.value
        openFetch = nil
    }

    func refresh() async {
        await deliverRecentNudges()
        await pullFriendships()
        let sharedPhotos = await canonicalFriendPhotos()
        let dayStart = Calendar.current.startOfDay(for: Date())
        let today = Self.dayKey(dayStart)
        var curves: [FriendCurve] = []
        var reachedNetwork = false
        var history = pastDays
        for friend in saved {
            let visible = friends.first { $0.id == friend.code }?.samples ?? []
            let previous = visible.isEmpty
                ? rememberedSamples(for: friend.code, day: today, start: dayStart)
                : visible
            let samples: [FriendSample]
            let name: String
            do {
                let record = try await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: friend.code))
                reachedNetwork = true
                name = (record["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? friend.name
                let ownPhoto = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)?.photo
                if let image = friendFace(code: friend.code, shared: sharedPhotos, ownPhoto: ownPhoto) {
                    memberPhotos[friend.code] = image
                    photoMisses.remove(friend.code)
                }
                let zone = (record["zone"] as? String).flatMap(TimeZone.init(identifier:)) ?? .current
                if let encoded = record["samples"] as? String, let friendDay = record["day"] as? String {
                    if friendDay != today {
                        let curve = DayCharts.samples(encoded: encoded, day: friendDay, zone: zone)
                        if !curve.isEmpty {
                            history = Self.storeCurve(history, code: friend.code, day: friendDay, samples: curve, zone: zone)
                        }
                    }
                    let decoded = Self.believable(Self.decode(encoded, friendDay: friendDay, zone: zone, viewerStart: dayStart))
                    let kept = Self.believable(previous)
                    var chosen = Self.chooseCurve(decoded, over: kept)
                    if let meta = WeekSteps.AccountBlob.payload(from: encoded),
                       let historyText = meta.history,
                       let saved = ChartHistory.decode(historyText)[today] {
                        let historic = Self.believable(DayCharts.samples(encoded: saved, day: today, zone: zone))
                        chosen = Self.chooseCurve(chosen, over: historic)
                    }
                    samples = chosen
                    if let meta = WeekSteps.AccountBlob.payload(from: encoded) {
                        history = Self.storeShared(
                            history,
                            code: friend.code,
                            week: meta.week,
                            historyText: meta.history,
                            zone: zone
                        )
                    }
                } else {
                    samples = previous
                }
                if let index = saved.firstIndex(where: { $0.code == friend.code }), saved[index].name != name {
                    saved[index].name = name
                    persistSaved()
                }
            } catch let error as CKError where error.code == .unknownItem {
                reachedNetwork = true
                continue
            } catch {
                name = friend.name
                samples = previous
            }
            curves.append(FriendCurve(id: friend.code, name: name, colorIndex: friend.colorIndex, samples: samples))
        }
        pastDays = history
        friends = curves
        if reachedNetwork {
            await pullFriendPhotoOverrides()
        }
        if reachedNetwork || curves.contains(where: { !$0.samples.isEmpty }) {
            remember(curves, day: today, start: dayStart)
            publishWidgetFriends()
        }
    }

    func publishChartHistory(_ curves: [String: String]) async {
        let useful = curves.filter { Self.peak($0.value) > 0 }
        guard !useful.isEmpty else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let oldest = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        _ = await performCloud { record, _ in
            var meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
                ?? WeekSteps.AccountBlob.Payload()
            var history = ChartHistory.decode(meta.history ?? "")
            for (day, curve) in useful {
                history[day] = curve
            }
            history = history.filter { key, _ in
                guard let date = Self.startOfDay(key, zone: .current) else { return false }
                return date >= oldest
            }
            meta.history = ChartHistory.encode(history)
            var totals = WeekSteps.decode(meta.week)
            for (day, curve) in history {
                guard let date = Self.startOfDay(day, zone: .current) else { continue }
                let steps = Self.peak(curve)
                guard steps > 0, steps <= StepGoal.maxInOneDay else { continue }
                if let index = totals.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: date) }) {
                    totals[index].steps = Self.higherDayCount(totals[index].steps, steps)
                } else {
                    totals.append(DaySteps(date: date, steps: steps))
                }
            }
            totals.sort { $0.date < $1.date }
            meta.week = WeekSteps.encode(totals)
            let steps = WeekSteps.AccountBlob.steps(from: record["samples"] as? String)
            record["samples"] = WeekSteps.AccountBlob.compose(steps: steps, payload: meta) as NSString
            return true
        }
    }

    func adoptCharts(_ weeks: [FriendChartWeek]) {
        var history = pastDays
        let calendar = Calendar.current
        for week in weeks {
            var item = history[week.id] ?? FriendHistory()
            for total in week.totals where total.steps > 0 && total.steps <= StepGoal.maxInOneDay {
                if let index = item.totals.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: total.date) }) {
                    item.totals[index].steps = Self.higherDayCount(item.totals[index].steps, total.steps)
                } else {
                    item.totals.append(total)
                }
            }
            for (key, samples) in week.curves {
                let kept = Self.believable(samples)
                if kept.contains(where: { $0.steps > 0 }) {
                    item.curves[key] = Self.chooseCurve(kept, over: item.curves[key] ?? [])
                }
            }
            item.totals.sort { $0.date < $1.date }
            history[week.id] = item
        }
        pastDays = history
    }

    private static func storeCurve(
        _ history: [String: FriendHistory],
        code: String,
        day: String,
        samples: [FriendSample],
        zone: TimeZone
    ) -> [String: FriendHistory] {
        var history = history
        var item = history[code] ?? FriendHistory()
        item.curves[day] = chooseCurve(samples, over: item.curves[day] ?? [])
        let steps = samples.map(\.steps).filter { $0 <= StepGoal.maxInOneDay }.max() ?? 0
        if steps > 0, let date = startOfDay(day, zone: zone) {
            let calendar = Calendar.current
            if let index = item.totals.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: date) }) {
                item.totals[index].steps = higherDayCount(item.totals[index].steps, steps)
            } else {
                item.totals.append(DaySteps(date: date, steps: steps))
            }
            item.totals.sort { $0.date < $1.date }
        }
        history[code] = item
        return history
    }

    private static func storeShared(
        _ history: [String: FriendHistory],
        code: String,
        week: String,
        historyText: String?,
        zone: TimeZone
    ) -> [String: FriendHistory] {
        var history = history
        var item = history[code] ?? FriendHistory()
        let calendar = Calendar.current
        for day in WeekSteps.decode(week) where day.steps > 0 && day.steps <= StepGoal.maxInOneDay {
            if let index = item.totals.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: day.date) }) {
                item.totals[index].steps = higherDayCount(item.totals[index].steps, day.steps)
            } else {
                item.totals.append(day)
            }
        }
        if let historyText {
            for (key, encoded) in ChartHistory.decode(historyText) {
                let samples = DayCharts.samples(encoded: encoded, day: key, zone: zone)
                if samples.contains(where: { $0.steps > 0 }) {
                    item.curves[key] = chooseCurve(samples, over: item.curves[key] ?? [])
                }
            }
        }
        item.totals.sort { $0.date < $1.date }
        history[code] = item
        return history
    }

    private static func peak(_ encoded: String) -> Int {
        encoded.split(separator: ",").compactMap { part -> Int? in
            Int(part.split(separator: ":").last ?? "")
        }.filter { $0 <= StepGoal.maxInOneDay }.max() ?? 0
    }

    /// Zero, then the whole total at one moment, is the vertical line. A real day has steps along the way.
    private static func curveHasShape(_ samples: [FriendSample]) -> Bool {
        guard let last = samples.last?.steps, last > 0 else { return false }
        let earlier = samples.dropLast().map(\.steps).max() ?? 0
        return earlier > last / 10
    }

    /// A newer total with no shape must not wipe a curve we already have.
    private static func chooseCurve(_ incoming: [FriendSample], over held: [FriendSample]) -> [FriendSample] {
        let incomingSteps = incoming.last?.steps ?? 0
        let heldSteps = held.last?.steps ?? 0
        let incomingShaped = curveHasShape(incoming)
        let heldShaped = curveHasShape(held)
        if heldShaped, !incomingShaped {
            return liftTip(held, to: max(incomingSteps, heldSteps))
        }
        if incomingShaped, !heldShaped { return incoming }
        if !incoming.isEmpty, incomingSteps >= heldSteps { return incoming }
        return held.isEmpty ? incoming : held
    }

    private static func liftTip(_ samples: [FriendSample], to total: Int) -> [FriendSample] {
        guard total <= StepGoal.maxInOneDay, let last = samples.last, total > last.steps else { return samples }
        var copy = samples
        copy[copy.count - 1] = FriendSample(id: last.id, date: last.date, steps: total)
        return copy
    }

    /// Drops a step total no one can walk in a day, so one bad point cannot flatten the chart.
    private static func believable(_ samples: [FriendSample]) -> [FriendSample] {
        samples.filter { $0.steps <= StepGoal.maxInOneDay }
    }

    private static func higherDayCount(_ current: Int, _ incoming: Int) -> Int {
        guard incoming <= StepGoal.maxInOneDay else { return min(current, StepGoal.maxInOneDay) }
        if current > StepGoal.maxInOneDay { return incoming }
        return max(current, incoming)
    }

    private func rememberedSamples(for code: String, day: String, start: Date) -> [FriendSample] {
        guard let data = defaults.data(forKey: Self.curveKey),
              let cache = try? JSONDecoder().decode(FriendDayCache.self, from: data),
              cache.day == day,
              let curve = cache.curves.first(where: { $0.code == code }),
              curve.offsets.count == curve.steps.count else { return [] }
        return Self.believable(zip(curve.offsets, curve.steps).enumerated().map { index, pair in
            FriendSample(id: index, date: start.addingTimeInterval(pair.0), steps: pair.1)
        })
    }

    private func remember(_ curves: [FriendCurve], day: String, start: Date) {
        let cache = FriendDayCache(
            day: day,
            curves: curves.map { curve in
                CachedCurve(
                    code: curve.id,
                    offsets: curve.samples.map { $0.date.timeIntervalSince(start) },
                    steps: curve.samples.map(\.steps)
                )
            }
        )
        guard let data = try? JSONEncoder().encode(cache) else { return }
        defaults.set(data, forKey: Self.curveKey)
    }

    private func loadWeekTotals() {
        guard let data = defaults.data(forKey: Self.weekTotalsKey),
              let stored = try? JSONDecoder().decode([String: [String: Int]].self, from: data) else { return }
        var history: [String: FriendHistory] = [:]
        for (code, days) in stored {
            var item = FriendHistory()
            item.totals = days.compactMap { key, steps in
                guard steps > 0, steps <= StepGoal.maxInOneDay, let date = Self.startOfDay(key, zone: .current) else { return nil }
                return DaySteps(date: date, steps: steps)
            }.sorted { $0.date < $1.date }
            if !item.totals.isEmpty {
                history[code] = item
            }
        }
        if !history.isEmpty {
            pastDays = history
        }
    }

    private func saveWeekTotals() {
        var stored: [String: [String: Int]] = [:]
        let cutoff = Calendar.current.date(byAdding: .day, value: -40, to: Date()) ?? .distantPast
        for (code, item) in pastDays {
            var days: [String: Int] = [:]
            for total in item.totals where total.steps > 0 && total.date >= cutoff {
                days[Self.dayKey(total.date)] = total.steps
            }
            if !days.isEmpty {
                stored[code] = days
            }
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.weekTotalsKey)
    }

    private func publishWidgetFriends() {
        guard let shared = UserDefaults(suiteName: WidgetSnapshot.suite) else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let savedFriends = (try? JSONDecoder().decode(
            [WidgetFriendSnapshot].self,
            from: shared.data(forKey: Self.widgetFriendsKey) ?? Data()
        )) ?? []
        let payload = friends.map { friend in
            var weekKeys: [String] = []
            var weekSteps: [Int] = []
            let kept = savedFriends.first { $0.code == friend.id }
            for offset in 0..<7 {
                guard let date = calendar.date(byAdding: .day, value: -6 + offset, to: start) else { continue }
                let key = Self.dayKey(date)
                var total = pastDays[friend.id]?.totals.first {
                    calendar.isDate($0.date, inSameDayAs: date)
                }?.steps ?? 0
                if let keys = kept?.weekKeys, let values = kept?.weekSteps,
                   let index = keys.firstIndex(of: key), values.indices.contains(index) {
                    total = max(total, values[index])
                }
                if offset == 6 {
                    total = max(total, friend.steps)
                }
                weekKeys.append(key)
                weekSteps.append(total)
            }
            return WidgetFriendSnapshot(
                code: friend.id,
                name: friend.name,
                colorIndex: friend.colorIndex,
                offsets: friend.samples.map { $0.date.timeIntervalSince(start) },
                steps: friend.samples.map(\.steps),
                photo: memberPhotos[friend.id].flatMap { AccountPhoto.cloudJPEG(from: $0) },
                weekKeys: weekKeys,
                weekSteps: weekSteps,
                savedDay: Self.dayKey(start)
            )
        }
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let previous = shared.data(forKey: Self.widgetFriendsKey)
        let previousShown = shared.object(forKey: Self.showOnWidgetKey) == nil
            ? true
            : shared.bool(forKey: Self.showOnWidgetKey)
        shared.set(showOnWidget, forKey: Self.showOnWidgetKey)
        shared.set(data, forKey: Self.widgetFriendsKey)
        if let folderData = try? JSONEncoder().encode(folders) {
            shared.set(folderData, forKey: Self.widgetFoldersKey)
        }
        shared.synchronize()
        if previous != data || previousShown != showOnWidget {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func scheduleUpload(_ day: WalkDay, force: Bool) {
        guard day.source == .live else { return }
        upload?.cancel()
        upload = Task { [weak self] in
            if !force {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            guard !Task.isCancelled else { return }
            await self?.upload(day, force: force)
        }
    }

    private func upload(_ day: WalkDay, force: Bool) async {
        guard day.source == .live, Self.hasWalkShape(day) else { return }
        await ensureIdentity()
        guard identityReady else { return }
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return }
        let payload = Self.encode(day)
        let now = Date()
        if !force, payload == lastPayload, now.timeIntervalSince(lastUpload) < 45 { return }
        let savedPayload = payload
        let todayKey = Self.dayKey(day.startOfDay)
        let incoming = day.stats.steps
        guard incoming > 0, StepGoal.possible(incoming) else { return }
        let saved = await performCloud { record, created in
            if !created,
               (record["day"] as? String) == todayKey,
               let existing = Self.storedSteps(record),
               existing > incoming,
               StepGoal.possible(existing) {
                return false
            }
            if created {
                let visible = self.displayName.isEmpty ? self.code : self.displayName
                record["name"] = visible as NSString
            }
            record["code"] = self.code as NSString
            record["zone"] = TimeZone.current.identifier as NSString
            record["day"] = todayKey as NSString
            let profile = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
            record["samples"] = WeekSteps.AccountBlob.compose(steps: savedPayload, payload: profile) as NSString
            record["steps"] = NSNumber(value: incoming)
            return true
        }
        if saved {
            lastPayload = payload
            lastUpload = Date()
        }
    }

    /// One CloudKit write at a time, so a new code record cannot wipe a step upload.
    private func performCloud(_ fill: @escaping @MainActor (CKRecord, Bool) -> Bool) async -> Bool {
        let previous = cloudChain
        let task = Task { @MainActor in
            if let previous { _ = await previous.value }
            return await self.writeWalker(fill)
        }
        cloudChain = task
        return await task.value
    }

    private func writeWalker(_ fill: (CKRecord, Bool) -> Bool) async -> Bool {
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return false }
        let database = container.publicCloudDatabase
        let recordID = CKRecord.ID(recordName: code)
        for _ in 0..<2 {
            let record: CKRecord
            let created: Bool
            do {
                record = try await database.record(for: recordID)
                created = false
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "Walker", recordID: recordID)
                created = true
            } catch {
                return false
            }
            let shouldSave = fill(record, created)
            guard shouldSave else { return true }
            record["code"] = code as NSString
            do {
                _ = try await database.save(record)
                return true
            } catch let error as CKError where error.code == .serverRecordChanged {
                continue
            } catch {
                return false
            }
        }
        return false
    }

    private func deleteCloudRecord(named recordName: String) async {
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return }
        _ = try? await container.publicCloudDatabase.deleteRecord(withID: CKRecord.ID(recordName: recordName))
    }

    /// One public `Friendship` row links both people. Either phone reads it.
    private func saveFriendship(_ friend: SavedFriend) async -> Bool {
        guard FriendCode.normalize(code) != nil else { return false }
        let database = container.publicCloudDatabase
        let recordID = CKRecord.ID(recordName: "\(code)#\(friend.code)")
        let reverseID = CKRecord.ID(recordName: "\(friend.code)#\(code)")
        let record: CKRecord
        if let reverse = try? await database.record(for: reverseID) {
            record = reverse
        } else {
            do {
                record = try await database.record(for: recordID)
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "Friendship", recordID: recordID)
            } catch {
                return false
            }
        }
        let mine = displayName.isEmpty ? code : displayName
        if record.recordID == reverseID {
            record["ownerName"] = friend.name as NSString
            record["friendName"] = mine as NSString
        } else {
            record["owner"] = code as NSString
            record["friend"] = friend.code as NSString
            record["ownerName"] = mine as NSString
            record["friendName"] = friend.name as NSString
            record["name"] = friend.name as NSString
        }
        do {
            _ = try await database.save(record)
            return true
        } catch {
            return false
        }
    }

    private func deleteFriendship(friend: String) async {
        guard FriendCode.normalize(code) != nil else { return }
        let database = container.publicCloudDatabase
        for name in ["\(code)#\(friend)", "\(friend)#\(code)"] {
            _ = try? await database.deleteRecord(withID: CKRecord.ID(recordName: name))
        }
        for pair in [(code, friend), (friend, code)] {
            let predicate = NSPredicate(format: "owner == %@ AND friend == %@", pair.0, pair.1)
            guard let matches = try? await database.records(
                matching: CKQuery(recordType: "Friendship", predicate: predicate),
                resultsLimit: 10
            ).matchResults else { continue }
            for (id, result) in matches {
                guard case .success = result else { continue }
                _ = try? await database.deleteRecord(withID: id)
            }
        }
    }

    private func pullFriendships() async {
        guard FriendCode.normalize(code) != nil else { return }
        let owned = await friendshipRecords(NSPredicate(format: "owner == %@", code))
        let followed = await friendshipRecords(NSPredicate(format: "friend == %@", code))
        guard owned != nil || followed != nil else { return }
        let records = (owned ?? []) + (followed ?? [])
        if owned != nil, followed != nil, records.isEmpty {
            for friend in saved.prefix(Self.friendLimit) {
                _ = await saveFriendship(friend)
            }
            return
        }
        guard !records.isEmpty else { return }
        var next: [SavedFriend] = []
        for record in records {
            guard let other = otherParty(in: record, than: code),
                  !next.contains(where: { $0.code == other.code }) else { continue }
            let used = Set(next.map(\.colorIndex))
            let color = saved.first { $0.code == other.code }?.colorIndex
                ?? (0..<Self.friendLimit).first { !used.contains($0) }
                ?? next.count
            next.append(SavedFriend(code: other.code, name: other.name, colorIndex: color))
        }
        guard !next.isEmpty else { return }
        if owned == nil || followed == nil {
            for friend in next where !saved.contains(where: { $0.code == friend.code }) && saved.count < Self.friendLimit {
                saved.append(friend)
            }
        } else {
            saved = Array(next.prefix(Self.friendLimit))
        }
        persistSaved()
        reloadSavedFriends()
    }

    private func parties(of person: String) async -> [String]? {
        let owned = await friendshipRecords(NSPredicate(format: "owner == %@", person))
        let followed = await friendshipRecords(NSPredicate(format: "friend == %@", person))
        guard owned != nil || followed != nil else { return nil }
        var codes: [String] = []
        for record in (owned ?? []) + (followed ?? []) {
            guard let other = otherParty(in: record, than: person), !codes.contains(other.code) else { continue }
            codes.append(other.code)
        }
        return codes
    }

    private func otherParty(in record: CKRecord, than person: String) -> (code: String, name: String)? {
        if (record["owner"] as? String) == Self.nudgeOwner { return nil }
        let owner = (record["owner"] as? String) ?? ""
        let friend = (record["friend"] as? String) ?? ""
        if owner == person, let code = FriendCode.normalize(friend) {
            let name = (record["friendName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (record["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? code
            return (code, name)
        }
        if friend == person, let code = FriendCode.normalize(owner) {
            let name = (record["ownerName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? code
            return (code, name)
        }
        return nil
    }

    private func friendshipRecords(_ predicate: NSPredicate) async -> [CKRecord]? {
        do {
            let page = try await container.publicCloudDatabase.records(
                matching: CKQuery(recordType: "Friendship", predicate: predicate),
                resultsLimit: 20
            )
            return page.matchResults.compactMap { _, result in
                if case .success(let record) = result { return record }
                return nil
            }
        } catch {
            return nil
        }
    }

    private func renameFriendships() async {
        let visible = displayName.isEmpty ? code : displayName
        await renameFriendships(field: "owner", nameField: "ownerName", to: visible)
        await renameFriendships(field: "friend", nameField: "friendName", to: visible)
    }

    private func renameFriendships(field: String, nameField: String, to visible: String) async {
        guard field == "owner" || field == "friend" else { return }
        guard let records = await friendshipRecords(NSPredicate(format: "%K == %@", field, code)) else { return }
        let database = container.publicCloudDatabase
        for record in records {
            record[nameField] = visible as NSString
            _ = try? await database.save(record)
        }
    }

    private func retargetFriendships(from old: String, to new: String) async {
        await retargetFriendships(field: "owner", from: old, to: new)
        await retargetFriendships(field: "friend", from: old, to: new)
    }

    private func retargetFriendships(field: String, from old: String, to new: String) async {
        guard field == "owner" || field == "friend" else { return }
        let database = container.publicCloudDatabase
        let predicate = NSPredicate(format: "%K == %@", field, old)
        let matches: [(CKRecord.ID, Result<CKRecord, Error>)]
        do {
            matches = try await database.records(
                matching: CKQuery(recordType: "Friendship", predicate: predicate),
                resultsLimit: 50
            ).matchResults
        } catch {
            return
        }
        for (_, result) in matches {
            guard case .success(let record) = result else { continue }
            record[field] = new as NSString
            _ = try? await database.save(record)
        }
    }

    private func ensureSubscription() async {
        let subscription = CKQuerySubscription(
            recordType: "Walker",
            predicate: NSPredicate(value: true),
            subscriptionID: "steps.walkers",
            options: [.firesOnRecordCreation, .firesOnRecordUpdate]
        )
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        _ = try? await container.publicCloudDatabase.save(subscription)
        // Saving an existing id does not change it, so replace the silent friendship watch.
        // It must ignore nudges. A silent push for the same row crowds out the lock-screen banner.
        let database = container.publicCloudDatabase
        _ = try? await database.deleteSubscription(withID: "steps.friendships")
        let links = CKQuerySubscription(
            recordType: "Friendship",
            predicate: NSPredicate(format: "NOT (owner == %@)", Self.nudgeOwner),
            subscriptionID: "steps.friendships",
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
        )
        links.notificationInfo = info
        _ = try? await database.save(links)
        await ensureNudgeSubscription()
    }

    /// Replaces any silent nudge subscription with a banner Apple can show while Steps is closed.
    private func ensureNudgeSubscription() async {
        guard let mine = FriendCode.normalize(code) else { return }
        guard nudgeSubscriptionFor != mine else { return }
        let database = container.publicCloudDatabase
        _ = try? await database.deleteSubscription(withID: "steps.nudges")
        let nudge = CKQuerySubscription(
            recordType: "Friendship",
            predicate: NSPredicate(format: "owner == %@ AND friend == %@", Self.nudgeOwner, mine),
            subscriptionID: "steps.nudges",
            options: .firesOnRecordCreation
        )
        let info = CKSubscription.NotificationInfo()
        info.title = "Finish your steps"
        info.alertLocalizationKey = "NUDGE_ALERT"
        info.alertLocalizationArgs = ["ownerName"]
        info.soundName = "default"
        info.shouldSendContentAvailable = false
        nudge.notificationInfo = info
        do {
            _ = try await database.save(nudge)
            nudgeSubscriptionFor = mine
        } catch {
            nudgeSubscriptionFor = nil
        }
    }

    /// Marks a nudge seen once a banner is actually on screen. A silent wake must not consume it.
    func noteRemoteNudge(_ userInfo: [AnyHashable: Any], displayed: Bool) {
        guard let dictionary = userInfo as? [String: NSObject],
              let note = CKQueryNotification(fromRemoteNotificationDictionary: dictionary),
              note.subscriptionID == "steps.nudges",
              let name = note.recordID?.recordName else { return }
        let showedAlert = displayed || !(note.alertBody ?? "").isEmpty
        guard showedAlert else { return }
        var seen = Set(defaults.stringArray(forKey: Self.seenNudgesKey) ?? [])
        seen.insert(name)
        defaults.set(Array(seen.suffix(40)), forKey: Self.seenNudgesKey)
    }

    /// Lock Screen, banners, or a scheduled summary can hold a nudge until the app opens.
    func refreshNudgeDelivery() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .denied:
            nudgeDeliveryNote = "Nudges are off for Steps."
        case .notDetermined:
            nudgeDeliveryNote = nil
        default:
            if settings.lockScreenSetting == .disabled {
                nudgeDeliveryNote = "Lock Screen alerts are off, so a nudge waits until you open Steps."
            } else if settings.alertSetting == .disabled || settings.alertStyle == .none {
                nudgeDeliveryNote = "Banners are off for Steps."
            } else if settings.scheduledDeliverySetting == .enabled {
                nudgeDeliveryNote = "Nudges are held for a scheduled summary."
            } else if settings.authorizationStatus == .provisional {
                nudgeDeliveryNote = "Nudges are quiet. Allow banners for Steps."
            } else {
                nudgeDeliveryNote = nil
            }
        }
    }

    /// Posts a banner for a nudge aimed at this phone. Older rows are marked seen so a relaunch does not replay them.
    private func deliverRecentNudges() async {
        guard let mine = FriendCode.normalize(code) else { return }
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return }
        let matches: [(CKRecord.ID, Result<CKRecord, Error>)]
        do {
            matches = try await container.publicCloudDatabase.records(
                matching: CKQuery(
                    recordType: "Friendship",
                    predicate: NSPredicate(format: "owner == %@ AND friend == %@", Self.nudgeOwner, mine)
                ),
                resultsLimit: 20
            ).matchResults
        } catch {
            return
        }
        var seen = Set(defaults.stringArray(forKey: Self.seenNudgesKey) ?? [])
        let recent = Date().addingTimeInterval(-30 * 60)
        for (_, result) in matches {
            guard case .success(let record) = result else { continue }
            let id = record.recordID.recordName
            guard !seen.contains(id) else { continue }
            let created = record.creationDate ?? Date()
            if created >= recent {
                guard await postNudge(record) else { continue }
            }
            seen.insert(id)
            defaults.set(Array(seen.suffix(40)), forKey: Self.seenNudgesKey)
        }
    }

    @discardableResult
    private func postNudge(_ record: CKRecord) async -> Bool {
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            settings = await center.notificationSettings()
        }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            break
        case .denied:
            return true
        default:
            return false
        }
        let sender = (record["ownerName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = UNMutableNotificationContent()
        content.title = "Finish your steps"
        content.body = "\(sender.isEmpty ? "A friend" : sender) nudged you to finish your steps."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "nudge-\(record.recordID.recordName)", content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    /// Asks iCloud to alert `friendCode` to finish their steps. Their phone must have opened Steps once so it can subscribe.
    func nudge(code friendCode: String) async -> Bool {
        await ensureIdentity()
        guard let friendCode = FriendCode.normalize(friendCode),
              FriendCode.normalize(code) != nil,
              friendCode != code else { return false }
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return false }
        let database = container.publicCloudDatabase
        let predicate = NSPredicate(format: "owner == %@ AND friend == %@", Self.nudgeOwner, friendCode)
        if let matches = try? await database.records(
            matching: CKQuery(recordType: "Friendship", predicate: predicate),
            resultsLimit: 20
        ).matchResults {
            for (id, result) in matches {
                guard case .success = result else { continue }
                _ = try? await database.deleteRecord(withID: id)
            }
        }
        let sender = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = CKRecord(
            recordType: "Friendship",
            recordID: CKRecord.ID(recordName: "nudge#\(friendCode)#\(Int(Date().timeIntervalSince1970))")
        )
        record["owner"] = Self.nudgeOwner as NSString
        record["friend"] = friendCode as NSString
        record["ownerName"] = (sender.isEmpty ? code : sender) as NSString
        record["friendName"] = friendCode as NSString
        record["name"] = (sender.isEmpty ? code : sender) as NSString
        do {
            _ = try await database.save(record)
            return true
        } catch {
            return false
        }
    }

    private func persistSaved() {
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.savedKey)
        }
        pushIdentityToICloud()
    }

    private func loadFolders() {
        if let data = defaults.data(forKey: Self.foldersKey),
           let decoded = try? JSONDecoder().decode([FriendFolder].self, from: data),
           !decoded.isEmpty {
            folders = decoded
        } else {
            folders = [
                FriendFolder(id: "family", name: "Me", kind: .family, codes: []),
                FriendFolder(id: "friends", name: "Friends", kind: .friends, codes: saved.map(\.code)),
            ]
            persistFolders()
        }
        if !folders.contains(where: { $0.kind == .family }) {
            folders.insert(FriendFolder(id: "family", name: "Me", kind: .family, codes: []), at: 0)
        }
        var renamedMe = false
        for index in folders.indices where folders[index].kind == .family && folders[index].name == "Family" {
            folders[index].name = "Me"
            renamedMe = true
        }
        if renamedMe { persistFolders() }
        let stored = defaults.string(forKey: Self.selectedFolderKey)
        if let stored, folders.contains(where: { $0.id == stored }) {
            selectedFolderID = stored
        } else {
            selectedFolderID = folders.first(where: { $0.kind == .friends })?.id
                ?? folders.first(where: { $0.kind == .family })?.id
                ?? folders.first?.id
        }
        publishWidgetFriends()
    }

    private func persistFolders() {
        if let data = try? JSONEncoder().encode(folders) {
            defaults.set(data, forKey: Self.foldersKey)
        }
        publishWidgetFriends()
    }

    func addFolder() -> FriendFolder {
        let folder = FriendFolder(
            id: UUID().uuidString,
            name: "Group",
            kind: .custom,
            codes: []
        )
        folders.append(folder)
        selectedFolderID = folder.id
        persistFolders()
        return folder
    }

    func renameFolder(id: String, name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        guard !trimmed.isEmpty else { return }
        folders[index].name = trimmed
        persistFolders()
    }

    func setFolderMember(id: String, code: String, included: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }),
              let member = FriendCode.normalize(code) else { return }
        if included {
            if !folders[index].codes.contains(member) {
                folders[index].codes.append(member)
            }
        } else {
            folders[index].codes.removeAll { $0 == member }
        }
        persistFolders()
    }

    func deleteFolder(id: String) {
        guard let folder = folders.first(where: { $0.id == id }), folder.kind != .family else { return }
        folders.removeAll { $0.id == id }
        if selectedFolderID == id {
            selectedFolderID = folders.first(where: { $0.kind == .family })?.id ?? folders.first?.id
        }
        persistFolders()
    }

    func visibleFriends(from curves: [FriendCurve]) -> [FriendCurve] {
        guard let id = selectedFolderID,
              let folder = folders.first(where: { $0.id == id }) else { return curves }
        let allowed = Set(folder.codes)
        return curves.filter { allowed.contains($0.id) }
    }

    private static func storedSteps(_ record: CKRecord) -> Int? {
        if let number = record["steps"] as? NSNumber { return number.intValue }
        if let value = record["steps"] as? Int { return value }
        return nil
    }

    func publishAccount(
        name: String,
        email: String,
        userID: String,
        goal: Int,
        days: [DaySteps],
        photoData: Data?
    ) async {
        await ensureIdentity()
        guard identityReady, FriendCode.normalize(code) != nil else {
            profileShared = false
            return
        }
        let week = days.isEmpty ? nil : WeekSteps.encode(days)
        let cloudPhoto = photoData.flatMap { data in
            UIImage(data: data).flatMap { AccountPhoto.cloudJPEG(from: $0) }
        }
        let saved = await performCloud { record, created in
            var meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
                ?? WeekSteps.AccountBlob.Payload()
            meta.email = email
            meta.userID = userID
            meta.goal = goal
            if let week, days.contains(where: { $0.steps > 0 }) {
                meta.week = week
            }
            if let cloudPhoto {
                meta.photo = cloudPhoto
            }
            let steps = WeekSteps.AccountBlob.steps(from: record["samples"] as? String)
            record["samples"] = WeekSteps.AccountBlob.compose(steps: steps, payload: meta) as NSString
            let visible = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !visible.isEmpty {
                record["name"] = visible as NSString
            }
            if created {
                record["zone"] = TimeZone.current.identifier as NSString
                record["day"] = Self.dayKey(Calendar.current.startOfDay(for: Date())) as NSString
                record["steps"] = NSNumber(value: 0)
            }
            return true
        }
        profileShared = saved
        if saved {
            directoryCachedAt = .distantPast
        }
    }

    func unpublishAccount() async {
        await deleteAccount(code: code)
        profileShared = true
    }

    func memberDirectory() async -> MemberDirectory {
        if !directoryCache.isEmpty, Date().timeIntervalSince(directoryCachedAt) < 20 {
            return MemberDirectory(members: directoryCache, failed: false)
        }
        guard let records = await fetchAccounts() else {
            if !directoryCache.isEmpty {
                return MemberDirectory(members: directoryCache, failed: false)
            }
            return MemberDirectory(members: [], failed: true)
        }
        photoMisses.removeAll()
        let sharedPhotos = await canonicalFriendPhotos()
        let members = records.compactMap { record -> MemberProfile? in
            let meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
            let recordName = record.recordID.recordName
            guard let code = FriendCode.normalize(record["code"] as? String ?? "")
                ?? FriendCode.normalize(recordName) else { return nil }
            let rawName = (record["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let week: String
            if let stored = meta?.week, !stored.isEmpty {
                week = stored
            } else if let day = record["day"] as? String, let steps = Self.storedSteps(record), steps > 0 {
                week = "\(day):\(steps)"
            } else {
                week = ""
            }
            let profile = MemberProfile.from(
                recordName: recordName,
                fields: AccountFields(
                    name: rawName.isEmpty ? code : rawName,
                    email: meta?.email ?? "",
                    code: code,
                    goal: meta?.goal ?? 0,
                    week: week
                )
            )
            if let profile, let image = friendFace(code: profile.recordName, shared: sharedPhotos, ownPhoto: meta?.photo) {
                memberPhotos[profile.recordName] = image
            } else if let profile {
                photoMisses.insert(profile.recordName)
            }
            return profile
        }
        directoryCache = members
        directoryCachedAt = Date()
        return MemberDirectory(members: members, failed: false)
    }

    /// Only these Apple ID addresses can set a friend's photo. The private-relay address is the one Sign in with Apple stored when the real address was hidden.
    static let friendPhotoEditorEmails: Set<String> = [
        "bryandebourbon@gmail.com",
        "pkg8smpvyk@privaterelay.appleid.com",
    ]

    static func canEditFriendPhotos(email: String) -> Bool {
        friendPhotoEditorEmails.contains(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Saves a photo for a friend. Every phone reads it from the shared portraits row.
    /// Their own row is updated directly when iCloud allows it, and again when their phone opens Steps.
    func setFriendPhoto(code raw: String, image: UIImage, editorEmail: String) async {
        guard Self.canEditFriendPhotos(email: editorEmail) else {
            message = "This account can't change their photo."
            return
        }
        guard let friendCode = FriendCode.normalize(raw),
              saved.contains(where: { $0.code == friendCode }) else {
            message = "That person isn't in your friends."
            return
        }
        guard let jpeg = AccountPhoto.cloudJPEG(from: image) else {
            message = "Couldn't read that photo."
            return
        }
        storeFriendPhotoOverride(code: friendCode, jpeg: jpeg)
        memberPhotos[friendCode] = UIImage(data: jpeg) ?? image
        photoMisses.remove(friendCode)
        directoryCachedAt = .distantPast
        publishWidgetFriends()
        WidgetCenter.shared.reloadAllTimelines()

        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else {
            message = "Saved on this phone. Sign in to iCloud to send it to your other phone."
            return
        }
        let storedOnAccount = await publishFriendPhotoOverride(code: friendCode, jpeg: jpeg)
        let onTheirRecord = await writeFriendPhoto(code: friendCode, jpeg: jpeg)
        let shared = await publishCanonicalPortraits([friendCode: jpeg])
        storeFriendPhotoOverride(code: friendCode, jpeg: jpeg)
        memberPhotos[friendCode] = UIImage(data: jpeg) ?? image
        publishWidgetFriends()
        WidgetCenter.shared.reloadAllTimelines()
        if shared || onTheirRecord {
            message = nil
        } else if storedOnAccount {
            message = "Saved on your phones. iCloud didn't share it with everyone yet."
        } else {
            message = "Saved on this phone. iCloud didn't take the update yet."
        }
    }

    /// Uploads photos already chosen on this account so every phone can read them.
    func publishStoredFriendPhotos(editorEmail: String) async {
        guard Self.canEditFriendPhotos(email: editorEmail) else { return }
        let map = friendPhotoMap()
        guard !map.isEmpty else { return }
        guard await publishCanonicalPortraits(map) else { return }
        for (code, jpeg) in map {
            _ = await writeFriendPhoto(code: code, jpeg: jpeg)
        }
    }

    /// The photo this account assigned to a friend, which every phone should show.
    func assignedPhoto(for code: String) async -> UIImage? {
        guard let friendCode = FriendCode.normalize(code) else { return nil }
        guard let data = await canonicalFriendPhotos()[friendCode] else { return nil }
        return UIImage(data: data)
    }

    private func friendPhotoMap() -> [String: Data] {
        guard let data = defaults.data(forKey: Self.friendPhotosKey),
              let decoded = try? JSONDecoder().decode([String: Data].self, from: data) else { return [:] }
        return decoded
    }

    private func friendPhotoOverride(_ code: String) -> UIImage? {
        guard let data = friendPhotoMap()[code] else { return nil }
        return UIImage(data: data)
    }

    private func storeFriendPhotoOverride(code: String, jpeg: Data) {
        var map = friendPhotoMap()
        map[code] = jpeg
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: Self.friendPhotosKey)
    }

    private func applyStoredFriendPhotos() {
        for (code, data) in friendPhotoMap() {
            if let image = UIImage(data: data) {
                memberPhotos[code] = image
            }
        }
    }

    /// Copies friend photos saved on this iCloud account's Walker row onto this phone.
    private func pullFriendPhotoOverrides() async {
        guard FriendCode.normalize(code) != nil else { return }
        guard let record = try? await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: code)),
              let photos = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)?.friendPhotos else { return }
        var map = friendPhotoMap()
        var changed = false
        for (friendCode, data) in photos where FriendCode.normalize(friendCode) != nil {
            if map[friendCode] != data {
                map[friendCode] = data
                changed = true
            }
            if let image = UIImage(data: data) {
                memberPhotos[friendCode] = image
            }
        }
        if changed, let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.friendPhotosKey)
        }
    }

    private func publishFriendPhotoOverride(code: String, jpeg: Data) async -> Bool {
        await performCloud { record, created in
            var meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
                ?? WeekSteps.AccountBlob.Payload()
            var photos = meta.friendPhotos ?? [:]
            photos[code] = jpeg
            meta.friendPhotos = photos
            let steps = WeekSteps.AccountBlob.steps(from: record["samples"] as? String)
            record["samples"] = WeekSteps.AccountBlob.compose(steps: steps, payload: meta) as NSString
            if created {
                record["zone"] = TimeZone.current.identifier as NSString
                record["day"] = Self.dayKey(Calendar.current.startOfDay(for: Date())) as NSString
                record["steps"] = NSNumber(value: 0)
            }
            return true
        }
    }

    /// Puts the photo on the friend's own record so their phone can pick it up. Their steps stay put.
    private func writeFriendPhoto(code: String, jpeg: Data) async -> Bool {
        let database = container.publicCloudDatabase
        let recordID = CKRecord.ID(recordName: code)
        for _ in 0..<3 {
            let record: CKRecord
            do {
                record = try await database.record(for: recordID)
            } catch {
                return false
            }
            var meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
                ?? WeekSteps.AccountBlob.Payload()
            meta.photo = jpeg
            let steps = WeekSteps.AccountBlob.steps(from: record["samples"] as? String)
            record["samples"] = WeekSteps.AccountBlob.compose(steps: steps, payload: meta) as NSString
            do {
                _ = try await database.save(record)
                return true
            } catch let error as CKError where error.code == .serverRecordChanged {
                continue
            } catch {
                return false
            }
        }
        return false
    }

    func loadMemberPhoto(recordName: String) async {
        let shared = await canonicalFriendPhotos()
        if let image = friendFace(code: recordName, shared: shared, ownPhoto: nil) {
            memberPhotos[recordName] = image
            photoMisses.remove(recordName)
            return
        }
        guard memberPhotos[recordName] == nil, !photoMisses.contains(recordName) else { return }
        guard let record = try? await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: recordName)),
              let data = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)?.photo,
              let image = UIImage(data: data) else {
            photoMisses.insert(recordName)
            return
        }
        memberPhotos[recordName] = image
        publishWidgetFriends()
    }

    /// A photo saved on this phone wins here. Every other phone uses the shared photo, then that person's own row.
    private func friendFace(code: String, shared: [String: Data], ownPhoto: Data?) -> UIImage? {
        if let image = friendPhotoOverride(code) {
            return image
        }
        if let data = shared[code], let image = UIImage(data: data) {
            return image
        }
        if let ownPhoto, let image = UIImage(data: ownPhoto) {
            return image
        }
        return nil
    }

    private func canonicalFriendPhotos() async -> [String: Data] {
        if Date().timeIntervalSince(canonicalFetchedAt) < 20 {
            return canonicalPhotos
        }
        do {
            let record = try await container.publicCloudDatabase.record(
                for: CKRecord.ID(recordName: Self.portraitRecordName)
            )
            canonicalPhotos = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)?.friendPhotos ?? [:]
            canonicalFetchedAt = Date()
        } catch let error as CKError where error.code == .unknownItem {
            canonicalFetchedAt = Date()
        } catch {
            return canonicalPhotos
        }
        return canonicalPhotos
    }

    /// Writes the photos onto a public row this iCloud account owns, so every phone can read them.
    private func publishCanonicalPortraits(_ photos: [String: Data]) async -> Bool {
        let usable = photos.filter { FriendCode.normalize($0.key) != nil }
        guard !usable.isEmpty else { return false }
        let database = container.publicCloudDatabase
        let recordID = CKRecord.ID(recordName: Self.portraitRecordName)
        for _ in 0..<3 {
            let record: CKRecord
            do {
                record = try await database.record(for: recordID)
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "Walker", recordID: recordID)
                record["name"] = "" as NSString
                record["steps"] = NSNumber(value: 0)
                record["day"] = Self.dayKey(Calendar.current.startOfDay(for: Date())) as NSString
                record["zone"] = TimeZone.current.identifier as NSString
            } catch {
                return false
            }
            var meta = WeekSteps.AccountBlob.payload(from: record["samples"] as? String)
                ?? WeekSteps.AccountBlob.Payload()
            var merged = meta.friendPhotos ?? [:]
            for (code, jpeg) in usable {
                merged[code] = jpeg
            }
            meta.friendPhotos = merged
            meta.photo = nil
            record["code"] = "PORTRAITS" as NSString
            record["samples"] = WeekSteps.AccountBlob.compose(steps: "", payload: meta) as NSString
            do {
                _ = try await database.save(record)
                canonicalPhotos.merge(usable) { _, new in new }
                canonicalFetchedAt = Date()
                return true
            } catch let error as CKError where error.code == .serverRecordChanged {
                continue
            } catch {
                return false
            }
        }
        return false
    }

    private func deleteAccount(code: String) async {
        guard FriendCode.normalize(code) != nil, code == self.code else { return }
        _ = await performCloud { record, created in
            guard !created else { return false }
            let steps = WeekSteps.AccountBlob.steps(from: record["samples"] as? String)
            record["samples"] = steps as NSString
            return true
        }
        directoryCachedAt = .distantPast
    }

    private func fetchAccounts() async -> [CKRecord]? {
        let database = container.publicCloudDatabase
        let query = CKQuery(recordType: "Walker", predicate: NSPredicate(value: true))
        var records: [CKRecord] = []
        do {
            var cursor: CKQueryOperation.Cursor?
            var first = true
            while records.count < 400 {
                let page: (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?)
                if first {
                    page = try await database.records(matching: query, resultsLimit: 100)
                    first = false
                } else if let cursor {
                    page = try await database.records(continuingMatchFrom: cursor, resultsLimit: 100)
                } else {
                    break
                }
                for (_, result) in page.matchResults {
                    if case .success(let record) = result {
                        records.append(record)
                    }
                }
                cursor = page.queryCursor
                if cursor == nil { break }
            }
            return records
        } catch {
            return nil
        }
    }

    private static func dayKey(_ start: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: start)
    }

    /// A day of two points, zero then the total, is what draws as a vertical line. Don’t send that.
    private static func hasWalkShape(_ day: WalkDay) -> Bool {
        let steps = day.points.map(\.cumulativeSteps)
        guard let last = steps.last, last > 0, steps.count >= 3 else { return false }
        let earlier = steps.dropLast().max() ?? 0
        return earlier > last / 10
    }

    private static func encode(_ day: WalkDay) -> String {
        var buckets: [Int: Int] = [:]
        for point in day.points {
            let minute = max(0, Int(point.date.timeIntervalSince(day.startOfDay) / 60))
            buckets[(minute / 5) * 5] = point.cumulativeSteps
        }
        return buckets.keys.sorted().map { "\($0):\(buckets[$0] ?? 0)" }.joined(separator: ",")
    }

    private static func decode(
        _ encoded: String,
        friendDay: String,
        zone: TimeZone?,
        viewerStart: Date
    ) -> [FriendSample] {
        let friendZone = zone ?? TimeZone.current
        guard let origin = startOfDay(friendDay, zone: friendZone) else { return [] }
        let viewerEnd = viewerStart.addingTimeInterval(24 * 60 * 60)
        let friendEnd = origin.addingTimeInterval(24 * 60 * 60)
        guard origin < viewerEnd, friendEnd > viewerStart else { return [] }

        var points: [(date: Date, steps: Int)] = [(origin, 0)]
        let curve = WeekSteps.AccountBlob.steps(from: encoded)
        for part in curve.split(separator: ",") {
            let bits = part.split(separator: ":")
            guard bits.count == 2, let minute = Int(bits[0]), let steps = Int(bits[1]), steps <= StepGoal.maxInOneDay else { continue }
            points.append((origin.addingTimeInterval(TimeInterval(minute * 60)), steps))
        }
        points.sort { $0.date < $1.date }

        let now = min(Date(), viewerEnd.addingTimeInterval(-1))
        var carry = 0
        var visible: [(date: Date, steps: Int)] = []
        for point in points {
            if point.date < viewerStart {
                carry = point.steps
                continue
            }
            if point.date > now { break }
            if visible.isEmpty {
                visible.append((viewerStart, carry))
            }
            visible.append(point)
        }
        if visible.isEmpty, carry > 0, now >= viewerStart {
            visible = [(viewerStart, carry), (now, carry)]
        }
        return visible.enumerated().map {
            FriendSample(id: $0.offset, date: $0.element.date, steps: $0.element.steps)
        }
    }

    private static func startOfDay(_ key: String, zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: key)
    }
}

enum FriendCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    static func normalize(_ raw: String) -> String? {
        let cleaned = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard cleaned.count == 6 else { return nil }
        guard cleaned.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return cleaned
    }
}

enum FriendCodeImage {
    static func make(_ code: String) -> UIImage? {
        let data = Data(code.utf8)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
