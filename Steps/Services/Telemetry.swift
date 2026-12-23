import CloudKit
import CoreMotion
import Foundation
import UIKit
import UserNotifications

/// One diagnostic row per install in the public `Beacon` record type, so odd reports from a friend's phone
/// can be matched to the build, the OS, the phone's permissions, and what the sync pipeline last did.
///
/// What is sent: app version and build, OS, device model, time zone, friend code, permission and setting states,
/// and the last 50 checkpoints. A checkpoint is a stage name, ok or not, and counts (step totals, point counts).
/// Nothing about location, photos, names, or email. Turn it off with `Telemetry.enabledKey`.
///
/// The row is overwritten in place (`b-<install id>`), so it never grows. Failures back off and never block the app.
@MainActor
final class Telemetry {
    static let shared = Telemetry()
    static let enabledKey = "steps.telemetry.enabled"
    /// Bump when the fields below change, so a reader knows what to expect on a row.
    static let schema = 1

    private static let recordType = "Beacon"
    private static let installKey = "steps.telemetry.installID"
    private static let firstSeenKey = "steps.telemetry.firstSeen"
    private static let eventsKey = "steps.telemetry.events"
    private static let maxEvents = 50
    /// Least time between automatic writes. Backgrounding writes right away.
    private static let minGap: TimeInterval = 120

    private struct Event: Codable {
        var t: TimeInterval
        var k: String
        var ok: Bool
        var d: String
        var n: Int
        /// a, i, or b: the app was active, inactive, or in the background.
        var s: String
    }

    private let defaults = UserDefaults.standard
    private let container = CKContainer(identifier: "iCloud.com.bryandebourbon.steps")
    private var events: [Event] = []
    private var timer: Task<Void, Never>?
    private var writing = false
    private var dirty = false
    private var rewrite = false
    private var lastWrite = Date.distantPast
    private var failures = 0
    private var backoffUntil = Date.distantPast
    private var lastError: String?
    private var lastOK: Date?
    private var writes = 0

    static var enabled: Bool {
        guard UserDefaults.standard.object(forKey: enabledKey) != nil else { return true }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    private init() {
        if let data = defaults.data(forKey: Self.eventsKey),
           let stored = try? JSONDecoder().decode([Event].self, from: data) {
            events = stored
        }
    }

    // MARK: Recording

    /// Notes that a stage of the pipeline ran, and whether it did what it should. Cheap: one array append.
    func checkpoint(_ key: String, ok: Bool = true, _ detail: String = "") {
        guard Self.enabled else { return }
        let text = String(detail.prefix(240))
        let state = Self.stateLetter()
        if let last = events.last, last.k == key, last.ok == ok, last.d == text, last.s == state {
            events[events.count - 1].n += 1
            events[events.count - 1].t = Date().timeIntervalSince1970
        } else {
            events.append(Event(t: Date().timeIntervalSince1970, k: key, ok: ok, d: text, n: 1, s: state))
            if events.count > Self.maxEvents {
                events.removeFirst(events.count - Self.maxEvents)
            }
        }
        if let data = try? JSONEncoder().encode(events) {
            defaults.set(data, forKey: Self.eventsKey)
        }
        flush()
    }

    func launch() {
        checkpoint("launch", "v\(Self.version) b\(Self.build) \(Self.channel) ios\(UIDevice.current.systemVersion)")
        flush(force: true)
    }

    func becameActive() {
        checkpoint("active")
    }

    func wentToBackground() {
        flush(force: true)
    }

    /// Writes soon. `force` skips the wait between writes, for when the app is about to be suspended.
    func flush(force: Bool = false) {
        guard Self.enabled else { return }
        dirty = true
        if writing {
            if force { rewrite = true }
            return
        }
        let backoff = max(0, backoffUntil.timeIntervalSinceNow)
        if force {
            timer?.cancel()
            timer = nil
            start(after: backoff)
            return
        }
        guard timer == nil else { return }
        let wait = max(Self.minGap - Date().timeIntervalSince(lastWrite), 10, backoff)
        start(after: wait)
    }

    private func start(after delay: TimeInterval) {
        timer = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await self.write()
        }
    }

    // MARK: Writing

    private func write() async {
        guard !writing, Self.enabled else { return }
        writing = true
        dirty = false
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "steps.telemetry") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let saved = await save()
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
        }
        writing = false
        lastWrite = Date()
        if saved {
            failures = 0
            backoffUntil = .distantPast
        } else {
            failures += 1
            backoffUntil = Date().addingTimeInterval(min(3600, 60 * pow(2, Double(min(failures, 6)))))
        }
        if rewrite {
            rewrite = false
            flush(force: true)
        } else if dirty {
            flush()
        }
    }

    private func save() async -> Bool {
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else {
            lastError = "icloud=\(Self.describe(status))"
            return false
        }
        let now = Date()
        let recordID = CKRecord.ID(recordName: "b-\(installID)")
        let record = CKRecord(recordType: Self.recordType, recordID: recordID)
        record["code"] = FriendStore.shared.code as NSString
        record["version"] = Self.version as NSString
        record["build"] = Self.build as NSString
        record["channel"] = Self.channel as NSString
        record["device"] = Self.machine as NSString
        record["os"] = UIDevice.current.systemVersion as NSString
        record["tz"] = TimeZone.current.identifier as NSString
        record["state"] = (await stateLine()) as NSString
        record["checkpoints"] = renderedCheckpoints() as NSString
        record["firstSeen"] = firstSeen as NSDate
        record["lastSeen"] = now as NSDate
        record["schema"] = NSNumber(value: Self.schema)
        do {
            let result = try await container.publicCloudDatabase.modifyRecords(
                saving: [record],
                deleting: [],
                savePolicy: .allKeys
            )
            if let outcome = result.saveResults[recordID], case .failure(let error) = outcome {
                throw error
            }
            lastError = nil
            lastOK = now
            writes += 1
            print("[telemetry] saved \(recordID.recordName) write#\(writes) events=\(events.count)")
            return true
        } catch {
            lastError = Self.describe(error)
            print("[telemetry] save failed: \(lastError ?? "?")")
            return false
        }
    }

    // MARK: Fields

    private var installID: String {
        if let existing = defaults.string(forKey: Self.installKey) { return existing }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: Self.installKey)
        return made
    }

    private var firstSeen: Date {
        if let stored = defaults.object(forKey: Self.firstSeenKey) as? Date { return stored }
        let now = Date()
        defaults.set(now, forKey: Self.firstSeenKey)
        return now
    }

    private func renderedCheckpoints() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return events.map { event in
            let when = formatter.string(from: Date(timeIntervalSince1970: event.t))
            let repeats = event.n > 1 ? " x\(event.n)" : ""
            let detail = event.d.isEmpty ? "" : " " + event.d
            return "\(when) [\(event.s)] \(event.ok ? "ok  " : "FAIL") \(event.k)\(repeats)\(detail)"
        }.joined(separator: "\n")
    }

    /// Permissions and settings that explain most "it works on my phone" reports.
    private func stateLine() async -> String {
        let center = await UNUserNotificationCenter.current().notificationSettings()
        let icloud = (try? await container.accountStatus()) ?? .couldNotDetermine
        var parts = [
            "icloud=\(Self.describe(icloud))",
            "notif=\(Self.describe(center.authorizationStatus))",
            "motion=\(Self.describe(CMPedometer.authorizationStatus()))",
            "stepsAvail=\(CMPedometer.isStepCountingAvailable())",
            "health=\(HealthKitService.isAvailable)",
            "bgRefresh=\(Self.describe(UIApplication.shared.backgroundRefreshStatus))",
            "lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)",
            "source=\(StepSource.countsAll() ? "all-devices" : "this-phone")",
            "friends=\(FriendStore.shared.friends.count)",
            "lastOK=\(lastOK.map { Int(Date().timeIntervalSince($0)) } ?? -1)sAgo",
            "writes=\(writes)"
        ]
        if let lastError {
            parts.append("lastErr=\(lastError)")
        }
        return parts.joined(separator: " ")
    }

    // MARK: Static helpers

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    /// debug (Xcode debug build), testflight, appstore, or release-local (a release build installed from Xcode).
    static var channel: String {
        #if DEBUG
        return "debug"
        #else
        guard let receipt = Bundle.main.appStoreReceiptURL else { return "release-local" }
        if receipt.lastPathComponent == "sandboxReceipt" { return "testflight" }
        return FileManager.default.fileExists(atPath: receipt.path) ? "appstore" : "release-local"
        #endif
    }

    static var machine: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "sim:\(simulated)"
        }
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    private static func stateLetter() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "a"
        case .inactive: return "i"
        case .background: return "b"
        @unknown default: return "?"
        }
    }

    private static func describe(_ error: Error) -> String {
        if let cloud = error as? CKError {
            let reason = cloud.localizedDescription.prefix(120)
            return "CK\(cloud.code.rawValue):\(reason)"
        }
        return String(describing: error).prefix(140).description
    }

    private static func describe(_ status: CKAccountStatus) -> String {
        switch status {
        case .available: return "available"
        case .noAccount: return "noAccount"
        case .restricted: return "restricted"
        case .couldNotDetermine: return "unknown"
        case .temporarilyUnavailable: return "tempUnavailable"
        @unknown default: return "?"
        }
    }

    private static func describe(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notAsked"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .ephemeral: return "ephemeral"
        @unknown default: return "?"
        }
    }

    private static func describe(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notAsked"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorized: return "authorized"
        @unknown default: return "?"
        }
    }

    private static func describe(_ status: UIBackgroundRefreshStatus) -> String {
        switch status {
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .available: return "available"
        @unknown default: return "?"
        }
    }
}
