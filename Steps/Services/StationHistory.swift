import CloudKit
import Observation
import Foundation
import CoreLocation

// Directory snapshot from https://mesonet.agron.iastate.edu/geojson/network.py?network=AZOS&only_online=1
struct WeatherStation: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double

    static let all: [Self] = {
        guard let url = Bundle.main.url(forResource: "WeatherStations", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 4, let lat = Double(parts[1]), let lon = Double(parts[2]) else { return nil }
            return Self(id: String(parts[0]), name: String(parts[3]), latitude: lat, longitude: lon)
        }
    }()

    func distance(from location: CLLocation) -> Double {
        location.distance(from: CLLocation(latitude: latitude, longitude: longitude))
    }
}

enum StationReports {
    // IEM routine METARs. Each sample represents its local clock hour.
    static func request(station: String, start: Date, end: Date) -> URLRequest {
        var url = URLComponents(string: "https://mesonet.agron.iastate.edu/cgi-bin/request/asos.py")!
        let fields = [("station", station), ("data", "wxcodes"), ("data", "tmpf"),
                      ("sts", start.ISO8601Format()), ("ets", end.ISO8601Format()),
                      ("tz", "Etc/UTC"), ("format", "onlycomma"), ("latlon", "no"),
                      ("elev", "no"), ("report_type", "3")]
        url.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        return URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
    }

    static func parse(_ csv: String, station: String, start: Date, end: Date,
                      calendar: Calendar) -> WalkingWeather.Journal {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines = csv.split(whereSeparator: \.isNewline).makeIterator()
        guard let header = lines.next()?.split(separator: ","),
              let wx = header.firstIndex(of: "wxcodes"), let temp = header.firstIndex(of: "tmpf"),
              let valid = header.firstIndex(of: "valid"), let site = header.firstIndex(of: "station") else { return [:] }
        var slots = [Date: Set<WalkForecast.ChartWeather>]()
        while let line = lines.next() {
            let row = line.split(separator: ",", omittingEmptySubsequences: false)
            guard row.count == header.count, row[site] == station, Double(row[temp]) != nil,
                  let date = formatter.date(from: String(row[valid])), date >= start, date < end,
                  let hour = calendar.dateInterval(of: .hour, for: date)?.start else { continue }
            // IEM uses M for no present-weather group on a routine observation.
            // An absent report, unlike a report without precipitation, leaves a gap.
            var kinds = slots[hour] ?? []
            for code in row[wx].split(separator: " ") {
                let token = code.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
                if token.hasPrefix("VC") || token.hasPrefix("DR") || token.hasPrefix("BL") { continue }
                if token.contains("RA") || token.contains("DZ") { kinds.insert(.rain) }
                if token.contains("SN") || token.contains("PL") || token.contains("SG") { kinds.insert(.snow) }
            }
            slots[hour] = kinds
        }
        var journal = WalkingWeather.Journal()
        var day = start
        while day < end, let next = calendar.date(byAdding: .day, value: 1, to: day) {
            var windows = [WalkingWeather.Window]()
            var covered = 0
            for kind in [WalkForecast.ChartWeather.rain, .snow] {
                var cursor = day
                while cursor < next {
                    let stop = min(next, cursor.addingTimeInterval(3600))
                    defer { cursor = stop }
                    guard let sample = slots[cursor] else { continue }
                    if kind == .rain { covered += 1 }
                    guard sample.contains(kind) else { continue }
                    if let last = windows.last, last.kind == kind, last.end == cursor {
                        windows[windows.count - 1] = .init(kind: kind, start: last.start, end: stop)
                    } else {
                        windows.append(.init(kind: kind, start: cursor, end: stop))
                    }
                }
            }
            let expected = Int(ceil(next.timeIntervalSince(day) / 3600))
            if covered >= expected - 2 {
                journal[WalkForecast.dayKey(day, calendar: calendar)] = WalkingWeather(
                    windows: windows.sorted { $0.start < $1.start }, missingHours: expected - covered)
            }
            day = next
        }
        return journal
    }

    static func fetch(station: String, start: Date, end: Date, calendar: Calendar) async throws -> WalkingWeather.Journal {
        let request = request(station: station, start: start, end: end)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let csv = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        return parse(csv, station: station, start: start, end: end, calendar: calendar)
    }
}

@MainActor @Observable
final class StationHistory {
    static let shared = StationHistory()
    private static let key = "steps.stationHistory.v1"
    struct Archive: Codable, Equatable {
        let station: WeatherStation
        let through: Date
        let zone: String
        let journal: WalkingWeather.Journal
    }
    struct WeatherSnapshot: Codable, Equatable {
        var cleared = Date(timeIntervalSince1970: 0)
        var archive: Archive?
        var apple: WalkingWeather.Journal = [:]

        func merging(_ remote: Self, cutoff: String) -> Self {
            // A clear starts a new generation. An offline copy must not restore deleted days.
            var result = cleared >= remote.cleared ? self : remote
            if cleared == remote.cleared {
                result.apple.merge(remote.apple) { $0.combined(with: $1) }
                if let imported = remote.archive, result.archive == nil || imported.through > (result.archive?.through ?? .distantPast) {
                    result.archive = imported
                }
            }
            result.apple = result.apple.filter { $0.key >= cutoff }
            if let old = result.archive {
                result.archive = Archive(station: old.station, through: old.through, zone: old.zone,
                                         journal: old.journal.filter { $0.key >= cutoff })
            }
            return result
        }
    }

    private(set) var loading = false
    private(set) var message: String?
    private(set) var syncing = false
    private(set) var syncStatus = "Sync with private iCloud"
    private static let appleKey = "steps.appleWalkingHistory.v1"
    private static let ownerKey = "steps.weather.owner.v1"
    private static func cache(_ owner: String) -> String { "steps.weather.local.v2." + owner }
    private var owner: String
    private var state: WeatherSnapshot
    var archive: Archive? { state.archive }
    private var appleDays: WalkingWeather.Journal { state.apple }
    private var pending = false
    private var accountRevision = 0
    private let container = CKContainer(identifier: "iCloud.com.bryandebourbon.steps")

    private init() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.ownerKey) ?? ""
        owner = previous
        if let data = defaults.data(forKey: Self.cache(previous)),
           let saved = try? PropertyListDecoder().decode(WeatherSnapshot.self, from: data) {
            state = saved
        } else {
            // Import build 19's local journals on the first upgrade only.
            let decoder = PropertyListDecoder()
            let imported = defaults.data(forKey: Self.key).flatMap { try? decoder.decode(Archive.self, from: $0) }
            let days = defaults.data(forKey: Self.appleKey).flatMap { try? decoder.decode(WalkingWeather.Journal.self, from: $0) }
            state = WeatherSnapshot(archive: imported, apple: days ?? [:])
        }
    }

    private func persist() {
        guard let data = try? PropertyListEncoder().encode(state) else { return }
        let defaults = UserDefaults.standard
        defaults.set(data, forKey: Self.cache(owner))
        defaults.set(owner, forKey: Self.ownerKey)
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Self.appleKey)
    }

    private func changed() {
        persist()
        sync()
    }

    func accountChanged() {
        accountRevision += 1
        message = nil
        if !owner.isEmpty {
            owner = "signed-out"
            state = WeatherSnapshot()
            persist()
        }
        sync()
    }

    func sync() {
        if syncing { pending = true; return }
        syncing = true
        syncStatus = "Syncing with private iCloud…"
        Task {
            defer {
                syncing = false
                if pending { pending = false; sync() }
            }
            let revision = accountRevision
            do {
                guard try await container.accountStatus() == .available else {
                    syncStatus = "Saved locally · Sign in to iCloud"
                    return
                }
                let account = try await container.userRecordID().recordName
                guard revision == accountRevision else { return }
                if owner != account {
                    let defaults = UserDefaults.standard
                    if !owner.isEmpty {
                        state = defaults.data(forKey: Self.cache(account)).flatMap {
                            try? PropertyListDecoder().decode(WeatherSnapshot.self, from: $0)
                        } ?? WeatherSnapshot()
                    }
                    defaults.removeObject(forKey: Self.cache(""))
                    owner = account
                    persist()
                }
                try await reconcile(revision: revision)
                if revision == accountRevision { syncStatus = "Synced with private iCloud" }
            } catch {
                syncStatus = "Saved locally · Tap to retry iCloud"
            }
        }
    }

    private func reconcile(revision: Int) async throws {
        let database = container.privateCloudDatabase
        // Reuse the deployed string field in a separate private record. No public chart writes.
        let id = CKRecord.ID(recordName: "walking-weather-v1")
        let calendar = Calendar.current
        let first = calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: Date()))!
        let cutoff = WalkForecast.dayKey(first)
        for attempt in 0..<3 {
            let record: CKRecord
            let remote: WeatherSnapshot
            do {
                record = try await database.record(for: id)
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "DayChart", recordID: id)
            }
            guard revision == accountRevision else { return }
            if record.recordChangeTag != nil {
                guard let string = record["samples"] as? String, let data = Data(base64Encoded: string) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                remote = try PropertyListDecoder().decode(WeatherSnapshot.self, from: data)
            } else {
                remote = WeatherSnapshot()
            }
            let merged = state.merging(remote, cutoff: cutoff)
            if merged != state {
                state = merged
                message = nil
                persist()
            }
            guard merged != remote else { return }
            record["samples"] = try PropertyListEncoder().encode(merged).base64EncodedString() as NSString
            do {
                _ = try await database.save(record)
                return
            } catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                continue
            }
        }
    }

    var journal: WalkingWeather.Journal {
        (archive?.journal ?? [:]).merging(appleDays) { _, apple in apple }
    }

    func recordCurrent(_ kinds: Set<WalkForecast.ChartWeather>, at date: Date, now: Date = Date()) {
        let calendar = Calendar.current
        guard abs(now.timeIntervalSince(date)) <= 3600,
              let first = calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: now)) else { return }
        let key = WalkForecast.dayKey(date)
        let cutoff = WalkForecast.dayKey(first)
        var updated = appleDays.filter { $0.key >= cutoff }
        guard let value = WalkingWeather.recording(kinds, at: date, previous: updated[key], calendar: calendar) else { return }
        updated[key] = value
        guard updated != appleDays else { return }
        state.apple = updated
        changed()
    }

    func clear() {
        guard !loading else { return }
        state = WeatherSnapshot(cleared: Date())
        message = nil
        changed()
    }

    // Only an explicit station selection can initiate a request. A saved archive
    // remains the completion marker even after all imported days age out.
    func backfill(using station: WeatherStation) async {
        guard !loading, archive == nil else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -30, to: today) else { return }
        let startingOwner = owner
        let startingReset = state.cleared
        loading = true
        message = nil
        defer { loading = false }
        do {
            let imported = try await StationReports.fetch(station: station.id, start: start, end: today, calendar: calendar)
            try Task.checkCancellation()
            guard startingOwner == owner, startingReset == state.cleared, archive == nil else { return }
            guard !imported.isEmpty else {
                message = "Too few hourly reports from \(station.id). Try another station."
                return
            }
            let kept = imported.filter { appleDays[$0.key] == nil }
            let updated = Archive(station: station, through: today, zone: calendar.timeZone.identifier, journal: kept)
            state.archive = updated
            changed()
            message = "Loaded \(kept.count) of 30 days from \(station.id)."
        } catch {
            if !Task.isCancelled { message = "Couldn’t load \(station.id). Check your connection and retry." }

        }
    }
}
