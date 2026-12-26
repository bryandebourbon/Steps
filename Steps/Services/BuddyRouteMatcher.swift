import Foundation
import CoreLocation

final class BuddyRouteMatcher {
    static let maximumDuration: TimeInterval = 2 * 60 * 60
    static let minimumDuration: TimeInterval = 5 * 60
    static let maximumPoints = Int(maximumDuration / 4) + 1
    private static let sampleInterval: TimeInterval = 5
    private static let minimumOverlap = 0.7
    private static let maximumSeparation = 30.0
    private static let minimumDistance = 250.0

    struct Point: Codable {
        let date: Date
        let latitude: Double
        let longitude: Double

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    struct Route: Codable {
        let account: String
        let start: Date
        let end: Date
        let points: [Point]
    }

    private struct Sample {
        let coordinate: CLLocationCoordinate2D
        let meters: Double
    }

    static func match(_ local: Route, _ peer: Route) -> Date? {
        guard local.account != peer.account,
              let first = samples(in: local), let second = samples(in: peer) else { return nil }
        var shared = 0
        var sharedMeters = 0.0
        for (time, sample) in first {
            guard let other = second[time],
                  Geo.haversine(from: sample.coordinate, to: other.coordinate) <= maximumSeparation else { continue }
            shared += 1
            sharedMeters += min(sample.meters, other.meters)
        }
        guard Double(shared) * sampleInterval >= minimumDuration,
              sharedMeters >= minimumDistance,
              Double(shared) >= minimumOverlap * Double(max(first.count, second.count)) else { return nil }
        return max(local.start, peer.start)
    }

    private static func samples(in route: Route) -> [Int: Sample]? {
        let duration = route.end.timeIntervalSince(route.start)
        guard duration.isFinite, (minimumDuration...maximumDuration).contains(duration),
              route.start.timeIntervalSince1970 > 0, route.end <= Date().addingTimeInterval(60),
              (2...maximumPoints).contains(route.points.count),
              route.points.allSatisfy({ point in
                  (route.start...route.end).contains(point.date) && CLLocationCoordinate2DIsValid(point.coordinate)
              }) else { return nil }

        var result: [Int: Sample] = [:]
        var covered: TimeInterval = 0
        for (previous, next) in zip(route.points, route.points.dropFirst()) {
            let elapsed = next.date.timeIntervalSince(previous.date)
            guard elapsed > 0 else { return nil }
            guard elapsed <= 25 else { continue }
            let meters = Geo.haversine(from: previous.coordinate, to: next.coordinate)
            let speed = meters / elapsed
            guard speed <= 3.5 else { continue }
            covered += elapsed
            guard speed >= 0.45 else { continue }

            let start = previous.date.timeIntervalSince1970
            let end = next.date.timeIntervalSince1970
            let firstBucket = Int(ceil(start / sampleInterval - 0.5))
            let endBucket = Int(ceil(end / sampleInterval - 0.5))
            for bucket in firstBucket..<endBucket {
                let time = (Double(bucket) + 0.5) * sampleInterval
                let coordinate = Geo.interpolate(from: previous.coordinate, to: next.coordinate,
                                                 fraction: (time - start) / elapsed)
                result[bucket] = Sample(coordinate: coordinate, meters: speed * sampleInterval)
            }
        }
        return covered >= minimumOverlap * duration ? result : nil
    }
}
