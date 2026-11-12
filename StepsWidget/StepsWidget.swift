import AppIntents
import Charts
import CloudKit
import CoreMotion
import HealthKit
import SwiftUI
import UIKit
import WidgetKit

private struct StepSample: Identifiable {
    let id: Int
    let date: Date
    let steps: Int
}

private struct WidgetFriend: Identifiable {
    let id: Int
    var code: String = ""
    var name: String
    var colorIndex: Int
    var points: [StepSample]
    var photo: UIImage? = nil

    var steps: Int { points.last?.steps ?? 0 }

    static func color(_ index: Int) -> Color {
        let colors = [
            Color(red: 0.35, green: 0.78, blue: 1),
            Color(red: 1, green: 0.62, blue: 0.28),
            Color(red: 0.78, green: 0.56, blue: 1),
            Color(red: 0.45, green: 0.9, blue: 0.55),
            Color(red: 1, green: 0.45, blue: 0.62)
        ]
        return colors[index % colors.count]
    }
}

private struct StepsEntry: TimelineEntry {
    var date: Date
    var steps: Int
    var points: [StepSample]
    var average: [StepSample]
    var friends: [WidgetFriend] = []
    var goal: Int = 20_000
    var userName: String = ""
    var userPhoto: UIImage? = nil
    var stepsOnBottom: Bool = false
    var showWeekChart: Bool = false
    var week: [WidgetWeek.Day] = []
    var edgePadding: CGFloat = 4
    var titleSpacing: CGFloat = 0
    var needsHealthAccess: Bool

    var dayStart: Date {
        Calendar.current.startOfDay(for: date)
    }

    var dayEnd: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? date
    }
}

enum WidgetEdgePadding: String, AppEnum {
    case pt0
    case pt2
    case pt4
    case pt6
    case pt10
    case pt12
    case pt14
    case pt16

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Edge Padding")

    static var caseDisplayRepresentations: [WidgetEdgePadding: DisplayRepresentation] = [
        .pt0: "0 pt",
        .pt2: "2 pt",
        .pt4: "4 pt",
        .pt6: "6 pt",
        .pt10: "10 pt",
        .pt12: "12 pt",
        .pt14: "14 pt",
        .pt16: "16 pt",
    ]

    var points: CGFloat {
        switch self {
        case .pt0: 0
        case .pt2: 2
        case .pt4: 4
        case .pt6: 6
        case .pt10: 10
        case .pt12: 12
        case .pt14: 14
        case .pt16: 16
        }
    }
}

enum WidgetTitleSpacing: String, AppEnum {
    case up16
    case up12
    case up10
    case up8
    case up6
    case up4
    case up2
    case zero
    case down2
    case down4
    case down6
    case down8
    case down10
    case down12
    case down16

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Title Spacing")

    static var caseDisplayRepresentations: [WidgetTitleSpacing: DisplayRepresentation] = [
        .up16: "-16 pt",
        .up12: "-12 pt",
        .up10: "-10 pt",
        .up8: "-8 pt",
        .up6: "-6 pt",
        .up4: "-4 pt",
        .up2: "-2 pt",
        .zero: "0 pt",
        .down2: "2 pt",
        .down4: "4 pt",
        .down6: "6 pt",
        .down8: "8 pt",
        .down10: "10 pt",
        .down12: "12 pt",
        .down16: "16 pt",
    ]

    var points: CGFloat {
        switch self {
        case .up16: -16
        case .up12: -12
        case .up10: -10
        case .up8: -8
        case .up6: -6
        case .up4: -4
        case .up2: -2
        case .zero: 0
        case .down2: 2
        case .down4: 4
        case .down6: 6
        case .down8: 8
        case .down10: 10
        case .down12: 12
        case .down16: 16
        }
    }
}

struct StepsWidgetConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Steps"
    static var description = IntentDescription("Today’s steps, with friends behind your line.")

    @Parameter(title: "Steps on the bottom", default: false)
    var stepsOnBottom: Bool

    @Parameter(title: "Show 7-day chart", default: false)
    var showWeekChart: Bool

    @Parameter(title: "Edge padding", default: .pt4)
    var edgePadding: WidgetEdgePadding

    @Parameter(title: "Title spacing", default: .zero)
    var titleSpacing: WidgetTitleSpacing

    @Parameter(title: "People", default: .friends)
    var people: WidgetPeopleSet
}

enum WidgetPeopleSet: String, AppEnum {
    case yourself
    case family
    case friends

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "People")

    static var caseDisplayRepresentations: [WidgetPeopleSet: DisplayRepresentation] = [
        .yourself: "Yourself",
        .family: "Family",
        .friends: "Friends",
    ]
}

private struct StepsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StepsEntry {
        StepsEntry.preview
    }

    func snapshot(for configuration: StepsWidgetConfig, in context: Context) async -> StepsEntry {
        if context.isPreview {
            var preview = StepsEntry.preview
            preview.stepsOnBottom = configuration.stepsOnBottom
            preview.showWeekChart = configuration.showWeekChart
            preview.edgePadding = configuration.edgePadding.points
            preview.titleSpacing = configuration.titleSpacing.points
            preview.friends = WidgetFriends.preview(for: configuration.people, from: preview.friends)
            if configuration.showWeekChart {
                preview.week = WidgetWeek.sample(todaySteps: preview.steps)
                if WidgetWeek.coloredBars {
                    WidgetWeek.attachSampleShares(&preview.week)
                } else {
                    WidgetWeek.attachShares(&preview.week, friends: [:])
                }
            }
            return preview
        }
        return await entry(configuration)
    }

    func timeline(for configuration: StepsWidgetConfig, in context: Context) async -> Timeline<StepsEntry> {
        let base = await entry(configuration)
        let now = Date()
        let calendar = Calendar.current
        let entries = (0..<60).map { minute in
            let date = now.addingTimeInterval(Double(minute) * 60)
            if calendar.isDate(date, inSameDayAs: now) {
                var entry = base
                entry.date = date
                return entry
            }
            return clearedForNewDay(base, on: date)
        }
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(60 * 60)
        let refresh = min(now.addingTimeInterval(60 * 60), midnight.addingTimeInterval(5))
        return Timeline(entries: entries, policy: .after(refresh))
    }

    /// Midnight starts a blank day. Yesterday’s step count and friend lines do not carry over.
    private func clearedForNewDay(_ entry: StepsEntry, on date: Date) -> StepsEntry {
        var entry = entry
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        entry.date = date
        entry.steps = 0
        entry.points = [
            StepSample(id: 0, date: start, steps: 0),
            StepSample(id: 1, date: date, steps: 0)
        ]
        entry.friends = entry.friends.map { friend in
            var friend = friend
            friend.points = []
            return friend
        }
        entry.week = entry.week.map { day in
            guard calendar.isDate(day.date, inSameDayAs: date) else { return day }
            var day = day
            day.steps = 0
            day.shares = day.shares.map { share in
                var share = share
                share.steps = 0
                return share
            }
            return day
        }
        return entry
    }

    private func entry(_ configuration: StepsWidgetConfig) async -> StepsEntry {
        var entry = await StepsLoader.load()
        entry.stepsOnBottom = configuration.stepsOnBottom
        entry.showWeekChart = configuration.showWeekChart
        entry.edgePadding = configuration.edgePadding.points
        entry.titleSpacing = configuration.titleSpacing.points
        WidgetFriends.filter(&entry.friends, to: configuration.people)
        if configuration.showWeekChart {
            entry.week = await WidgetWeek.load(todaySteps: entry.steps)
            let friends = WidgetWeek.coloredBars ? WidgetFriends.weekShares(in: configuration.people) : [:]
            WidgetWeek.attachShares(&entry.week, friends: friends)
        }
        return entry
    }
}

struct StepsChartWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: StepsChartWidget.kind, intent: StepsWidgetConfig.self, provider: StepsProvider()) { entry in
            StepsChartWidgetView(entry: entry)
        }
        .configurationDisplayName("Steps")
        .description("Today’s steps, with friends behind your line.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
            .accessoryCircular, .accessoryInline
        ])
        .contentMarginsDisabled()
    }

    static let kind = "StepsChart"
}

private struct StepsChartWidgetView: View {
    var entry: StepsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            inlineLabel
                .containerBackground(.clear, for: .widget)
        case .accessoryCircular:
            circularGauge
                .containerBackground(for: .widget) {
                    AccessoryWidgetBackground()
                }
        default:
            homeGraph
                .containerBackground(Color.black, for: .widget)
        }
    }

    private var inlineLabel: some View {
        Text(entry.needsHealthAccess ? "Open Steps" : "\(entry.steps.formatted(.number.grouping(.automatic))) steps")
    }

    private var circularGauge: some View {
        Gauge(value: min(Double(entry.steps), Double(entry.goal)), in: 0...Double(entry.goal)) {
            Text("Steps")
        } currentValueLabel: {
            Text(compactCount)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
        }
        .gaugeStyle(.accessoryCircularCapacity)
    }

    private var compactCount: String {
        if entry.needsHealthAccess { return "—" }
        if entry.steps >= 1_000 {
            return entry.steps.formatted(.number.notation(.compactName).precision(.fractionLength(entry.steps >= 10_000 ? 1 : 0)))
        }
        return entry.steps.formatted()
    }

    private var homeGraph: some View {
        GeometryReader { geo in
            let showWeek = family == .systemSmall && entry.showWeekChart
            let pad = max(10, min(geo.size.width, geo.size.height) * 0.07)
            let onBottom = entry.stepsOnBottom
            let wide = geo.size.width > geo.size.height * 1.25
            Group {
                if showWeek {
                    let edge = entry.edgePadding
                    let innerWidth = max(1, geo.size.width - edge * 2)
                    let innerHeight = max(1, geo.size.height - edge * 2)
                    let titleBand = innerHeight / 6
                    let barsBand = innerHeight / 4
                    let chartHeight = max(1, innerHeight - titleBand - barsBand)
                    let chartPad: CGFloat = 4
                    VStack(spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(entry.steps.formatted(.number.grouping(.automatic)))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text("steps")
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.trailing, 28)
                        .offset(y: entry.titleSpacing)
                        .frame(width: innerWidth, height: titleBand, alignment: .leading)
                        graph(
                            in: CGSize(
                                width: max(1, innerWidth - chartPad * 2),
                                height: max(1, chartHeight - chartPad * 2)
                            ),
                            showsNow: false,
                            showsGoalAxis: true
                        )
                        .padding(chartPad)
                        .frame(width: innerWidth, height: chartHeight)
                        WidgetWeekBars(days: entry.week, goal: entry.goal)
                            .frame(width: innerWidth, height: barsBand)
                    }
                    .padding(edge)
                } else if wide, !onBottom {
                    HStack(alignment: .center, spacing: pad) {
                        summary(in: geo.size, stacked: false)
                            .frame(width: min(geo.size.width * 0.36, 180))
                        graph(in: geo.size)
                    }
                    .padding(pad)
                } else if onBottom {
                    VStack(alignment: .leading, spacing: pad * 0.45) {
                        graph(in: geo.size)
                        summary(in: geo.size, stacked: true)
                    }
                    .padding(pad)
                } else {
                    VStack(alignment: .leading, spacing: pad * 0.45) {
                        summary(in: geo.size, stacked: true)
                        graph(in: geo.size)
                    }
                    .padding(pad)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                Button(intent: RefreshStepsIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .padding(.trailing, 4)
                .accessibilityLabel("Refresh")
            }
        }
    }

    @ViewBuilder
    private func summary(in size: CGSize, stacked: Bool) -> some View {
        let numberSize = min(stacked ? 44 : 36, size.height * (stacked ? 0.2 : 0.28))
        VStack(alignment: stacked ? .leading : .center, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(entry.steps.formatted(.number.grouping(.automatic)))
                    .font(.system(size: max(22, numberSize), weight: .thin, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.35)
                    .lineLimit(1)
                Text("steps")
                    .font(.system(size: max(12, numberSize * 0.34), weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize()
            }
            if entry.needsHealthAccess {
                Text("Open Steps")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        }
        .padding(.trailing, stacked && !entry.stepsOnBottom ? 22 : 0)
        .frame(maxWidth: .infinity, alignment: stacked ? .leading : .center)
    }

    private func graph(in size: CGSize, showsNow: Bool = true, showsGoalAxis: Bool = false) -> some View {
        let showCeiling = showsGoalAxis || size.height > 120
        let now = min(max(entry.date, entry.dayStart), entry.dayEnd.addingTimeInterval(-60))
        return Chart {
            ForEach(Array(entry.friends.enumerated()), id: \.element.id) { index, friend in
                ForEach(friend.points) { sample in
                    LineMark(
                        x: .value("Time", sample.date),
                        y: .value("Steps", sample.steps),
                        series: .value("Series", "Friend-\(index)")
                    )
                    .foregroundStyle(by: .value("Series", "Friend-\(index)"))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }
            ForEach(entry.average) { sample in
                LineMark(
                    x: .value("Time", sample.date),
                    y: .value("Average", sample.steps),
                    series: .value("Series", "Average")
                )
                .foregroundStyle(by: .value("Series", "Average"))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(entry.points) { sample in
                LineMark(
                    x: .value("Time", sample.date),
                    y: .value("Steps", sample.steps),
                    series: .value("Series", "Today")
                )
                .foregroundStyle(by: .value("Series", "Today"))
                .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: max(2, size.width / 140), lineCap: .round, lineJoin: .round))
            }
            if showsNow {
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1.25))
            }
        }
        .chartXScale(domain: entry.dayStart...entry.dayEnd)
        .chartYScale(domain: 0...goalCeiling)
        .chartLegend(.hidden)
        .chartForegroundStyleScale([
            "Today": Color.white,
            "Average": Color.white.opacity(0.32),
            "Friend-0": WidgetFriend.color(0),
            "Friend-1": WidgetFriend.color(1),
            "Friend-2": WidgetFriend.color(2),
            "Friend-3": WidgetFriend.color(3),
            "Friend-4": WidgetFriend.color(4)
        ])
        .chartXAxis {
            if showsNow {
                AxisMarks(values: [now]) { value in
                    AxisValueLabel(anchor: .top) {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(.dateTime.hour().minute()))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                    }
                }
            }
        }
        .chartYAxis {
            if showCeiling {
                AxisMarks(position: .trailing, values: goalMarks) { value in
                    if value.as(Int.self) == entry.goal {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [4, 4]))
                            .foregroundStyle(Color.white.opacity(0.2))
                    }
                    AxisValueLabel {
                        if let mark = value.as(Int.self) {
                            Text(WidgetGoal.axisMark(mark))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                    }
                }
            }
        }
        .chartPlotStyle { plot in
            plot.background(Color.clear)
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let plotAnchor = proxy.plotFrame {
                    let plot = geo[plotAnchor]
                    let fontSize: CGFloat = size.width < 180 ? 10 : 12
                    let trailing = geo.size.width - 2
                    let portrait: CGFloat = size.width < 180 ? 18 : 22
                    ZStack {
                    stepLine(proxy: proxy, plot: plot, samples: entry.points, color: .white, width: max(2, size.width / 140))
                        .zIndex(0)
                    if showsNow {
                        nowLine(proxy: proxy, plot: plot, at: now)
                            .zIndex(0)
                    }
                    ForEach(Array(entry.friends.enumerated()), id: \.element.id) { index, friend in
                        if let sample = friend.points.last, !friend.name.isEmpty, friend.photo == nil,
                           let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) {
                            let x = plot.minX + plotPoint.x
                            let y = plot.minY + plotPoint.y
                            let placed = FriendPlotLabel.placement(name: friend.name, fontSize: fontSize, x: x, leading: plot.minX, trailing: trailing)
                            FriendPlotLabel(
                                name: friend.name,
                                color: WidgetFriend.color(index),
                                onRight: placed.onRight,
                                width: placed.width,
                                fontSize: fontSize
                            )
                            .zIndex(1)
                            .position(
                                x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                                y: y
                            )
                        }
                    }
                    if entry.userPhoto == nil, !entry.userName.isEmpty, let sample = entry.points.last,
                       let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) {
                        let x = plot.minX + plotPoint.x
                        let y = plot.minY + plotPoint.y
                        let placed = FriendPlotLabel.placement(name: entry.userName, fontSize: fontSize, x: x, leading: plot.minX, trailing: trailing)
                        FriendPlotLabel(
                            name: entry.userName,
                            color: .white,
                            onRight: placed.onRight,
                            width: placed.width,
                            fontSize: fontSize,
                            shadowed: true
                        )
                        .zIndex(1)
                        .position(
                            x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                            y: y
                        )
                    }
                    ForEach(Array(entry.friends.enumerated()), id: \.element.id) { index, friend in
                        if let photo = friend.photo, let sample = friend.points.last,
                           let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) {
                            let x = plot.minX + plotPoint.x
                            let y = plot.minY + plotPoint.y
                            let placed = WidgetPortraitRow.placement(size: portrait, x: x, leading: plot.minX, trailing: trailing)
                            WidgetPortraitRow(image: photo, color: WidgetFriend.color(index), size: portrait, onRight: placed.onRight)
                                .zIndex(10)
                                .position(
                                    x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                                    y: y
                                )
                        }
                    }
                    if let photo = entry.userPhoto, let sample = entry.points.last,
                       let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) {
                        let x = plot.minX + plotPoint.x
                        let y = plot.minY + plotPoint.y
                        let placed = WidgetPortraitRow.placement(size: portrait, x: x, leading: plot.minX, trailing: trailing)
                        WidgetPortraitRow(image: photo, color: .white, size: portrait, onRight: placed.onRight)
                            .zIndex(20)
                            .position(
                                x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                                y: y
                            )
                    }
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stepLine(proxy: ChartProxy, plot: CGRect, samples: [StepSample], color: Color, width: CGFloat) -> some View {
        let points: [CGPoint] = samples.compactMap { sample in
            guard let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) else { return nil }
            return CGPoint(x: plot.minX + plotPoint.x, y: plot.minY + plotPoint.y)
        }
        return Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            var last = first
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: last.y))
                path.addLine(to: point)
                last = point
            }
        }
        .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func nowLine(proxy: ChartProxy, plot: CGRect, at date: Date) -> some View {
        let x: CGFloat? = {
            guard let plotPoint = proxy.position(for: (x: date, y: 0)) else { return nil }
            return plot.minX + plotPoint.x
        }()
        return Path { path in
            guard let x else { return }
            path.move(to: CGPoint(x: x, y: plot.minY))
            path.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        .stroke(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1.25))
    }

    private var goalMarks: [Int] {
        let quarter = max(entry.goal / 4, 1)
        return [quarter, quarter * 2, quarter * 3, entry.goal]
    }

    private var goalCeiling: Double {
        let friendPeak = entry.friends.flatMap(\.points).map(\.steps).max() ?? 0
        let mine = entry.points.map(\.steps).max() ?? entry.steps
        let typical = entry.average.map(\.steps).max() ?? 0
        let peak = max(entry.goal, mine, friendPeak, typical)
        if peak <= entry.goal { return Double(entry.goal) }
        return Double(peak) * 1.08
    }

}

private struct WidgetPortrait: View {
    var image: UIImage
    var color: Color
    var size: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(color, lineWidth: 1.5))
    }
}

private struct WidgetPortraitRow: View {
    var image: UIImage
    var color: Color
    var size: CGFloat
    var onRight: Bool

    var body: some View {
        HStack(spacing: 3) {
            if onRight {
                dash
                WidgetPortrait(image: image, color: color, size: size)
            } else {
                WidgetPortrait(image: image, color: color, size: size)
                dash
            }
        }
    }

    private var dash: some View {
        Capsule()
            .fill(color)
            .frame(width: 8, height: 1.5)
    }

    /// Photos stay to the right of the point and may sit over the step axis.
    static func placement(size: CGFloat, x: CGFloat, leading: CGFloat, trailing: CGFloat) -> (onRight: Bool, width: CGFloat) {
        _ = (x, leading, trailing)
        return (true, size + 11)
    }
}

private struct FriendPlotLabel: View {
    var name: String
    var color: Color
    var onRight: Bool
    var width: CGFloat
    var fontSize: CGFloat = 12
    var shadowed: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if onRight {
                dash
                nameText
            } else {
                nameText
                dash
            }
        }
        .frame(width: width, alignment: onRight ? .leading : .trailing)
        .shadow(color: shadowed ? .black.opacity(0.95) : .clear, radius: shadowed ? 2 : 0)
        .shadow(color: shadowed ? .black.opacity(0.85) : .clear, radius: shadowed ? 5 : 0)
    }

    private var dash: some View {
        Capsule()
            .fill(color)
            .frame(width: 12, height: 2)
    }

    private var nameText: some View {
        Text(name)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .background {
                if shadowed {
                    Rectangle()
                        .fill(Color.black.opacity(0.7))
                        .padding(.horizontal, -4)
                        .padding(.vertical, -2)
                        .scaleEffect(x: 0.5, y: 0.25)
                }
            }
    }

    static func placement(name: String, fontSize: CGFloat, x: CGFloat, leading: CGFloat, trailing: CGFloat) -> (onRight: Bool, width: CGFloat) {
        let natural = naturalWidth(name: name, fontSize: fontSize)
        if natural <= trailing - x {
            return (true, natural)
        }
        let left = max(x - leading, 28)
        return (false, min(natural, left))
    }

    static func naturalWidth(name: String, fontSize: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let text = ceil((name as NSString).size(withAttributes: [.font: font]).width)
        return text + 18
    }

    static func width(name: String, fontSize: CGFloat, room: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let text = ceil((name as NSString).size(withAttributes: [.font: font]).width)
        return min(text + 18, max(room - 6, 28))
    }
}

@main
struct StepsWidgetBundle: WidgetBundle {
    var body: some Widget {
        StepsChartWidget()
    }
}

private enum AverageDay {
    static func steps(at date: Date, start: Date) -> Int {
        let hour = date.timeIntervalSince(start) / 3600
        let steps: Double
        switch hour {
        case ..<6:
            steps = 80 * hour
        case 6..<9:
            steps = 480 + (hour - 6) * 720
        case 9..<12:
            steps = 2_640 + (hour - 9) * 620
        case 12..<18:
            steps = 4_500 + (hour - 12) * 1_080
        default:
            steps = 10_980 + (hour - 18) * 1_420
        }
        return Int(max(0, steps).rounded())
    }

    static func curve(start: Date) -> [StepSample] {
        (0...48).map { index in
            let date = start.addingTimeInterval(Double(index) * 30 * 60)
            return StepSample(id: index, date: date, steps: steps(at: date, start: start))
        }
    }
}

struct RefreshStepsIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Steps"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        guard WidgetRefresh.claim() else { return .result() }
        defer { WidgetRefresh.finish() }
        await WidgetRefresh.pull()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

private enum WidgetRefresh {
    private static let gap: TimeInterval = 2
    private static let stampKey = "steps.widget.lastRefresh"
    private static let lock = NSLock()
    private static var inFlight = false

    /// First tap runs. Further taps are ignored while a refresh is running and for two seconds after it starts.
    static func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inFlight else { return false }
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suite)
        let last = defaults?.object(forKey: stampKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= gap else { return false }
        inFlight = true
        defaults?.set(Date(), forKey: stampKey)
        return true
    }

    static func finish() {
        lock.lock()
        inFlight = false
        UserDefaults(suiteName: WidgetSnapshot.suite)?.set(Date(), forKey: stampKey)
        lock.unlock()
    }

    static func pull() async {
        let start = Calendar.current.startOfDay(for: Date())
        let now = Date()
        async let stepsUpdate: Void = updateSteps(start: start, now: now)
        async let friendsUpdate: Void = WidgetFriends.refresh(today: start)
        await stepsUpdate
        await friendsUpdate
    }

    private static func updateSteps(start: Date, now: Date) async {
        let current = WidgetSnapshot.load(today: start)
        let previous = current?.steps ?? current?.points.last?.steps ?? 0
        if countsAllDevices() {
            if let curve = await healthCurve(from: start, to: now),
               curve.steps >= previous,
               curve.steps > 0 || previous == 0 {
                saveSteps(start: start, steps: curve.steps, points: curve.points)
                return
            }
        }
        let pedometer = await pedometerTotal(from: start, to: now)
        let total: Int?
        if let pedometer {
            total = pedometer
        } else {
            total = await healthTotal(from: start, to: now)
        }
        guard let total, total >= previous else { return }
        var points = current?.points ?? []
        if points.isEmpty {
            points = [StepSample(id: 0, date: start, steps: 0)]
        }
        if let last = points.last, now.timeIntervalSince(last.date) < 15 {
            points[points.count - 1] = StepSample(id: last.id, date: now, steps: total)
        } else {
            points.append(StepSample(id: points.count, date: now, steps: total))
        }
        saveSteps(start: start, steps: total, points: points)
    }

    private static func saveSteps(start: Date, steps: Int, points: [StepSample]) {
        let snapshot = WidgetSnapshot(
            dayStart: start,
            steps: steps,
            offsets: points.map { $0.date.timeIntervalSince(start) },
            stepsSeries: points.map(\.steps)
        )
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: WidgetSnapshot.key)
        defaults.synchronize()
        CurveCache.save(dayStart: start, steps: steps, points: points)
    }

    private static func countsAllDevices() -> Bool {
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suite)
        guard defaults?.object(forKey: StepSourceKey) != nil else { return true }
        return defaults?.bool(forKey: StepSourceKey) ?? true
    }

    private static let StepSourceKey = "steps.countAllDevices"

    private static func healthCurve(from start: Date, to end: Date) async -> (steps: Int, points: [StepSample])? {
        guard HKHealthStore.isHealthDataAvailable(),
              let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return nil }
        let store = HKHealthStore()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let buckets: [(Date, Double)]? = await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: start,
                intervalComponents: DateComponents(minute: 15)
            )
            query.initialResultsHandler = { _, collection, error in
                _ = store
                guard error == nil, let collection else {
                    continuation.resume(returning: nil)
                    return
                }
                var samples: [(Date, Double)] = []
                collection.enumerateStatistics(from: start, to: end) { statistic, _ in
                    let value = statistic.sumQuantity()?.doubleValue(for: .count()) ?? 0
                    samples.append((statistic.startDate, value))
                }
                continuation.resume(returning: samples)
            }
            store.execute(query)
        }
        guard let buckets else { return nil }
        var cumulative = 0.0
        var points: [StepSample] = []
        for (index, bucket) in buckets.enumerated() {
            cumulative += bucket.1
            points.append(StepSample(id: index, date: bucket.0, steps: Int(cumulative.rounded())))
        }
        let total = points.last?.steps ?? 0
        if let last = points.last, end.timeIntervalSince(last.date) > 30 {
            points.append(StepSample(id: points.count, date: end, steps: total))
        }
        if points.isEmpty {
            points = [
                StepSample(id: 0, date: start, steps: 0),
                StepSample(id: 1, date: end, steps: total)
            ]
        }
        return (total, points)
    }

    private static func pedometerTotal(from start: Date, to end: Date) async -> Int? {
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        let pedometer = CMPedometer()
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: end) { data, error in
                _ = pedometer
                guard error == nil, let steps = data?.numberOfSteps.intValue else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: steps)
            }
        }
    }

    private static func healthTotal(from start: Date, to end: Date) async -> Int? {
        guard HKHealthStore.isHealthDataAvailable(),
              let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return nil }
        let store = HKHealthStore()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                _ = store
                guard error == nil, let quantity = stats?.sumQuantity() else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: Int(quantity.doubleValue(for: .count()).rounded()))
            }
            store.execute(query)
        }
    }
}

private enum StepsLoader {
    static func load() async -> StepsEntry {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        if WidgetSnapshot.load(today: start) == nil {
            await WidgetRefresh.pull()
        }
        if let published = WidgetSnapshot.load(today: start) {
            CurveCache.save(dayStart: start, steps: published.steps, points: published.points)
            let friends = WidgetFriends.load(today: start)
            return entry(now: now, start: start, steps: published.steps, points: published.points, friends: friends, goal: WidgetGoal.load(), userName: WidgetGoal.name(), average: WidgetAverage.load(today: start))
        }
        if let cached = CurveCache.load(today: start) {
            return entry(now: now, start: start, steps: cached.steps, points: cached.points, goal: WidgetGoal.load(), userName: WidgetGoal.name(), average: WidgetAverage.load(today: start))
        }
        return StepsEntry(
            date: now,
            steps: 0,
            points: [StepSample(id: 0, date: start, steps: 0), StepSample(id: 1, date: now, steps: 0)],
            average: WidgetAverage.load(today: start),
            goal: WidgetGoal.load(),
            userName: WidgetGoal.name(),
            userPhoto: WidgetPhotos.user(),
            needsHealthAccess: true
        )
    }

    private static func entry(
        now: Date,
        start: Date,
        steps: Int,
        points: [StepSample],
        friends: [WidgetFriend] = [],
        goal: Int = 20_000,
        userName: String = "",
        average: [StepSample] = []
    ) -> StepsEntry {
        StepsEntry(
            date: now,
            steps: steps,
            points: points,
            average: average,
            friends: friends,
            goal: goal,
            userName: userName,
            userPhoto: WidgetPhotos.user(),
            needsHealthAccess: false
        )
    }

}

private struct WidgetSnapshot: Codable {
    static let suite = "group.com.bryandebourbon.steps"
    static let key = "steps.widget.published"
    static let averageKey = "steps.widget.average"

    var dayStart: Date
    var steps: Int
    var offsets: [TimeInterval]
    var stepsSeries: [Int]

    var points: [StepSample] {
        zip(offsets, stepsSeries).enumerated().map { index, pair in
            StepSample(id: index, date: dayStart.addingTimeInterval(pair.0), steps: pair.1)
        }
    }

    static func load(today: Date) -> WidgetSnapshot? {
        guard let defaults = UserDefaults(suiteName: suite),
              let data = defaults.data(forKey: key),
              let stored = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              Calendar.current.isDate(stored.dayStart, inSameDayAs: today),
              stored.offsets.count == stored.stepsSeries.count else { return nil }
        return stored
    }
}

private enum WidgetWeek {
    struct Share {
        var steps: Int
        var colorIndex: Int?
    }

    struct Day: Identifiable {
        var date: Date
        var steps: Int
        var isToday: Bool
        var letter: String
        var shares: [Share] = []
        var id: Date { date }
    }

    static func load(todaySteps: Int) async -> [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -6, to: today) else { return [] }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var stored = WeekBarMemory.load()
        // The app already saved finished days. Use those instead of asking Health again.
        if !WeekBarMemory.covers(stored, from: start, until: yesterday) {
            let end = calendar.date(byAdding: .day, value: 1, to: today) ?? Date()
            let fresh = countsAllDevices()
                ? await healthTotals(from: start, to: end)
                : await pedometerTotals(from: start, through: today)
            if !fresh.isEmpty {
                stored = WeekBarMemory.merge(stored, fresh: fresh)
            }
        }
        if todaySteps > 0 {
            let key = WeekBarMemory.key(today)
            stored[key] = max(stored[key] ?? 0, todaySteps)
        }
        WeekBarMemory.save(stored, today: today)
        return days(ending: today, totals: WeekBarMemory.dates(stored))
    }

    static func sample(todaySteps: Int) -> [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let pattern = [0.42, 0.7, 0.35, 0.88, 0.55, 0.63, 1.0]
        var totals: [Date: Int] = [:]
        for offset in 0..<7 {
            guard let date = calendar.date(byAdding: .day, value: -6 + offset, to: today) else { continue }
            totals[date] = offset == 6 ? todaySteps : Int((Double(todaySteps) * pattern[offset]).rounded())
        }
        return days(ending: today, totals: totals)
    }

    static func attachShares(_ days: inout [Day], friends: [Int: [Date: Int]]) {
        let calendar = Calendar.current
        for index in days.indices {
            var shares: [Share] = []
            if days[index].steps > 0 {
                shares.append(Share(steps: days[index].steps, colorIndex: nil))
            }
            for colorIndex in friends.keys.sorted() {
                let totals = friends[colorIndex] ?? [:]
                let steps = totals.first { calendar.isDate($0.key, inSameDayAs: days[index].date) }?.value ?? 0
                if steps > 0 {
                    shares.append(Share(steps: steps, colorIndex: colorIndex))
                }
            }
            days[index].shares = shares
        }
    }

    /// Missing value stays off, so the bars use the user’s own color.
    static var coloredBars: Bool {
        UserDefaults(suiteName: WidgetSnapshot.suite)?.bool(forKey: "steps.chart.coloredBars") ?? false
    }

    static func attachSampleShares(_ days: inout [Day]) {
        for index in days.indices where days[index].steps > 0 {
            let you = max(1, days[index].steps)
            days[index].shares = [
                Share(steps: you, colorIndex: nil),
                Share(steps: you, colorIndex: 0),
                Share(steps: you, colorIndex: 1),
                Share(steps: you, colorIndex: 2)
            ]
        }
    }

    private static func days(ending today: Date, totals: [Date: Int]) -> [Day] {
        let calendar = Calendar.current
        return (0..<7).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -6 + offset, to: today) else { return nil }
            return Day(
                date: date,
                steps: totals[date] ?? 0,
                isToday: calendar.isDateInToday(date),
                letter: date.formatted(.dateTime.weekday(.narrow))
            )
        }
    }

    private static func countsAllDevices() -> Bool {
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suite)
        guard defaults?.object(forKey: "steps.countAllDevices") != nil else { return true }
        return defaults?.bool(forKey: "steps.countAllDevices") ?? true
    }

    private static func healthTotals(from start: Date, to end: Date) async -> [Date: Int] {
        guard HKHealthStore.isHealthDataAvailable(),
              let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return [:] }
        let store = HKHealthStore()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: Calendar.current.startOfDay(for: start),
                intervalComponents: DateComponents(day: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                _ = store
                guard error == nil, let collection else {
                    continuation.resume(returning: [:])
                    return
                }
                var totals: [Date: Int] = [:]
                collection.enumerateStatistics(from: start, to: end) { statistic, _ in
                    let steps = Int(statistic.sumQuantity()?.doubleValue(for: .count()) ?? 0)
                    totals[Calendar.current.startOfDay(for: statistic.startDate)] = steps
                }
                continuation.resume(returning: totals)
            }
            store.execute(query)
        }
    }

    private static func pedometerTotals(from start: Date, through today: Date) async -> [Date: Int] {
        guard CMPedometer.isStepCountingAvailable() else { return [:] }
        let calendar = Calendar.current
        let pedometer = CMPedometer()
        var totals: [Date: Int] = [:]
        var day = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: today)
        while day <= last {
            let end = min(calendar.date(byAdding: .day, value: 1, to: day) ?? day, Date())
            let steps: Int? = await withCheckedContinuation { continuation in
                pedometer.queryPedometerData(from: day, to: end) { data, error in
                    if error != nil || data == nil {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: data?.numberOfSteps.intValue ?? 0)
                    }
                }
            }
            if let steps {
                totals[day] = steps
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return totals
    }
}

/// The same week the app saves in the shared group. Finished days are not read again.
private enum WeekBarMemory {
    static let key = "steps.week.totals"

    static func load() -> [String: Int] {
        guard let data = UserDefaults(suiteName: WidgetSnapshot.suite)?.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return stored
    }

    static func save(_ days: [String: Int], today: Date) {
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -40, to: calendar.startOfDay(for: today)) ?? today
        let kept = days.filter { key, _ in
            guard let date = date(from: key) else { return false }
            return date >= cutoff
        }
        guard let data = try? JSONEncoder().encode(kept),
              let defaults = UserDefaults(suiteName: WidgetSnapshot.suite) else { return }
        defaults.set(data, forKey: key)
        defaults.synchronize()
    }

    static func dates(_ stored: [String: Int]) -> [Date: Int] {
        var totals: [Date: Int] = [:]
        for (key, steps) in stored {
            guard let date = date(from: key) else { continue }
            let day = Calendar.current.startOfDay(for: date)
            totals[day] = max(totals[day] ?? 0, steps)
        }
        return totals
    }

    static func covers(_ stored: [String: Int], from start: Date, until end: Date) -> Bool {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: start)
        let stop = calendar.startOfDay(for: end)
        while day < stop {
            if stored[key(day)] == nil { return false }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return false }
            day = next
        }
        return true
    }

    static func merge(_ stored: [String: Int], fresh: [Date: Int]) -> [String: Int] {
        var result = stored
        let calendar = Calendar.current
        for (date, steps) in fresh {
            let dayKey = key(calendar.startOfDay(for: date))
            let held = result[dayKey]
            if steps > (held ?? -1) {
                result[dayKey] = steps
            } else if held == nil {
                result[dayKey] = steps
            }
        }
        return result
    }

    static func key(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func date(from key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }
}

private struct WidgetWeekBars: View {
    var days: [WidgetWeek.Day]
    var goal: Int

    private var displayDays: [WidgetWeek.Day] {
        days.isEmpty ? WidgetWeek.sample(todaySteps: 0) : days
    }

    private var scaleMax: Double {
        let peak = Double(displayDays.map(\.steps).max() ?? 0)
        return max(Double(goal) * 1.25, peak, 1)
    }

    var body: some View {
        GeometryReader { geo in
            let labelHeight: CGFloat = 11
            let maxBarHeight = max(8, geo.size.height - labelHeight - 2)
            let goalFraction = CGFloat(Double(goal) / scaleMax)
            let goalY = maxBarHeight * (1 - goalFraction)

            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(displayDays) { day in
                        let hasSteps = day.steps > 0
                        let fraction = min(1, max(0, Double(day.steps) / scaleMax))
                        let barHeight = hasSteps ? max(4, maxBarHeight * CGFloat(fraction)) : 2.5
                        VStack(spacing: 2) {
                            Spacer(minLength: 0)
                            WidgetCrossedShareBar(shares: day.shares)
                                .frame(maxWidth: 16)
                                .frame(height: barHeight)
                            Text(day.letter)
                                .font(.system(size: 8.5, weight: day.isToday ? .bold : .semibold, design: .rounded))
                                .foregroundStyle(day.isToday ? Color.white : Color.white.opacity(0.5))
                                .frame(height: labelHeight - 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }

                if goal > 0 {
                    Path { path in
                        path.move(to: CGPoint(x: 20, y: goalY))
                        path.addLine(to: CGPoint(x: geo.size.width, y: goalY))
                    }
                    .stroke(
                        Color.white.opacity(0.85),
                        style: StrokeStyle(lineWidth: 0.8, lineCap: .round, dash: [3, 2.5])
                    )
                    Text(WidgetGoal.axisMark(goal))
                        .font(.system(size: 7.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.65))
                        .position(x: 10, y: max(4, goalY))
                }
            }
        }
    }
}

private struct WidgetCrossedShareBar: View {
    var shares: [WidgetWeek.Share]

    private static let tilt = 5.0 * Double.pi / 180

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        let people = shares.filter { $0.steps > 0 }
        if people.isEmpty {
            shape.fill(Color.white.opacity(0.16))
        } else {
            shape.fill(Color.black)
                .overlay { shape.fill(shareGradient(people: people, tilt: Self.tilt)).opacity(0.5) }
                .overlay { shape.fill(shareGradient(people: people, tilt: -Self.tilt)).opacity(0.5) }
        }
    }

    private func shareGradient(people: [WidgetWeek.Share], tilt: Double) -> LinearGradient {
        let start = UnitPoint(x: 0.5 - 0.5 * sin(tilt), y: 1)
        let end = UnitPoint(x: 0.5 + 0.5 * sin(tilt), y: 0)
        let total = people.reduce(0) { $0 + $1.steps }
        guard total > 0 else {
            return LinearGradient(colors: [Color.white.opacity(0.16)], startPoint: start, endPoint: end)
        }
        var acc = 0.0
        var stops: [Gradient.Stop] = []
        for (index, band) in people.enumerated() {
            let color = band.colorIndex.map { WidgetFriend.color($0) } ?? Color.white.opacity(0.92)
            let from = acc / Double(total)
            acc += Double(band.steps)
            let to = acc / Double(total)
            if index == 0 {
                stops.append(.init(color: color, location: 0))
            }
            stops.append(.init(color: color, location: (from + to) / 2))
            if index == people.count - 1 {
                stops.append(.init(color: color, location: 1))
            }
        }
        return LinearGradient(stops: stops, startPoint: start, endPoint: end)
    }
}

private enum WidgetGoal {
    static func load() -> Int {
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite),
              defaults.object(forKey: "steps.goal") != nil else { return 20_000 }
        return min(max(defaults.integer(forKey: "steps.goal"), 500), 200_000)
    }

    static func name() -> String {
        UserDefaults(suiteName: WidgetSnapshot.suite)?.string(forKey: "steps.displayName") ?? ""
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

private enum WidgetAverage {
    private struct Stored: Codable {
        var dayStart: Date
        var offsets: [TimeInterval]
        var steps: [Int]
    }

    static func load(today: Date) -> [StepSample] {
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite),
              let data = defaults.data(forKey: WidgetSnapshot.averageKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              Calendar.current.isDate(stored.dayStart, inSameDayAs: today),
              stored.offsets.count == stored.steps.count else { return [] }
        return zip(stored.offsets, stored.steps).enumerated().map { index, pair in
            StepSample(id: index, date: today.addingTimeInterval(pair.0), steps: pair.1)
        }
    }
}

private enum WidgetPhotos {
    static func user() -> UIImage? {
        guard let data = UserDefaults(suiteName: WidgetSnapshot.suite)?.data(forKey: "steps.widget.userPhoto") else { return nil }
        return UIImage(data: data)
    }
}

private enum WidgetFriends {
    private struct Stored: Codable {
        var code: String?
        var name: String
        var colorIndex: Int
        var offsets: [TimeInterval]
        var steps: [Int]
        var photo: Data? = nil
        var weekKeys: [String]? = nil
        var weekSteps: [Int]? = nil
        var savedDay: String? = nil
    }

    private static let key = "steps.widget.friends"
    private static let containerID = "iCloud.com.bryandebourbon.steps"

    static func filter(_ friends: inout [WidgetFriend], to people: WidgetPeopleSet) {
        switch people {
        case .yourself:
            friends = []
        case .family, .friends:
            let allowed = Set(folderCodes(people))
            friends = friends.filter { allowed.contains($0.code) }
        }
    }

    static func preview(for people: WidgetPeopleSet, from friends: [WidgetFriend]) -> [WidgetFriend] {
        switch people {
        case .yourself: []
        case .family: Array(friends.prefix(2))
        case .friends: friends
        }
    }

    private struct FolderStored: Codable {
        var kind: String
        var codes: [String]
    }

    static func weekShares(in people: WidgetPeopleSet = .friends) -> [Int: [Date: Int]] {
        if people == .yourself { return [:] }
        let allowed = Set(folderCodes(people))
        var result: [Int: [Date: Int]] = [:]
        for friend in read() {
            guard let code = friend.code, allowed.contains(code) else { continue }
            let keys = friend.weekKeys ?? []
            let steps = friend.weekSteps ?? []
            guard keys.count == steps.count, !keys.isEmpty else { continue }
            var totals: [Date: Int] = [:]
            for (key, value) in zip(keys, steps) where value > 0 {
                guard let date = day(from: key) else { continue }
                totals[date] = value
            }
            if !totals.isEmpty {
                result[friend.colorIndex] = totals
            }
        }
        return result
    }

    private static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func day(from key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func folderCodes(_ people: WidgetPeopleSet) -> [String] {
        let kind = people == .family ? "family" : "friends"
        guard let data = UserDefaults(suiteName: WidgetSnapshot.suite)?.data(forKey: "steps.widget.folders"),
              let folders = try? JSONDecoder().decode([FolderStored].self, from: data) else { return [] }
        return folders.first(where: { $0.kind == kind })?.codes ?? []
    }

    static func load(today: Date) -> [WidgetFriend] {
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite) else { return [] }
        if defaults.object(forKey: "steps.widget.showFriends") != nil,
           defaults.bool(forKey: "steps.widget.showFriends") == false {
            return []
        }
        let todayKey = dayKey(today)
        return read().enumerated().map { offset, friend in
            let fresh = friend.savedDay == nil || friend.savedDay == todayKey
            let points = fresh
                ? zip(friend.offsets, friend.steps).enumerated().map { index, pair in
                    StepSample(id: index, date: today.addingTimeInterval(pair.0), steps: pair.1)
                }
                : []
            return WidgetFriend(
                id: offset,
                code: friend.code ?? "",
                name: friend.name,
                colorIndex: offset,
                points: points,
                photo: friend.photo.flatMap { UIImage(data: $0) }
            )
        }
    }

    static func refresh(today: Date) async {
        let current = read()
        let codes = current.compactMap(\.code).filter { !$0.isEmpty }
        guard !codes.isEmpty else { return }
        let container = CKContainer(identifier: containerID)
        let status = (try? await container.accountStatus()) ?? .couldNotDetermine
        guard status == .available else { return }
        let database = container.publicCloudDatabase
        let todayKey = dayKey(today)
        var next: [Stored] = []
        next.reserveCapacity(current.count)
        for friend in current {
            guard let code = friend.code, !code.isEmpty else {
                next.append(friend)
                continue
            }
            guard let record = try? await database.record(for: CKRecord.ID(recordName: code)),
                  let encoded = record["samples"] as? String,
                  let day = record["day"] as? String else {
                next.append(friend)
                continue
            }
            let zone = (record["zone"] as? String).flatMap(TimeZone.init(identifier:))
            let samples = decode(encoded, friendDay: day, zone: zone, viewerStart: today)
            let name = (record["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? friend.name
            if samples.isEmpty {
                var cleared = friend
                cleared.name = name
                cleared.offsets = []
                cleared.steps = []
                cleared.savedDay = todayKey
                next.append(cleared)
                continue
            }
            let incoming = samples.last?.steps ?? 0
            let held = friend.steps.last ?? 0
            let stale = friend.savedDay != todayKey
            guard stale || incoming >= held else {
                next.append(friend)
                continue
            }
            next.append(Stored(
                code: code,
                name: name,
                colorIndex: friend.colorIndex,
                offsets: samples.map { $0.date.timeIntervalSince(today) },
                steps: samples.map(\.steps),
                photo: photoJPEG(from: encoded) ?? friend.photo,
                weekKeys: friend.weekKeys,
                weekSteps: friend.weekSteps,
                savedDay: todayKey
            ))
        }
        guard next.map(\.steps) != current.map(\.steps)
                || next.map(\.name) != current.map(\.name)
                || next.map(\.photo) != current.map(\.photo) else { return }
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.suite),
              let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: key)
        defaults.synchronize()
    }

    private static func photoJPEG(from samples: String) -> Data? {
        guard let part = samples.split(separator: ",").first(where: { $0.hasPrefix("#A#") }) else { return nil }
        var encoded = String(part.dropFirst(3))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = encoded.count % 4
        if remainder > 0 {
            encoded += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: encoded),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let photo = json["photo"] as? String else { return nil }
        return Data(base64Encoded: photo)
    }

    private static func read() -> [Stored] {
        guard let data = UserDefaults(suiteName: WidgetSnapshot.suite)?.data(forKey: key),
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        return stored
    }

    private static func decode(
        _ encoded: String,
        friendDay: String,
        zone: TimeZone?,
        viewerStart: Date
    ) -> [(date: Date, steps: Int)] {
        let friendZone = zone ?? TimeZone.current
        guard let origin = startOfDay(friendDay, zone: friendZone) else { return [] }
        let viewerEnd = viewerStart.addingTimeInterval(24 * 60 * 60)
        let friendEnd = origin.addingTimeInterval(24 * 60 * 60)
        guard origin < viewerEnd, friendEnd > viewerStart else { return [] }

        var points: [(date: Date, steps: Int)] = [(origin, 0)]
        for part in encoded.split(separator: ",") {
            let bits = part.split(separator: ":")
            guard bits.count == 2, let minute = Int(bits[0]), let steps = Int(bits[1]) else { continue }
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
        return visible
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

private enum CurveCache {
    private struct Stored: Codable {
        var dayStart: Date
        var steps: Int
        var offsets: [TimeInterval]
        var stepsSeries: [Int]
    }

    static func save(dayStart: Date, steps: Int, points: [StepSample]) {
        let stored = Stored(
            dayStart: dayStart,
            steps: steps,
            offsets: points.map { $0.date.timeIntervalSince(dayStart) },
            stepsSeries: points.map(\.steps)
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: "steps.widget.curve")
    }

    static func load(today: Date) -> (steps: Int, points: [StepSample])? {
        guard let data = UserDefaults.standard.data(forKey: "steps.widget.curve"),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              Calendar.current.isDate(stored.dayStart, inSameDayAs: today),
              stored.offsets.count == stored.stepsSeries.count else { return nil }
        let points = zip(stored.offsets, stored.stepsSeries).enumerated().map { index, pair in
            StepSample(id: index, date: today.addingTimeInterval(pair.0), steps: pair.1)
        }
        return (stored.steps, points)
    }
}

private extension StepsEntry {
    static var preview: StepsEntry {
        let start = Calendar.current.startOfDay(for: Date())
        let now = Date()
        let elapsed = now.timeIntervalSince(start)
        var points: [StepSample] = []
        let count = 24
        for index in 0...count {
            let fraction = Double(index) / Double(count)
            let date = start.addingTimeInterval(elapsed * fraction)
            let steps = Int((10_600 * fraction * fraction).rounded())
            points.append(StepSample(id: index, date: date, steps: steps))
        }
        return StepsEntry(
            date: now,
            steps: points.last?.steps ?? 0,
            points: points,
            average: AverageDay.curve(start: start),
            needsHealthAccess: false
        )
    }
}
