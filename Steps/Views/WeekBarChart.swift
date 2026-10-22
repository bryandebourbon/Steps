import Charts
import SwiftUI

private struct OverlapBar: Identifiable {
    var id: String
    var date: Date
    var steps: Int
    var color: Color
}

struct FriendWeekMark: Identifiable {
    var id: String
    var name: String
    var colorIndex: Int
    var days: [DaySteps]
}

struct WeekBarChart: View {
    var days: [DaySteps]
    var goal: Int
    var chartHeight: CGFloat = 180
    var selected: Date
    var friends: [FriendWeekMark] = []
    var onSelect: (Date) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last 7 days")
                .font(.system(size: 13, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(Color.white.opacity(0.55))
            Chart {
                ForEach(overlapBars) { bar in
                    BarMark(
                        x: .value("Day", bar.date, unit: .day),
                        y: .value("Steps", bar.steps),
                        width: .ratio(0.62),
                        stacking: .unstacked
                    )
                    .foregroundStyle(bar.color)
                    .cornerRadius(4)
                }
                if goal > 0 {
                    RuleMark(y: .value("Goal", goal))
                        .foregroundStyle(Color.white.opacity(0.28))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
            }
            .chartYScale(domain: 0...ceiling)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { value in
                    AxisValueLabel(centered: true) {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .multilineTextAlignment(.center)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: yMarks) { value in
                    AxisGridLine()
                        .foregroundStyle(Color.white.opacity(0.08))
                    AxisValueLabel {
                        if let steps = value.as(Int.self) {
                            Text(StepGoal.axisMark(steps))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.4))
                        }
                    }
                }
            }
            .frame(height: chartHeight)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plotAnchor = proxy.plotFrame else { return }
                            let plot = geo[plotAnchor]
                            let x = location.x - plot.minX
                            guard let date = proxy.value(atX: x, as: Date.self) else { return }
                            let day = Calendar.current.startOfDay(for: date)
                            guard days.contains(where: { Calendar.current.isDate($0.date, inSameDayAs: day) }) else { return }
                            onSelect(day)
                        }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// Tallest bar is drawn first, so it sits behind. The shortest is last and in front.
    private var overlapBars: [OverlapBar] {
        days.flatMap { day -> [OverlapBar] in
            var people: [(id: String, steps: Int, color: Color)] = []
            if day.steps > 0 {
                people.append(("you", day.steps, Palette.actual))
            }
            for friend in friends {
                guard let match = friend.days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: day.date) }),
                      match.steps > 0 else { continue }
                people.append((friend.id, match.steps, Palette.friendColor(friend.colorIndex)))
            }
            let ordered = people.sorted { lhs, rhs in
                if lhs.steps != rhs.steps { return lhs.steps > rhs.steps }
                if lhs.id == "you" { return false }
                if rhs.id == "you" { return true }
                return lhs.id < rhs.id
            }
            let stamp = day.date.timeIntervalSince1970
            return ordered.map {
                OverlapBar(id: "\(stamp)-\($0.id)", date: day.date, steps: $0.steps, color: $0.color)
            }
        }
    }

    private var ceiling: Double {
        let friendPeak = friends.flatMap(\.days).map(\.steps).max() ?? 0
        return Double(max(goal, days.map(\.steps).max() ?? 0, friendPeak, 1))
    }

    private var yMarks: [Int] {
        [0, Int(ceiling.rounded())]
    }

    private var accessibilityText: String {
        let total = days.reduce(0) { $0 + $1.steps }
        return "Last 7 days, \(total.formatted()) steps"
    }
}
