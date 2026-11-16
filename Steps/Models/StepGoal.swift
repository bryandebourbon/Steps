import Foundation
import WidgetKit

enum StepGoal {
    static let key = "steps.goal"
    static let suite = "group.com.bryandebourbon.steps"
    static let fallback = 20_000
    /// More than this in one day is not a walk. It must not be shown, saved, or used to scale a chart.
    static let maxInOneDay = 200_000

    /// Zero through the one-day cap. Anything higher is a bad read, for you or for a friend.
    static func possible(_ steps: Int) -> Bool {
        steps >= 0 && steps <= maxInOneDay
    }

    static func load() -> Int {
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        guard defaults.object(forKey: key) != nil else { return fallback }
        return sanitize(defaults.integer(forKey: key))
    }

    @discardableResult
    static func save(_ raw: Int) -> Int {
        let value = sanitize(raw)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.set(value, forKey: key)
        defaults.synchronize()
        WidgetCenter.shared.reloadAllTimelines()
        return value
    }

    static func sanitize(_ raw: Int) -> Int {
        min(max(raw, 500), 200_000)
    }

    static func axisMark(_ value: Int) -> String {
        if value <= 0 { return "0" }
        if value % 1_000 == 0 { return "\(value / 1_000)K" }
        if value % 100 == 0 {
            return "\(value / 1_000).\((value % 1_000) / 100)K"
        }
        return label(value)
    }

    static func label(_ goal: Int) -> String {
        if goal >= 1_000, goal % 1_000 == 0 {
            return "\(goal / 1_000)K"
        }
        if goal >= 10_000 {
            let fraction = goal % 1_000 == 0 ? 0 : 1
            return goal.formatted(.number.notation(.compactName).precision(.fractionLength(fraction)))
        }
        return goal.formatted(.number.grouping(.automatic))
    }
}

enum ChartBars {
    /// Off keeps the week bars in the user’s own color. On mixes in friend colors.
    static let coloredKey = "steps.chart.coloredBars"
}

enum StepSource {
    static let key = "steps.countAllDevices"

    /// Missing value means every device. The pedometer path is the opt-in.
    static func countsAll() -> Bool {
        let defaults = UserDefaults(suiteName: StepGoal.suite) ?? .standard
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key)
    }

    static func save(countsAll: Bool) {
        let defaults = UserDefaults(suiteName: StepGoal.suite) ?? .standard
        defaults.set(countsAll, forKey: key)
        defaults.synchronize()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
