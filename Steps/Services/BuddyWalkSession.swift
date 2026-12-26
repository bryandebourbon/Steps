import CoreLocation
import Foundation
import Observation

@MainActor @Observable
final class BuddyWalkSession: NSObject {
    enum Phase: Equatable {
        case idle, requesting, recording, checking, ready, comparing, finished
    }

    private(set) var phase = Phase.idle
    private(set) var invite: String?
    private(set) var message: String?
    @ObservationIgnored private lazy var location: CLLocationManager = {
        let location = CLLocationManager()
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.pausesLocationUpdatesAutomatically = false
        return location
    }()
    @ObservationIgnored private let pedometer = PedometerService()
    @ObservationIgnored private var points: [BuddyRouteMatcher.Point] = []
    @ObservationIgnored private var route: BuddyRouteMatcher.Route?
    @ObservationIgnored private var account = ""
    @ObservationIgnored private var friend = ""
    @ObservationIgnored private var started: Date?
    @ObservationIgnored private var exchange: BuddyWalkExchange?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var recordingLimit: Task<Void, Never>?

    func begin(account: String, friend: String) {
        guard phase == .idle, account != friend,
              FriendCode.normalize(account) == account, FriendCode.normalize(friend) == friend else { return }
        self.account = account
        self.friend = friend
        message = nil
        phase = .requesting
        if location.authorizationStatus == .notDetermined {
            location.requestWhenInUseAuthorization()
        } else {
            updateAuthorization()
        }
    }

    private func updateAuthorization() {
        switch location.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard phase == .requesting else { return }
            guard location.accuracyAuthorization == .fullAccuracy else {
                phase = .idle
                message = "Turn on Precise Location for Steps in Settings to record a Buddy Walk."
                return
            }
            started = Date()
            phase = .recording
            location.showsBackgroundLocationIndicator = true
            location.allowsBackgroundLocationUpdates = true
            location.startUpdatingLocation()
            recordingLimit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(BuddyRouteMatcher.maximumDuration))
                guard !Task.isCancelled else { return }
                self?.recordingLimit = nil
                await self?.finish()
            }
        case .restricted, .denied:
            guard phase == .requesting || phase == .recording else { return }
            reset()
            message = "Allow location for Steps in Settings to record a Buddy Walk."
        case .notDetermined:
            break
        @unknown default:
            break
        }
    }

    func finish() async {
        guard phase == .recording, let start = started else { return }
        let end = min(Date(), start.addingTimeInterval(BuddyRouteMatcher.maximumDuration))
        stopLocation()
        phase = .checking
        guard end.timeIntervalSince(start) >= BuddyRouteMatcher.minimumDuration else {
            complete("Record at least five minutes to compare a Buddy Walk.")
            return
        }
        let steps = await pedometer.query(from: start, to: end)?.steps
        guard phase == .checking, started == start else { return }
        guard let steps else {
            complete("Steps couldn’t verify walking activity. Check Motion & Fitness access and try again.")
            return
        }
        guard steps >= 200, points.count >= 2 else {
            complete("Steps couldn’t verify enough walking and GPS coverage for this walk.")
            return
        }
        route = .init(account: account, start: start, end: end, points: points.filter { $0.date <= end })
        points.removeAll()
        phase = .ready
    }

    func showCode() {
        compare(using: BuddyWalkExchange.codePrefix + UUID().uuidString, isHost: true)
    }

    func scan(_ raw: String) {
        guard let code = BuddyWalkExchange.invite(raw) else { return }
        compare(using: code, isHost: false)
    }

    private func compare(using code: String, isHost: Bool) {
        guard phase == .ready, let route else { return }
        phase = .comparing
        message = nil
        invite = isHost ? code : nil
        let exchange = BuddyWalkExchange(code: code, isHost: isHost, route: route, friend: friend)
        self.exchange = exchange
        exchange.start(onResult: { [weak self] remote in
            self?.checked(remote)
        }, onError: { [weak self] in
            self?.retryComparison()
        })
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.retryComparison()
        }
    }

    private func retryComparison() {
        guard phase == .comparing else { return }
        stopComparison()
        phase = .ready
        message = "Couldn’t compare walks. Check Local Network access and try again with both phones nearby."
    }

    private func checked(_ peer: BuddyRouteMatcher.Route) {
        guard phase == .comparing, let route else { return }
        deadline?.cancel()
        invite = nil
        guard let shared = BuddyRouteMatcher.match(route, peer) else {
            complete("The routes didn’t overlap enough to earn Walking Buddies.")
            return
        }
        let saved = RewardStore.shared.recordWalkingBuddies(on: shared, account: account)
        complete(saved ? "You earned Walking Buddies!" : "Steps couldn’t save the medal to this account.")
    }

    private func complete(_ status: String) {
        route = nil
        points.removeAll()
        started = nil
        message = status
        phase = .finished
    }

    func reset() {
        if phase == .recording { stopLocation() }
        stopComparison()
        recordingLimit?.cancel()
        route = nil
        points.removeAll()
        started = nil
        message = nil
        phase = .idle
    }

    private func stopLocation() {
        recordingLimit?.cancel()
        recordingLimit = nil
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
    }

    private func stopComparison() {
        deadline?.cancel()
        deadline = nil
        if let exchange {
            if phase == .finished {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    exchange.stop()
                }
            } else {
                exchange.stop()
            }
        }
        exchange = nil
        invite = nil
    }

    private func add(_ locations: [CLLocation]) {
        guard phase == .recording, let started else { return }
        let latest = started.addingTimeInterval(BuddyRouteMatcher.maximumDuration)
        for fix in locations {
            guard points.count < BuddyRouteMatcher.maximumPoints, fix.timestamp >= started, fix.timestamp <= latest,
                  (0...20).contains(fix.horizontalAccuracy),
                  CLLocationCoordinate2DIsValid(fix.coordinate),
                  points.last.map({ fix.timestamp.timeIntervalSince($0.date) >= 4 }) ?? true else { continue }
            points.append(.init(date: fix.timestamp, latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude))
        }
    }
}

extension BuddyWalkSession: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in updateAuthorization() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in add(locations) }
    }
}
