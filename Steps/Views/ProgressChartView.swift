import SwiftUI
import Charts
import UIKit
import CoreHaptics

struct ProgressChartView: View {
    let day: WalkDay
    let scrubDate: Date?
    var weather: WalkForecast.ChartConditions?
    var weatherDays: [DaySteps]?
    var onWeatherDay: (Date) -> Void = { _ in }
    var weatherRefreshFailed = false
    var onWeatherRetry: () -> Void = {}
    var celebrating: Bool = false
    var showCongratulations: Bool = false
    var burstID: Int = 0
    var friends: [FriendCurve] = []
    var userName: String = ""
    var userPhoto: UIImage? = nil
    var portraits: [String: UIImage] = [:]
    var onBegin: (Date) -> Void
    var onChange: (Date) -> Void
    var onEnd: () -> Void
    var received = ReceivedReactions()
    private var myBadges: ReactionBadges { received.badges }
    @State private var showingSenders: FriendReaction?
    var sentBadges: (String) -> ReactionBadges = { _ in .init() }
    var availableReaction: (String) -> FriendReaction? = { _ in nil }
    var onReaction: (String, FriendReaction) async -> Bool = { _, _ in false }
    var onHoldYou: () -> Void = {}
    @State private var weatherReplay = 0

    @State private var lastTickIndex: Int?
    @State private var haptics = ChartHapticPlayer()
    @State private var banner: TenKBannerPlacement?
    @State private var selectedPerson: String?
    @State private var selectionDismiss: Task<Void, Never>?
    private struct Recipient {
        let id: String
        let name: String
    }
    @State private var recipient: Recipient?
    private var choosingReaction: Bool { recipient != nil }
    @State private var reactionStatus: String?
    @State private var nudgeBusy = false
    @AppStorage(ChartInterval.key) private var intervalMinutes = 1
    @AppStorage("steps.chart.portraitDiameter") private var portraitDiameter = 40
    @AppStorage("steps.chart.lineWidth") private var lineWidth = 5.0
    @AppStorage("steps.chart.dashThickness") private var dashThickness = 2.0
    @AppStorage("steps.chart.photoBorder") private var photoBorder = 2.0
    @AppStorage(WeatherSpeed.snowKey) private var snowSpeed = WeatherSpeed.stored(WeatherSpeed.snowKey)
    @AppStorage(WeatherSpeed.windLoopKey) private var windLoops = WeatherSpeed.storedLoops()

    private let youID = "you"
    private static let minPortrait = 24
    private static let maxPortrait = 80
    private static let portraitStep = 4
    private static let minLineWidth = 2.0
    private static let maxLineWidth = 10.0
    private static let minDash = 1.0
    private static let maxDash = 8.0
    private static let minPhotoBorder = 1.0
    private static let maxPhotoBorder = 8.0

    private var shownFriends: [FriendCurve] {
        friends.map { friend in
            var copy = friend
            let capped = friend.samples.filter { StepGoal.possible($0.steps) }
            copy.samples = ChartInterval.plot(drawableSamples(capped), start: day.startOfDay,
                                             minutes: intervalMinutes, date: { $0.date }, steps: { $0.steps })
            return copy
        }
    }

    /// A curve that is zero until one jump draws as a vertical line. Keep the total, drop the spike.
    private func drawableSamples(_ samples: [FriendSample]) -> [FriendSample] {
        guard let last = samples.last else { return [] }
        let earlier = samples.dropLast().map(\.steps).max() ?? 0
        guard earlier > last.steps / 10 else { return [last] }
        return samples
    }

    private var portraitSize: CGFloat { CGFloat(portraitDiameter) }
    private var plotLineWidth: CGFloat { CGFloat(lineWidth) }

    @State private var plotWidth: CGFloat = 0

    // The last reading moves the marker, never the end of the calendar day.
    private var chartEnd: Date {
        guard !day.points.isEmpty else { return day.endOfDay }
        let start = day.startOfDay
        let latest = max(day.points.last?.date ?? start, friends.compactMap { $0.samples.last?.date }.max() ?? start)
        let limit = Calendar.current.isDateInToday(day.date) ? Date() : day.endOfDay
        return min(limit, max(start, latest))
    }

    private var portraitRoom: CGFloat {
        let room = PortraitLayout.span + (portraitSize + max(2, photoBorder)) * 1.5 + 4
        return DayPlot.padding(width: plotWidth, room: room, start: day.startOfDay,
                               end: day.endOfDay, marker: chartEnd)
    }

    private var focus: TrackPoint? {
        if let scrubDate {
            return day.point(nearestTo: scrubDate)
        }
        return day.points.last
    }

    /// One reading per moment. A second sample at the same time, holding the day's total, was left off the line and the photo sat above it.
    private var yourSamples: [(date: Date, steps: Int)] {
        let sorted = day.points
            .map { (date: $0.date, steps: $0.cumulativeSteps) }
            .filter { StepGoal.possible($0.steps) }
            .sorted { $0.date < $1.date }
        var collapsed: [(date: Date, steps: Int)] = []
        for sample in sorted {
            if let last = collapsed.last, abs(sample.date.timeIntervalSince(last.date)) < 1 {
                collapsed[collapsed.count - 1].steps = max(last.steps, sample.steps)
            } else {
                collapsed.append(sample)
            }
        }
        if var last = collapsed.last, last.steps < day.stats.steps, StepGoal.possible(day.stats.steps) {
            last.steps = day.stats.steps
            collapsed[collapsed.count - 1] = last
        }
        if let last = collapsed.last, last.date < chartEnd {
            collapsed.append((date: chartEnd, steps: last.steps))
        }
        return ChartInterval.plot(collapsed, start: day.startOfDay,
                                  minutes: intervalMinutes, date: { $0.date }, steps: { $0.steps })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if weatherDays != nil || weather != nil {
                ViewThatFits(in: .vertical) {
                    weatherPanel.fixedSize(horizontal: false, vertical: true)
                    ScrollView { weatherPanel }
                }
                .frame(maxHeight: 142, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
            }

            chart
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Steps over time compared with your average day")

        }
        .padding(.horizontal, 16)
        .coordinateSpace(name: "progressChart")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black)
        .sheet(item: $showingSenders) { type in
            ReactionSenderList(type: type, senders: type == .nudge ? received.nudges : received.congrats,
                               friends: friends, portraits: portraits)
        }
        .onChange(of: choosingReaction) { _, showing in
            if !showing && !nudgeBusy { scheduleSelectionDismiss() }
        }
        .onPreferenceChange(TenKBannerKey.self) { banner = $0 }
        .overlay {
            GeometryReader { geo in
                if showCongratulations, let banner {
                    CongratulationsBanner(
                        source: CGPoint(x: banner.sourceX, y: banner.sourceY),
                        restY: banner.restY,
                        width: geo.size.width
                    )
                    .id(burstID)
                    .allowsHitTesting(false)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var chartAlerts: [WalkForecast.Advisory] {
        guard case let .loaded(_, alerts) = weather else { return [] }
        let now = Date()
        return alerts.filter {
            $0.expires > now && !$0.summary.localizedCaseInsensitiveContains("special weather statement")
        }
    }

    private var weatherPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(chartAlerts.enumerated()), id: \.offset) { _, alert in
                Link(destination: alert.url) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: alert.summary).font(TodaySummaryRow.font)
                            Text(verbatim: alert.source).font(.caption)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(.yellow)
                    .labelStyle(TodaySummaryRow.WeatherLabel())
                }
                .accessibilityHint("Open the official alert details in Apple Weather")
            }
            if !weatherBands.isEmpty {
                if weatherRefreshFailed {
                    Text("Refresh failed · showing saved forecast").font(.caption)
                }
            } else if let weatherDays {
                if let weather, case .loaded = weather {
                    WeatherHistoryButton(days: weatherDays, select: onWeatherDay) {
                        HStack(spacing: 6) {
                            weatherSummary(weather)
                            TodaySummaryRow.chevron
                        }
                        .frame(maxWidth: .infinity, minHeight: TodaySummaryRow.height, alignment: .leading)
                    }
                } else if let weather {
                    HStack {
                        weatherSummary(weather)
                        Spacer()
                        WeatherHistoryButton(days: weatherDays, select: onWeatherDay) {
                            Image(systemName: "chart.bar")
                                .frame(width: 44, height: TodaySummaryRow.height)
                                .accessibilityLabel("Weather history")
                        }
                    }
                } else {
                    let condition = StationHistory.shared.journal[WalkForecast.dayKey(day.date)]
                    WeatherHistoryButton(days: weatherDays, select: onWeatherDay) {
                        HStack(spacing: 6) {
                            Label(condition?.label ?? "Weather history", systemImage: condition?.symbol ?? "cloud")
                            Spacer(minLength: 0)
                            TodaySummaryRow.chevron
                        }
                        .labelStyle(TodaySummaryRow.WeatherLabel())
                        .font(TodaySummaryRow.font)
                        .frame(maxWidth: .infinity, minHeight: TodaySummaryRow.height, alignment: .leading)
                    }
                }
            } else if let weather {
                weatherSummary(weather)
            }
        }
    }

    private func weatherSummary(_ weather: WalkForecast.ChartConditions) -> some View {
        FlowRow(spacing: 8, lineSpacing: 4) {
            switch weather {
            case .loading:
                Label("Loading weather…", systemImage: "cloud")
            case .locationNeeded:
                Button("Enable location for weather", systemImage: "location", action: onWeatherRetry)
            case .locationDenied:
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: settings) {
                        Label("Allow location in Settings", systemImage: "location.slash")
                    }
                }
            case .unavailable:
                Button("Weather unavailable · Retry", systemImage: "arrow.clockwise", action: onWeatherRetry)
            case .loaded:
                if weatherBands.isEmpty {
                    if !chartAlerts.isEmpty {
                        Label("Weather history", systemImage: "chart.bar")
                    } else {
                        Label("No significant conditions forecast today", systemImage: "cloud.sun")
                    }
                }
                if weatherRefreshFailed { Text("Refresh failed · showing saved forecast") }
            }
        }
        .font(TodaySummaryRow.font)
        .labelStyle(TodaySummaryRow.WeatherLabel())
    }

    private var weatherBands: [(kind: WalkForecast.ChartWeather, intervals: [Range<Date>])] {
        if weatherDays != nil, !Calendar.current.isDateInToday(day.date),
           let saved = StationHistory.shared.journal[WalkForecast.dayKey(day.date)] {
            return WalkForecast.ChartWeather.allCases.compactMap { kind in
                let ranges = saved.windows.filter { $0.kind == kind && $0.start < $0.end }
                    .map { $0.start..<$0.end }
                return ranges.isEmpty ? nil : (kind, ranges)
            }
        }
        guard case let .loaded(weatherHours, _) = weather, day.startOfDay < day.endOfDay else { return [] }
        let bounds = day.startOfDay..<day.endOfDay
        return WalkForecast.ChartWeather.allCases.compactMap { kind in
            let intervals = kind.intervals(in: weatherHours, day: bounds)
            return intervals.isEmpty ? nil : (kind, intervals)
        }
    }

    private struct WeatherTag: Identifiable {
        let kind: WalkForecast.ChartWeather
        let interval: Range<Date>
        let text: String
        let position: CGPoint
        var id: String { kind.rawValue + "-" + String(interval.lowerBound.timeIntervalSince1970) }
    }

    private func weatherTimes(proxy: ChartProxy, plot: CGRect) -> some View {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let now = Date()
        let windows = weatherBands.flatMap { band in
            band.intervals.map { (kind: band.kind, interval: $0) }
        }.sorted { lhs, rhs in
            let past = lhs.interval.upperBound <= now
            if past != (rhs.interval.upperBound <= now) { return !past }
            return lhs.interval.lowerBound < rhs.interval.lowerBound
        }
        let right = proxy.position(forX: day.endOfDay) ?? plot.width
        var layout = WeatherTagLayout(width: min(right, plot.width), height: plot.height)
        var tags: [WeatherTag] = []
        for (kind, interval) in windows {
            guard let start = proxy.position(forX: interval.lowerBound),
                  let end = proxy.position(forX: interval.upperBound) else { continue }
            let summary = DayPlot.summary(kind.label, intervals: [interval], now: now, end: day.endOfDay)
            // On a narrow chart keep the colored icon and time even if the name won't fit.
            for text in [summary, DayPlot.windowText(interval, end: day.endOfDay)] {
                let width = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 30
                guard let point = layout.place(center: (start + end) / 2, labelWidth: width) else { continue }
                tags.append(WeatherTag(kind: kind, interval: interval, text: text,
                                       position: CGPoint(x: plot.minX + point.x, y: plot.minY + point.y)))
                break
            }
        }
        return ForEach(tags) { tag in
            Group {
                if let weatherDays {
                    WeatherHistoryButton(days: weatherDays, select: onWeatherDay) {
                        weatherTag(tag)
                    }
                } else {
                    weatherTag(tag).allowsHitTesting(false)
                }
            }
            .position(tag.position)
        }
    }

    private func weatherTag(_ tag: WeatherTag) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tag.kind.symbol)
                .resizable().scaledToFit().frame(width: 15, height: 13)
                .foregroundStyle(tag.kind.color)
                .accessibilityHidden(true)
            Text(verbatim: tag.text)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DayPlot.summary(tag.kind.label, intervals: [tag.interval], now: Date(), end: day.endOfDay))
    }

    private var chart: some View {
        let counts = [day.stats.steps] + day.points.map(\.cumulativeSteps) + friends.flatMap { $0.samples.map(\.steps) }
        let scale = StepChartScale(counts)
        let end = chartEnd
        return Chart {
            ForEach(weatherBands, id: \.kind) { band in
                ForEach(band.intervals, id: \.lowerBound) { interval in
                    RectangleMark(
                        xStart: .value("Weather starts", interval.lowerBound),
                        xEnd: .value("Weather ends", interval.upperBound),
                        yStart: .value("Band bottom", 0.0),
                        yEnd: .value("Band top", scale.ceiling)
                    )
                    .foregroundStyle(band.kind.color.opacity(band.kind.isPrecipitation ? 0.20 : 0.15))
                    .accessibilityLabel(band.kind.label)
                    .accessibilityValue(
                        "\(interval.lowerBound.formatted(date: .omitted, time: .shortened)) to \(interval.upperBound.formatted(date: .omitted, time: .shortened))"
                    )
                }
            }

            ForEach(shownFriends) { friend in
                ForEach(friend.samples) { sample in
                    LineMark(
                        x: .value("Time", sample.date),
                        y: .value("Steps", sample.steps),
                        series: .value("Series", "Friend-\(friend.colorIndex)")
                    )
                    .foregroundStyle(by: .value("Series", "Friend-\(friend.colorIndex)"))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: plotLineWidth, lineCap: .round, lineJoin: .round))
                }
            }

            // The historical baseline spans the full day, even beyond the live marker.
            ForEach(day.average) { sample in
                LineMark(
                    x: .value("Time", sample.date),
                    y: .value("Average steps", sample.steps),
                    series: .value("Series", "Average")
                )
                .foregroundStyle(by: .value("Series", "Average"))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: plotLineWidth, lineCap: .round, lineJoin: .round))
            }

            if let focus {
                let markDate = scrubDate == nil ? end : focus.date
                let markSteps = scrubDate == nil ? (yourSamples.last?.steps ?? focus.cumulativeSteps) : focus.cumulativeSteps
                RuleMark(x: .value("Scrub", markDate))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1))

                PointMark(
                    x: .value("Time", markDate),
                    y: .value("Steps", markSteps)
                )
                .foregroundStyle(Palette.actual)
                .symbolSize(48)

                PointMark(
                    x: .value("Time", markDate),
                    y: .value("Average", day.averageSteps(at: markDate))
                )
                .foregroundStyle(Palette.average)
                .symbolSize(36)
            }
        }
        .chartXScale(domain: day.startOfDay...day.endOfDay,
                     range: .plotDimension(startPadding: 0, endPadding: portraitRoom))
        .chartYScale(domain: 0...scale.ceiling)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: scale.marks) { value in
                if value.as(Int.self) == scale.top {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [4, 4]))
                        .foregroundStyle(Color.white.opacity(0.2))
                }
                AxisValueLabel {
                    if let mark = value.as(Int.self) {
                        Text(StepGoal.axisMark(mark))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartForegroundStyleScale([
            "Today": Palette.actual,
            "Average": Color.white.opacity(0.32),
            "Friend-0": Palette.friendColor(0),
            "Friend-1": Palette.friendColor(1),
            "Friend-2": Palette.friendColor(2),
            "Friend-3": Palette.friendColor(3),
            "Friend-4": Palette.friendColor(4)
        ])
        .chartPlotStyle { plot in
            plot.background(Color.clear).clipped()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
        }
        .overlay(alignment: .topLeading) {
            if let focus, scrubDate != nil {
                tooltip(for: focus)
                    .padding(.leading, 8)
                    .padding(.top, 4)
                .allowsHitTesting(false)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if celebrating, let point = tenKPlotPoint(proxy: proxy, geo: geo) {
                        TenKMarker()
                            .position(point)
                            .allowsHitTesting(false)
                    }
                    ScrubSurface(
                haptics: haptics,
                onPress: { x in
                    guard !day.points.isEmpty, let date = proxy.value(atX: min(x, proxy.position(forX: end) ?? x), as: Date.self) else { return }
                    lastTickIndex = day.point(nearestTo: date)?.id
                    onBegin(date)
                },
                onMove: { x in
                    guard !day.points.isEmpty, let date = proxy.value(atX: min(x, proxy.position(forX: end) ?? x), as: Date.self) else { return false }
                    onChange(date)
                    guard let point = day.point(nearestTo: date) else { return false }
                    if lastTickIndex != point.id {
                        lastTickIndex = point.id
                        return true
                    }
                    return false
                },
                onEnd: {
                    lastTickIndex = nil
                    onEnd()
                },
                onTap: clearSelection
                    )
                    if let plotAnchor = proxy.plotFrame {
                        let plot = geo[plotAnchor]
                        WeatherBandAnimation(bands: weatherBands, proxy: proxy, snowSpeed: snowSpeed, windSpeed: WeatherSpeed.windDefault, windFrequency: WeatherSpeed.windFrequencyDefault, windStreams: WeatherSpeed.windStreamDefault, windLoops: windLoops, loopSpeed: WeatherSpeed.loopSpeedDefault, waveCount: WeatherSpeed.waveCountDefault, waveHeight: WeatherSpeed.waveHeightDefault, waveLength: WeatherSpeed.waveLengthDefault, waveGap: WeatherSpeed.waveGapDefault, replayToken: weatherReplay)
                            .frame(width: plot.width, height: plot.height)
                            .offset(x: plot.minX, y: plot.minY)
                        weatherTimes(proxy: proxy, plot: plot)
                        personMarks(proxy: proxy, plot: plot, canvas: geo.size)
                        if weather != nil || weatherDays != nil {
                            replayButton
                                .padding(8)
                                .frame(width: plot.width, height: plot.height, alignment: .bottomLeading)
                                .offset(x: plot.minX, y: plot.minY)
                        }
                    }
                }
                .preference(key: TenKOriginKey.self, value: tenKOrigin(proxy: proxy, geo: geo))
                .preference(key: TenKBannerKey.self, value: bannerCenter(proxy: proxy, geo: geo))
            }
        }
        .onAppear {
            portraitDiameter = min(max(portraitDiameter, Self.minPortrait), Self.maxPortrait)
            lineWidth = min(max(lineWidth, Self.minLineWidth), Self.maxLineWidth)
            dashThickness = min(max(dashThickness, Self.minDash), Self.maxDash)
            photoBorder = min(max(photoBorder, Self.minPhotoBorder), Self.maxPhotoBorder)
            haptics.start()
        }
    }


    private var replayButton: some View {
        Button {
            weatherReplay += 1
        } label: {
            Label("Replay", systemImage: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.82), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Replay weather animation")
    }

    private func personMarks(proxy: ChartProxy, plot: CGRect, canvas: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            yourLine(proxy: proxy, plot: plot, canvas: canvas)
            friendMarks(proxy: proxy, plot: plot, canvas: canvas)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
    }

    /// The user line and the user photo share one tip, in the overlay's coordinate space.
    private func yourLine(proxy: ChartProxy, plot: CGRect, canvas: CGSize) -> some View {
        let spots = stepSpots(yourSamples, proxy: proxy)
        let width = plotLineWidth
        return Color.clear
            .frame(width: canvas.width, height: canvas.height)
            .overlay(alignment: .topLeading) {
                Canvas { context, _ in
                    guard spots.count > 1, let start = spots.first else { return }
                    var path = Path()
                    path.move(to: start)
                    for spot in spots.dropFirst() {
                        path.addLine(to: spot)
                    }
                    context.stroke(
                        path,
                        with: .color(Palette.actual),
                        style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
                    )
                }
                .frame(width: plot.width, height: plot.height, alignment: .topLeading)
                .offset(x: plot.minX, y: plot.minY)
            }
            .allowsHitTesting(false)
    }

    /// Step corners in plot-local space. The last spot is the last sample, so the stroke ends on that point.
    private func stepSpots(_ samples: [(date: Date, steps: Int)], proxy: ChartProxy) -> [CGPoint] {
        let ordered = samples.sorted { $0.date < $1.date }
        guard let first = ordered.first,
              let origin = proxy.position(for: (x: first.date, y: first.steps)) else { return [] }
        var spots = [origin]
        var cursor = origin
        for sample in ordered.dropFirst() {
            guard let spot = proxy.position(for: (x: sample.date, y: sample.steps)) else { continue }
            if spot.x != cursor.x {
                spots.append(CGPoint(x: spot.x, y: cursor.y))
            }
            spots.append(spot)
            cursor = spot
        }
        return spots
    }

    private func portraitLayout(_ visible: [FriendCurve], own: (date: Date, steps: Int)?,
                                proxy: ChartProxy, plot: CGRect) -> PortraitLayout {
        var targets: [PortraitLayout.Target] = []
        func append(_ id: String, _ date: Date, _ steps: Int) {
            guard let spot = proxy.position(for: (x: date, y: steps)) else { return }
            let point = CGPoint(x: plot.minX + spot.x, y: plot.minY + spot.y)
            targets.append(.init(id: id, point: point, selected: selectedPerson == id))
        }
        for friend in visible where portraits[friend.id] != nil && !friend.name.isEmpty {
            if let sample = friend.samples.last { append(friend.id, sample.date, sample.steps) }
        }
        if let own, userPhoto != nil || RewardStore.shared.equipped.contains(.halo) || myBadges != ReactionBadges() {
            append(youID, own.date, own.steps)
        }
        return PortraitLayout(targets: targets, plot: plot, size: portraitSize, border: max(2, photoBorder))
    }

    @ViewBuilder
    private func friendMarks(proxy: ChartProxy, plot: CGRect, canvas: CGSize) -> some View {
        let visible = shownFriends
        let own = yourSamples.last
        let layout = portraitLayout(visible, own: own, proxy: proxy, plot: plot)
        let portraitSize = layout.diameter
        ZStack(alignment: .topLeading) {
            ForEach(visible) { friend in
            if let sample = friend.samples.last, !friend.name.isEmpty,
               let plotPoint = proxy.position(for: (x: sample.date, y: sample.steps)) {
                let x = plot.minX + plotPoint.x
                let y = plot.minY + plotPoint.y
                let color = Palette.friendColor(friend.colorIndex)
                let selected = selectedPerson == friend.id
                if selected {
                    stepLine(
                        samples: friend.samples.map { (date: $0.date, steps: $0.steps) },
                        color: color,
                        proxy: proxy,
                        plot: plot,
                        canvas: canvas
                    )
                    .zIndex(4)
                }
                if let photo = portraits[friend.id] {
                    selectableMark(
                        canvasWidth: canvas.width,
                        id: friend.id,
                        name: friend.name,
                        steps: sample.steps,
                        color: color,
                        selected: selected,
                        canNudge: true,
                        x: x,
                        y: y,
                        layout: layout
                    ) {
                        PlotPortrait(
                            image: photo,
                            color: color,
                            diameter: portraitSize,
                            borderWidth: photoBorder
                        )
                    }
                } else {
                    let placed = FriendPlotLabel.placement(name: friend.name, fontSize: 12, x: x, plot: plot)
                    selectableMark(
                        canvasWidth: canvas.width,
                        id: friend.id,
                        name: friend.name,
                        steps: sample.steps,
                        color: color,
                        selected: selected,
                        canNudge: true,
                        x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                        y: y
                    ) {
                        FriendPlotLabel(
                            name: friend.name,
                            color: color,
                            onRight: placed.onRight,
                            width: placed.width,
                            dashThickness: dashThickness
                        )
                    }
                }
            }
        }
        if let point = own,
           let plotPoint = proxy.position(for: (x: point.date, y: point.steps)) {
            let x = plot.minX + plotPoint.x
            let y = plot.minY + plotPoint.y
            let selected = selectedPerson == youID
            let name = userName.isEmpty ? "You" : userName
            if let userPhoto {
                selectableMark(
                    canvasWidth: canvas.width,
                    id: youID,
                    name: name,
                    steps: point.steps,
                    color: .white,
                    selected: selected,
                    canNudge: false,
                    x: x,
                    y: y,
                    layout: layout,
                    onAccount: onHoldYou
                ) {
                    PlotPortrait(
                        image: userPhoto,
                        color: RewardStore.shared.equipped.contains(.halo) ? .yellow : .white,
                        diameter: portraitSize,
                        borderWidth: RewardStore.shared.equipped.contains(.halo) ? max(2, photoBorder) : photoBorder
                    )
                }
            } else if RewardStore.shared.equipped.contains(.halo) || myBadges != ReactionBadges() {
                let ring: Color = RewardStore.shared.equipped.contains(.halo) ? .yellow : .white
                selectableMark(
                    canvasWidth: canvas.width,
                    id: youID, name: name, steps: point.steps, color: ring, selected: selected,
                    canNudge: false,
                    x: x,
                    y: y, layout: layout, onAccount: onHoldYou
                ) {
                    FaceAvatar(image: nil, name: name, size: portraitSize)
                        .background(.black, in: Circle())
                        .overlay(Circle().stroke(ring, lineWidth: max(2, photoBorder)))
                }
            } else if !userName.isEmpty {
                let placed = FriendPlotLabel.placement(name: userName, fontSize: 12, x: x, plot: plot)
                selectableMark(
                    canvasWidth: canvas.width,
                    id: youID,
                    name: name,
                    steps: point.steps,
                    color: .white,
                    selected: selected,
                    canNudge: false,
                    x: placed.onRight ? x + placed.width / 2 : x - placed.width / 2,
                    y: y,
                    onAccount: onHoldYou
                ) {
                    FriendPlotLabel(
                        name: userName,
                        color: .white,
                        onRight: placed.onRight,
                        width: placed.width,
                        dashThickness: dashThickness,
                        shadowed: true
                    )
                }
            }
        }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
    }

    private func selectableMark<Mark: View>(
        canvasWidth: CGFloat,
        id: String,
        name: String,
        steps: Int,
        color: Color,
        selected: Bool,
        canNudge: Bool,
        x pointX: CGFloat,
        y pointY: CGFloat,
        layout: PortraitLayout? = nil,
        onAccount: (() -> Void)? = nil,
        @ViewBuilder mark: @escaping () -> Mark
    ) -> some View {
        let badges = id == youID ? myBadges : sentBadges(id)
        let border = id == youID && (userPhoto == nil || RewardStore.shared.equipped.contains(.halo))
            ? max(2, photoBorder) : photoBorder
        let isAvatar = layout != nil
        let portraitSize = layout?.diameter ?? self.portraitSize
        let center = layout?.centers[id] ?? CGPoint(x: pointX, y: pointY)
        let x = center.x
        let y = center.y
        let radius = isAvatar ? (portraitSize + border) * 0.75 : 16
        return SelectablePlotMark(
            name: name,
            steps: steps,
            color: color,
            selected: selected,
            badges: badges,
            showSenders: id == youID ? { showingSenders = $0 } : nil,
            canReact: canNudge && !choosingReaction,
            nudgeDisabled: nudgeBusy,
            onAccount: onAccount,
            onSelect: { toggleSelection(id) },
            onHold: { chooseReaction(id: id, name: name) },
            mark: mark
        )
        .background {
            if isAvatar {
                GeometryReader { geo in
                    let mid = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                    let start = CGPoint(x: mid.x + pointX - x, y: mid.y + pointY - y)
                    let edge = mid.x - (portraitSize + border) * (selected ? 0.75 : 0.5)
                    Path { path in
                        path.move(to: start)
                        path.addLine(to: CGPoint(x: edge - PortraitLayout.span + 6, y: start.y))
                        path.addLine(to: CGPoint(x: edge - 4, y: mid.y))
                    }
                    .stroke(color.opacity(0.5), style: StrokeStyle(lineWidth: max(0.75, dashThickness * 0.5), lineCap: .round, lineJoin: .round))
                    Circle().fill(color.opacity(0.5)).frame(width: 4, height: 4).position(start)
                }
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if selected && !choosingReaction {
                StepCallout(name: name, steps: steps, color: color, status: reactionStatus,
                            anchor: CGPoint(x: x, y: y), canvasWidth: canvasWidth,
                            radius: radius, badges: badges)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Anchor before position expands the layout to the entire chart. The
        // selected portrait scales visually, so include its ring in the bounds.
        .padding(selected && isAvatar && canNudge
                 ? max(0, radius - portraitSize / 2 - 6) : 0)
        .modifier(reactionMenu(for: id))
        .background {
            if id == youID {
                GeometryReader { geo in
                    Color.clear.preference(key: YouPortraitFrameKey.self, value: geo.frame(in: .named("stepsScreen")))
                }
            }
        }
        .position(x: x, y: y)
        .zIndex(selected ? 5 : (id == youID ? 3 : 1))
    }

    /// A step line in the overlay, so a selected person can paint over the other lines and photos.
    private func stepLine(
        samples: [(date: Date, steps: Int)],
        color: Color,
        proxy: ChartProxy,
        plot: CGRect,
        canvas: CGSize
    ) -> some View {
        let ordered = samples.sorted { $0.date < $1.date }
        var points: [CGPoint] = []
        if let first = ordered.first,
           let origin = proxy.position(for: (x: first.date, y: first.steps)) {
            var cursor = CGPoint(x: plot.minX + origin.x, y: plot.minY + origin.y)
            points.append(cursor)
            for sample in ordered.dropFirst() {
                guard let spot = proxy.position(for: (x: sample.date, y: sample.steps)) else { continue }
                let next = CGPoint(x: plot.minX + spot.x, y: plot.minY + spot.y)
                points.append(CGPoint(x: next.x, y: cursor.y))
                points.append(next)
                cursor = next
            }
        }
        let width = plotLineWidth
        return Canvas { context, _ in
            guard let start = points.first else { return }
            var path = Path()
            path.move(to: start)
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func toggleSelection(_ id: String) {
        if selectedPerson == id {
            clearSelection()
        } else {
            selectedPerson = id
            reactionStatus = nil
            scheduleSelectionDismiss()
        }
    }

    private func clearSelection() {
        selectionDismiss?.cancel()
        selectionDismiss = nil
        selectedPerson = nil
    }

    private func scheduleSelectionDismiss() {
        selectionDismiss?.cancel()
        guard selectedPerson != nil else { return }
        selectionDismiss = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            selectedPerson = nil
        }
    }

    private func reactionMenu(for id: String) -> some ViewModifier {
        ReactionMenu(target: Binding(
            get: { recipient?.id == id ? recipient : nil },
            set: { if recipient?.id == id { recipient = $0 } }
        ), reaction: availableReaction(id), sent: sentBadges(id), send: send)
    }

    private struct ReactionMenu: ViewModifier {
        @Binding var target: Recipient?
        let reaction: FriendReaction?
        let sent: ReactionBadges
        let send: (FriendReaction, Recipient) -> Void

        func body(content: Content) -> some View {
            content.confirmationDialog(
                "Send to \(target?.name ?? "friend")",
                isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
                titleVisibility: .visible, presenting: target
            ) { person in
                if let reaction {
                    let done = sent.includes(reaction)
                    Button(done ? reaction.sentLabel : reaction.actionLabel) { send(reaction, person) }
                        .disabled(done)
                } else {
                    Button("Waiting for today’s steps") {}.disabled(true)
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func chooseReaction(id: String, name: String) {
        guard id != youID, !nudgeBusy, !choosingReaction else { return }
        selectionDismiss?.cancel()
        selectedPerson = id
        reactionStatus = nil
        recipient = Recipient(id: id, name: name)
    }

    private func send(_ reaction: FriendReaction, to target: Recipient) {
        guard !nudgeBusy, target.id != youID else { return }
        selectionDismiss?.cancel()
        selectedPerson = target.id
        nudgeBusy = true
        reactionStatus = "Sending…"
        Task {
            let ok = await onReaction(target.id, reaction)
            nudgeBusy = false
            guard selectedPerson == target.id else { return }
            reactionStatus = ok || sentBadges(target.id).includes(reaction) ? reaction.sentLabel : "Couldn’t send"
            scheduleSelectionDismiss()
        }
    }

    private func tenKPlotPoint(proxy: ChartProxy, geo: GeometryProxy) -> CGPoint? {
        guard let crossing = day.crossing(of: TenKCelebration.threshold),
              let plotAnchor = proxy.plotFrame,
              let plotPoint = proxy.position(for: (x: crossing.date, y: crossing.steps))
        else { return nil }
        let plot = geo[plotAnchor]
        return CGPoint(x: plot.minX + plotPoint.x, y: plot.minY + plotPoint.y)
    }

    private func tenKOrigin(proxy: ChartProxy, geo: GeometryProxy) -> CGPoint? {
        guard let local = tenKPlotPoint(proxy: proxy, geo: geo) else { return nil }
        let chart = geo.frame(in: .named("stepsScreen"))
        return CGPoint(x: chart.minX + local.x, y: chart.minY + local.y)
    }

    /// The 10k mark, and the resting spot halfway up to the chart header.
    private func bannerCenter(proxy: ChartProxy, geo: GeometryProxy) -> TenKBannerPlacement? {
        guard let local = tenKPlotPoint(proxy: proxy, geo: geo) else { return nil }
        let chart = geo.frame(in: .named("progressChart"))
        return TenKBannerPlacement(
            sourceX: chart.minX + local.x,
            sourceY: chart.minY + local.y,
            restY: chart.minY + local.y / 2
        )
    }

    @ViewBuilder
    private func tooltip(for point: TrackPoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Formatters.time.string(from: point.date))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.7))
            Text("\(Formatters.steps(point.cumulativeSteps)) steps")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text(Formatters.distance(meters: point.cumulativeMeters))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

}

/// Always keep the one-minute source intact. Coarser views take the final
/// cumulative observation in each interval, including the unfinished live one.
enum ChartInterval {
    static let key = "steps.chart.intervalMinutes"
    static let limits = 1...60

    static func plot<T>(_ sorted: [T], start: Date, minutes: Int,
                        date: (T) -> Date, steps: (T) -> Int) -> [T] {
        let width = Double(min(limits.upperBound, max(limits.lowerBound, minutes)) * 60)
        var result = [T]()
        var bucket: Int?
        for sample in sorted {
            let index = Int(ceil(date(sample).timeIntervalSince(start) / width))
            if index == bucket {
                result[result.count - 1] = sample
            } else {
                result.append(sample)
                bucket = index
            }
        }
        // Omit interior points on flat runs only when drawing. Keep both ends
        // so the line stays horizontal and the last portrait remains anchored.
        return result.indices.compactMap { i in
            if i > 0, i + 1 < result.count,
               steps(result[i - 1]) == steps(result[i]), steps(result[i]) == steps(result[i + 1]) { return nil }
            return result[i]
        }
    }
}

struct ChartIntervalControl: View {
    @AppStorage(ChartInterval.key) private var minutes = 1

    var body: some View {
        AdjusterCapsule(
            value: "\(minutes) min",
            decreaseLabel: "Decrease chart interval",
            increaseLabel: "Increase chart interval",
            canDecrease: minutes > ChartInterval.limits.lowerBound,
            canIncrease: minutes < ChartInterval.limits.upperBound,
            decrease: { minutes = max(ChartInterval.limits.lowerBound, minutes - 1) },
            increase: { minutes = min(ChartInterval.limits.upperBound, minutes + 1) }
        )
    }
}

struct PortraitSizeControl: View {
    @AppStorage("steps.chart.portraitDiameter") private var portraitDiameter = 40
    private static let minPortrait = 24
    private static let maxPortrait = 80
    private static let portraitStep = 4

    var body: some View {
        AdjusterCapsule(
            value: "\(portraitDiameter)",
            decreaseLabel: "Smaller photos",
            increaseLabel: "Larger photos",
            canDecrease: portraitDiameter > Self.minPortrait,
            canIncrease: portraitDiameter < Self.maxPortrait,
            decrease: { portraitDiameter = max(Self.minPortrait, portraitDiameter - Self.portraitStep) },
            increase: { portraitDiameter = min(Self.maxPortrait, portraitDiameter + Self.portraitStep) }
        )
    }
}

struct LineWidthControl: View {
    @AppStorage("steps.chart.lineWidth") private var lineWidth = 5.0
    private static let minWidth = 2.0
    private static let maxWidth = 10.0

    var body: some View {
        AdjusterCapsule(
            value: "\(Int(lineWidth.rounded()))",
            decreaseLabel: "Thinner lines",
            increaseLabel: "Thicker lines",
            canDecrease: lineWidth > Self.minWidth,
            canIncrease: lineWidth < Self.maxWidth,
            decrease: { lineWidth = max(Self.minWidth, lineWidth - 1) },
            increase: { lineWidth = min(Self.maxWidth, lineWidth + 1) }
        )
    }
}

struct DashThicknessControl: View {
    @AppStorage("steps.chart.dashThickness") private var dashThickness = 2.0
    private static let minWidth = 1.0
    private static let maxWidth = 8.0

    var body: some View {
        AdjusterCapsule(
            value: "\(Int(dashThickness.rounded()))",
            decreaseLabel: "Thinner dash",
            increaseLabel: "Thicker dash",
            canDecrease: dashThickness > Self.minWidth,
            canIncrease: dashThickness < Self.maxWidth,
            decrease: { dashThickness = max(Self.minWidth, dashThickness - 1) },
            increase: { dashThickness = min(Self.maxWidth, dashThickness + 1) }
        )
    }
}

struct PhotoBorderControl: View {
    @AppStorage("steps.chart.photoBorder") private var photoBorder = 2.0
    private static let minWidth = 1.0
    private static let maxWidth = 8.0

    var body: some View {
        AdjusterCapsule(
            value: "\(Int(photoBorder.rounded()))",
            decreaseLabel: "Thinner photo border",
            increaseLabel: "Thicker photo border",
            canDecrease: photoBorder > Self.minWidth,
            canIncrease: photoBorder < Self.maxWidth,
            decrease: { photoBorder = max(Self.minWidth, photoBorder - 1) },
            increase: { photoBorder = min(Self.maxWidth, photoBorder + 1) }
        )
    }
}

private struct AdjusterCapsule: View {
    var value: String
    var decreaseLabel: String
    var increaseLabel: String
    var canDecrease: Bool
    var canIncrease: Bool
    var decrease: () -> Void
    var increase: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            button(systemName: "minus", label: decreaseLabel, enabled: canDecrease, action: decrease)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(minWidth: 28)
                .accessibilityLabel(value)
            button(systemName: "plus", label: increaseLabel, enabled: canIncrease, action: increase)
        }
        .padding(2)
        .background(Color.black.opacity(0.82), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func button(
        systemName: String,
        label: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.white.opacity(enabled ? 1 : 0.28))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

private struct TenKBannerPlacement: Equatable {
    var sourceX: CGFloat
    var sourceY: CGFloat
    var restY: CGFloat
}

/// Places each name-and-steps pill on the same line until it would pass the edge, then starts another line.
private struct FlowRow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let rows = rows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(rows.count - 1, 0))
        let width = proposal.width ?? (rows.map(\.width).max() ?? 0)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        var index = 0
        for row in rows {
            var x = bounds.minX
            for size in row.sizes {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
                index += 1
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var result: [Row] = []
        var current = Row()
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > maxWidth {
                size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                size.width = min(size.width, maxWidth)
            }
            let used = current.sizes.isEmpty ? size.width : current.width + spacing + size.width
            if !current.sizes.isEmpty, used > maxWidth {
                result.append(current)
                current = Row()
            }
            current.width = current.sizes.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.sizes.append(size)
        }
        if !current.sizes.isEmpty {
            result.append(current)
        }
        return result
    }
}

private struct TenKBannerKey: PreferenceKey {
    static var defaultValue: TenKBannerPlacement? = nil
    static func reduce(value: inout TenKBannerPlacement?, nextValue: () -> TenKBannerPlacement?) {
        value = nextValue() ?? value
    }
}

private struct CongratulationsBanner: View {
    var source: CGPoint
    var restY: CGFloat
    var width: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        CongratulationsShimmer()
            .frame(width: width)
            .scaleEffect(arrived || reduceMotion ? 1 : 0.04, anchor: .center)
            .position(
                x: arrived || reduceMotion ? width / 2 : source.x,
                y: arrived || reduceMotion ? restY : source.y
            )
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.spring(response: 0.48, dampingFraction: 0.78)) {
                    arrived = true
                }
            }
    }
}

private struct CongratulationsShimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let font = Font.system(size: 80, weight: .bold, design: .rounded)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0, paused: reduceMotion)) { timeline in
            let band = shimmerBand(at: timeline.date)
            Text("Congratulations")
                .font(font)
                .minimumScaleFactor(0.15)
                .lineLimit(1)
                .foregroundStyle(
                    LinearGradient(
                        stops: shimmerStops(band: band),
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        }
        .padding(.horizontal, 4)
    }

    private func shimmerBand(at date: Date) -> CGFloat {
        guard !reduceMotion else { return 0.5 }
        let oneWay = 0.85
        let elapsed = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: oneWay * 2) / oneWay
        let progress = elapsed <= 1 ? elapsed : 2 - elapsed
        return 0.08 + 0.84 * progress
    }

    private func shimmerStops(band: CGFloat) -> [Gradient.Stop] {
        let center = min(max(band, 0.04), 0.96)
        let start = max(0.02, center - 0.1)
        let end = min(0.98, center + 0.1)
        return [
            .init(color: Color.white.opacity(0.5), location: 0),
            .init(color: Color.white.opacity(0.5), location: start),
            .init(color: .white, location: center),
            .init(color: Color.white.opacity(0.5), location: end),
            .init(color: Color.white.opacity(0.5), location: 1)
        ]
    }
}

private struct TenKMarker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                .frame(width: 18, height: 18)
                .scaleEffect(pulse ? 2.1 : 0.55)
                .opacity(pulse ? 0 : 0.95)
            Circle()
                .fill(Color.white)
                .frame(width: 7, height: 7)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

private struct ReactionSenderList: View {
    let type: FriendReaction
    let senders: [ReactionSender]
    let friends: [FriendCurve]
    let portraits: [String: UIImage]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(senders) { sender in
                let friend = friends.first { $0.id == sender.code }
                let name = friend?.name ?? sender.name
                HStack(spacing: 12) {
                    FaceAvatar(image: sender.code.flatMap { portraits[$0] }, name: name, size: 40)
                        .accessibilityHidden(true)
                    Text(name).font(.headline)
                    Spacer()
                    Text(sender.date, style: .time)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .listStyle(.plain)
            .navigationTitle(type == .nudge ? "Who nudged you" : "Who sent Congrats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .overlay { if senders.isEmpty { Text("No reactions today").foregroundStyle(.secondary) } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}

private struct PlotReactions: View {
    let badges: ReactionBadges
    let showSenders: ((FriendReaction) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let radius = center.y + 3
            if badges.nudges > 0 {
                arc(.nudge, count: badges.nudges, center: center, radius: radius)
            }
            if badges.hearts > 0 {
                arc(.congrats, count: badges.hearts, center: center, radius: radius)
            }
        }
    }

    private func arc(_ type: FriendReaction, count: Int, center: CGPoint, radius: CGFloat) -> some View {
        let top = type == .nudge
        let gaps = Double(max(1, count - 1))
        let ideal = min(top ? 18.0 : 16.0, max(top ? 14.0 : 10.0, Double(radius) * 0.66))
        let size = min(ideal, Double(radius) * (top ? 2.05 : 2.36) / gaps)
        let spacing = min(2.36 / gaps, size * (top ? 1.32 : 1) / Double(radius))
        let extent = spacing * Double(count - 1) / 2
        // Keep the tap areas away from the middle of the portrait.
        let height = max(26, radius * (1 - CGFloat(cos(extent))) + 18)
        let width = max(44, 2 * radius * CGFloat(sin(extent)) + 26)
        let offset = max(height / 2 + 6, radius + 12 - height / 2)
        return ZStack {
            ForEach(0..<count, id: \.self) { i in
                let angle = (Double(i) - Double(count - 1) / 2) * spacing
                Group {
                    if top {
                        Text("👉").font(.system(size: size))
                    } else {
                        Image(systemName: "heart.fill")
                            .font(.system(size: size * 0.88, weight: .bold))
                            .foregroundStyle(.red)
                            .background(Image(systemName: "heart.fill").font(.system(size: size, weight: .black)).foregroundStyle(.white))
                    }
                }
                .fixedSize()
                .shadow(color: .black.opacity(0.65), radius: 1.5, y: 1)
                .offset(x: radius * CGFloat(sin(angle)),
                        y: (top ? -1 : 1) * (radius * CGFloat(cos(angle)) - offset))
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture { showSenders?(type) }
        .allowsHitTesting(showSenders != nil)
        .accessibilityHidden(true)
        .position(x: center.x, y: center.y + (top ? -1 : 1) * offset)
    }
}

private struct StepCallout: View {
    let name: String
    let steps: Int
    let color: Color
    let status: String?
    let anchor: CGPoint
    let canvasWidth: CGFloat
    let radius: CGFloat
    let badges: ReactionBadges

    var body: some View {
        let width = min(164, max(1, canvasWidth - 8))
        let center = min(max(anchor.x, width / 2 + 4), canvasWidth - width / 2 - 4)
        let above = radius + (badges.nudges > 0 ? 34 : 19)
        let below = radius + (badges.hearts > 0 ? 34 : 19)
        HStack(spacing: 5) {
            if let status {
                Text(status)
            } else {
                Text(name)
                Text("\(Formatters.steps(steps)) steps")
                    .monospacedDigit()
                    .layoutPriority(1)
            }
        }
        .font(.system(size: 12, weight: .bold, design: .rounded))
        .lineLimit(1)
        .foregroundStyle(.black)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color, in: Capsule())
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .frame(width: width)
        .fixedSize()
        .offset(x: center - anchor.x, y: anchor.y >= above + 14 ? -above : below)
    }
}

private struct SelectablePlotMark<Mark: View>: View {
    var name: String
    var steps: Int
    var color: Color
    var selected: Bool
    var badges: ReactionBadges
    var showSenders: ((FriendReaction) -> Void)?
    var canReact: Bool
    var nudgeDisabled: Bool
    var onAccount: (() -> Void)? = nil
    var onSelect: () -> Void
    var onHold: () -> Void
    @ViewBuilder var mark: () -> Mark

    var body: some View {
        mark()
            .scaleEffect(selected ? 1.5 : 1)
            .padding(6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .onLongPressGesture(minimumDuration: 0.45) {
                if let onAccount {
                    onAccount()
                    return
                }
                guard canReact, !nudgeDisabled else { return }
                onHold()
            }
            // Keep the badge taps separate from the portrait's selection and long press.
            .overlay {
                if badges != ReactionBadges() {
                    PlotReactions(badges: badges, showSenders: showSenders)
                        .scaleEffect(selected ? 1.5 : 1)
                        .padding(6)
                        .allowsHitTesting(showSenders != nil)
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(selected ? "\(name), \(Formatters.steps(steps)) steps" : "Select \(name)")
            .accessibilityValue([badges.nudges == 1 ? "1 nudge" : badges.nudges > 1 ? "\(badges.nudges) nudges" : "", badges.hearts == 1 ? "1 heart" : badges.hearts > 0 ? "\(badges.hearts) hearts" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityHint(onAccount != nil ? "Press and hold to open your account" : (canReact ? "Tap for steps. Hold for friend options" : ""))
            .modifier(NudgeAccess(enabled: canReact && !nudgeDisabled, action: onHold))
            .modifier(NudgeAccess(enabled: showSenders != nil && badges.nudges > 0, name: "Who nudged you", action: { showSenders?(.nudge) }))
            .modifier(NudgeAccess(enabled: showSenders != nil && badges.hearts > 0, name: "Who sent Congrats", action: { showSenders?(.congrats) }))
            .modifier(NudgeAccess(enabled: onAccount != nil, name: "Account", action: { onAccount?() }))
    }
}

private struct NudgeAccess: ViewModifier {
    var enabled: Bool
    var name: String = "Friend options"
    var action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text(name), action)
        } else {
            content
        }
    }
}

private struct PlotPortrait: View {
    var image: UIImage
    var color: Color
    var diameter: CGFloat
    var borderWidth: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .overlay(Circle().stroke(color, lineWidth: borderWidth))
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
    }
}

private struct FriendPlotLabel: View {
    var name: String
    var color: Color
    var onRight: Bool
    var width: CGFloat
    var fontSize: CGFloat = 12
    var dashThickness: CGFloat = 2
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
            .frame(width: 12, height: dashThickness)
    }

    private var nameText: some View {
        Text(name)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    static func placement(name: String, fontSize: CGFloat, x: CGFloat, plot: CGRect) -> (onRight: Bool, width: CGFloat) {
        let natural = naturalWidth(name: name, fontSize: fontSize)
        let right = plot.maxX - x - 8
        if natural <= right {
            return (true, natural)
        }
        let left = max(x - plot.minX - 8, 28)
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

enum ChartHold {
    static var active = false
    static let changed = Notification.Name("steps.chartHoldChanged")
}

struct ScrubSurface: UIViewRepresentable {
    var allowableMovement: CGFloat = 18
    var haptics: ChartHapticPlayer
    var onPress: (CGFloat) -> Void
    var onMove: (CGFloat) -> Bool
    var onEnd: () -> Void
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(haptics: haptics, onPress: onPress, onMove: onMove, onEnd: onEnd, onTap: onTap)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = false
        let press = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handle(_:))
        )
        press.minimumPressDuration = 0.28
        press.allowableMovement = allowableMovement
        press.cancelsTouchesInView = false
        press.delegate = context.coordinator
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tap.require(toFail: press)
        view.addGestureRecognizer(press)
        view.addGestureRecognizer(tap)
        context.coordinator.haptics.start()
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.haptics = haptics
        context.coordinator.onPress = onPress
        context.coordinator.onMove = onMove
        context.coordinator.onEnd = onEnd
        context.coordinator.onTap = onTap
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var haptics: ChartHapticPlayer
        var onPress: (CGFloat) -> Void
        var onMove: (CGFloat) -> Bool
        var onEnd: () -> Void
        var onTap: () -> Void
        private let impact = UIImpactFeedbackGenerator(style: .heavy)
        private let selection = UISelectionFeedbackGenerator()
        private var armed = false

        init(
            haptics: ChartHapticPlayer,
            onPress: @escaping (CGFloat) -> Void,
            onMove: @escaping (CGFloat) -> Bool,
            onEnd: @escaping () -> Void,
            onTap: @escaping () -> Void
        ) {
            self.haptics = haptics
            self.onPress = onPress
            self.onMove = onMove
            self.onEnd = onEnd
            self.onTap = onTap
            super.init()
            impact.prepare()
            selection.prepare()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handle(_ gesture: UILongPressGestureRecognizer) {
            let point = gesture.location(in: gesture.view)
            switch gesture.state {
            case .began:
                armed = true
                ChartHold.active = true
                NotificationCenter.default.post(name: ChartHold.changed, object: nil)
                impact.impactOccurred(intensity: 1)
                impact.prepare()
                haptics.press()
                onPress(point.x)
            case .changed:
                guard armed else { return }
                if onMove(point.x) {
                    selection.selectionChanged()
                    selection.prepare()
                    haptics.tick()
                }
            case .ended, .cancelled, .failed:
                let wasArmed = armed
                armed = false
                ChartHold.active = false
                if wasArmed {
                    onEnd()
                }
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onTap()
        }
    }
}

final class ChartHapticPlayer {
    private var engine: CHHapticEngine?
    private var pressPlayer: CHHapticPatternPlayer?
    private var tickPlayer: CHHapticPatternPlayer?

    func start() {
        guard engine == nil else {
            try? engine?.start()
            return
        }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = false
            engine.playsHapticsOnly = true
            engine.resetHandler = { [weak self] in
                DispatchQueue.main.async { self?.rebuildPlayers() }
            }
            engine.stoppedHandler = { [weak self] _ in
                DispatchQueue.main.async { self?.rebuildPlayers() }
            }
            try engine.start()
            self.engine = engine
            rebuildPlayers()
        } catch {
            engine = nil
        }
    }

    func press() {
        play(pressPlayer)
    }

    func tick() {
        play(tickPlayer)
    }

    private func play(_ player: CHHapticPatternPlayer?) {
        guard let engine, let player else { return }
        try? engine.start()
        try? player.start(atTime: CHHapticTimeImmediate)
    }

    private func rebuildPlayers() {
        guard let engine else { return }
        try? engine.start()
        pressPlayer = try? engine.makePlayer(with: Self.transient(intensity: 1, sharpness: 0.3))
        tickPlayer = try? engine.makePlayer(with: Self.transient(intensity: 0.85, sharpness: 1))
    }

    private static func transient(intensity: Float, sharpness: Float) throws -> CHHapticPattern {
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: 0
        )
        return try CHHapticPattern(events: [event], parameters: [])
    }
}

enum DayPlot {
    // Use the future part of the day for portraits before reserving extra space.
    static func padding(width: CGFloat, room: CGFloat, start: Date, end: Date, marker: Date) -> CGFloat {
        let duration = end.timeIntervalSince(start)
        guard duration > 0, width > room else { return 0 }
        let elapsed = min(1, max(0, marker.timeIntervalSince(start) / duration))
        guard elapsed > 0 else { return 0 }
        return max(0, width - (width - room) / elapsed)
    }

    static func windowText(_ window: Range<Date>, end: Date) -> String {
        func time(_ date: Date) -> String {
            if date == end { return "midnight" }
            if Calendar.current.component(.minute, from: date) == 0 {
                let hour = date.formatted(.dateTime.hour())
                if hour.contains(where: { $0.isLetter }) { return hour }
            }
            return date.formatted(date: .omitted, time: .shortened)
        }
        return "\(time(window.lowerBound))–\(time(window.upperBound))"
    }

    static func summary(_ kind: String, intervals: [Range<Date>], now: Date, end: Date) -> String {
        let windows = intervals.map { window in
            let range = windowText(window, end: end)
            if window.contains(now) { return range + " (now)" }
            return range
        }
        return kind + " " + windows.joined(separator: ", ")
    }
}

// Give overlapping intervals separate rows and prioritize upcoming conditions.
struct WeatherTagLayout {
    let width: CGFloat
    let height: CGFloat
    private var occupied: [CGRect] = []

    init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }

    mutating func place(center: CGFloat, labelWidth: CGFloat) -> CGPoint? {
        guard labelWidth <= width else { return nil }
        let left = min(max(0, center - labelWidth / 2), width - labelWidth)
        for row in 0..<min(7, max(1, Int(height / 52))) {
            let rect = CGRect(x: left, y: 4 + CGFloat(row) * 23, width: labelWidth, height: 20)
            guard rect.maxY <= height, !occupied.contains(where: { $0.intersects(rect.insetBy(dx: -2, dy: -1)) }) else { continue }
            occupied.append(rect)
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        return nil
    }
}
