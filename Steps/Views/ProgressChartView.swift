import SwiftUI
import Charts
import UIKit
import CoreHaptics

struct ProgressChartView: View {
    let day: WalkDay
    let scrubDate: Date?
    var celebrating: Bool = false
    var showCongratulations: Bool = false
    var burstID: Int = 0
    var friends: [FriendCurve] = []
    var goal: Int = 20_000
    var userName: String = ""
    var userPhoto: UIImage? = nil
    var portraits: [String: UIImage] = [:]
    var onBegin: (Date) -> Void
    var onChange: (Date) -> Void
    var onEnd: () -> Void
    var onNudge: (String) async -> Bool = { _ in false }
    var onHoldYou: () -> Void = {}

    @State private var lastTickIndex: Int?
    @State private var haptics = ChartHapticPlayer()
    @State private var banner: TenKBannerPlacement?
    @State private var selectedPerson: String?
    @State private var selectionDismiss: Task<Void, Never>?
    @State private var nudgeLabel = "Push and hold to nudge"
    @State private var nudgeBusy = false
    @AppStorage("steps.chart.portraitDiameter") private var portraitDiameter = 40
    @AppStorage("steps.chart.lineWidth") private var lineWidth = 5.0
    @AppStorage("steps.chart.dashThickness") private var dashThickness = 2.0
    @AppStorage("steps.chart.photoBorder") private var photoBorder = 2.0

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
        let capped = friend.samples.filter { $0.steps <= StepGoal.maxInOneDay }
        copy.samples = drawableSamples(capped)
        return copy
        }
    }

    /// A curve that is zero until one jump draws as a vertical line. Keep the total, drop the spike.
    private func drawableSamples(_ samples: [FriendSample]) -> [FriendSample] {
        guard let last = samples.last, last.steps > 0 else { return [] }
        let earlier = samples.dropLast().map(\.steps).max() ?? 0
        guard earlier > last.steps / 10 else { return [last] }
        return samples
    }

    private var portraitSize: CGFloat { CGFloat(portraitDiameter) }
    private var plotLineWidth: CGFloat { CGFloat(lineWidth) }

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
        return collapsed
    }

    private var averageAtFocus: Int {
        guard let focus else { return day.average.last?.steps ?? 0 }
        return day.averageSteps(at: focus.date)
    }

    private func shortName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 7 else { return trimmed }
        return String(trimmed.prefix(7))
    }

    private var comparison: (text: String, isBehind: Bool) {
        Formatters.percentVsAverage(
            actual: {
                let steps = focus?.cumulativeSteps ?? day.stats.steps
                return StepGoal.possible(steps) ? steps : 0
            }(),
            average: averageAtFocus
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowRow(spacing: 12, lineSpacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: comparison.isBehind ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                    Text(comparison.text)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(comparison.isBehind ? Palette.behind : Palette.ahead)

                ForEach(shownFriends) { friend in
                    let selected = selectedPerson == friend.id
                    HStack(alignment: .firstTextBaseline, spacing: selected ? 0 : 5) {
                        if !selected {
                            Circle()
                                .fill(Palette.friendColor(friend.colorIndex))
                                .frame(width: 7, height: 7)
                                .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
                        }
                        Text("\(shortName(friend.name)) \(Formatters.steps(friend.steps))")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(selected ? Color.black : Palette.friendColor(friend.colorIndex))
                            .lineLimit(1)
                            .padding(.horizontal, selected ? 8 : 0)
                            .padding(.vertical, selected ? 2 : 0)
                            .background {
                                if selected {
                                    Capsule().fill(Palette.friendColor(friend.colorIndex))
                                }
                            }
                    }
                    .animation(.spring(response: 0.32, dampingFraction: 0.78), value: selected)
                }
            }

            chart
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Steps over time compared with your average day")

        }
        .padding(.horizontal, 16)
        .coordinateSpace(name: "progressChart")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black)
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

    private var chart: some View {
        Chart {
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
                let markDate = scrubDate == nil ? (yourSamples.last?.date ?? focus.date) : focus.date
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
                    x: .value("Time", focus.date),
                    y: .value("Average", averageAtFocus)
                )
                .foregroundStyle(Palette.average)
                .symbolSize(36)
            }
        }
        .chartXScale(domain: day.startOfDay...day.endOfDay)
        .chartYScale(domain: 0...goalCeiling)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: goalMarks) { value in
                if value.as(Int.self) == goal {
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
            "Today": Color.white,
            "Average": Color.white.opacity(0.32),
            "Friend-0": Palette.friendColor(0),
            "Friend-1": Palette.friendColor(1),
            "Friend-2": Palette.friendColor(2),
            "Friend-3": Palette.friendColor(3),
            "Friend-4": Palette.friendColor(4)
        ])
        .chartPlotStyle { plot in
            plot.background(Color.clear)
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
                    guard !day.points.isEmpty, let date = proxy.value(atX: x, as: Date.self) else { return }
                    lastTickIndex = day.point(nearestTo: date)?.id
                    onBegin(date)
                },
                onMove: { x in
                    guard !day.points.isEmpty, let date = proxy.value(atX: x, as: Date.self) else { return false }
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
                        personMarks(proxy: proxy, plot: geo[plotAnchor], canvas: geo.size)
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
            if abs(spot.x - cursor.x) > 0.5 {
                spots.append(CGPoint(x: spot.x, y: cursor.y))
            }
            spots.append(spot)
            cursor = spot
        }
        return spots
    }

    @ViewBuilder
    private func friendMarks(proxy: ChartProxy, plot: CGRect, canvas: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(shownFriends) { friend in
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
                        id: friend.id,
                        name: friend.name,
                        steps: sample.steps,
                        color: color,
                        selected: selected,
                        canNudge: true,
                        x: PlotPortraitRow.centerX(
                            pointX: x,
                            diameter: portraitSize,
                            dayEnd: plot.maxX,
                            borderWidth: photoBorder,
                            selected: selected
                        ),
                        y: y,
                        stepsLift: PlotPortraitRow.stepsLift(diameter: portraitSize),
                        nudgeDrop: PlotPortraitRow.nudgeDrop(diameter: portraitSize),
                        scalesSelection: false
                    ) {
                        PlotPortraitRow(
                            image: photo,
                            color: color,
                            diameter: portraitSize,
                            borderWidth: photoBorder,
                            selected: selected
                        )
                    }
                    .animation(.spring(response: 0.28, dampingFraction: 0.82), value: portraitDiameter)
                } else {
                    let placed = FriendPlotLabel.placement(name: friend.name, fontSize: 12, x: x, plot: plot)
                    selectableMark(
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
        if let point = yourSamples.last,
           let plotPoint = proxy.position(for: (x: point.date, y: point.steps)) {
            let x = plot.minX + plotPoint.x
            let y = plot.minY + plotPoint.y
            let selected = selectedPerson == youID
            let name = userName.isEmpty ? "You" : userName
            if let userPhoto {
                selectableMark(
                    id: youID,
                    name: name,
                    steps: point.steps,
                    color: .white,
                    selected: selected,
                    canNudge: false,
                    x: PlotPortraitRow.centerX(
                        pointX: x,
                        diameter: portraitSize,
                        dayEnd: plot.maxX,
                        borderWidth: photoBorder,
                        selected: selected
                    ),
                    y: y,
                    stepsLift: PlotPortraitRow.stepsLift(diameter: portraitSize),
                    nudgeDrop: PlotPortraitRow.nudgeDrop(diameter: portraitSize),
                    scalesSelection: false,
                    onAccount: onHoldYou
                ) {
                    PlotPortraitRow(
                        image: userPhoto,
                        color: .white,
                        diameter: portraitSize,
                        borderWidth: photoBorder,
                        selected: selected
                    )
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.82), value: portraitDiameter)
            } else if !userName.isEmpty {
                let placed = FriendPlotLabel.placement(name: userName, fontSize: 12, x: x, plot: plot)
                selectableMark(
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
        id: String,
        name: String,
        steps: Int,
        color: Color,
        selected: Bool,
        canNudge: Bool,
        x: CGFloat,
        y: CGFloat,
        accessoryOffset: CGFloat = 0,
        stepsLift: CGFloat = 38,
        nudgeDrop: CGFloat = 46,
        scalesSelection: Bool = true,
        onAccount: (() -> Void)? = nil,
        @ViewBuilder mark: @escaping () -> Mark
    ) -> some View {
        SelectablePlotMark(
            name: name,
            steps: steps,
            color: color,
            selected: selected,
            nudgeTitle: canNudge ? nudgeLabel : nil,
            nudgeDisabled: nudgeBusy,
            accessoryOffset: accessoryOffset,
            stepsLift: stepsLift,
            nudgeDrop: nudgeDrop,
            scalesSelection: scalesSelection,
            onAccount: onAccount,
            onSelect: { toggleSelection(id) },
            onHold: {
                if selectedPerson != id {
                    selectedPerson = id
                    nudgeLabel = "Push and hold to nudge"
                    nudgeBusy = false
                }
                sendNudge(to: id)
                scheduleSelectionDismiss()
            },
            mark: mark
        )
        .position(x: x, y: y)
        .zIndex(id == youID ? 3 : (selected ? 5 : 1))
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
            nudgeLabel = "Push and hold to nudge"
            nudgeBusy = false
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

    private func sendNudge(to id: String) {
        guard id != youID, !nudgeBusy else { return }
        nudgeBusy = true
        nudgeLabel = "Nudging"
        Task {
            let ok = await onNudge(id)
            guard selectedPerson == id else { return }
            nudgeBusy = false
            nudgeLabel = ok ? "Sent" : "Try again"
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

    /// The 10k mark, and the resting spot halfway up to the vs-average line.
    private func bannerCenter(proxy: ChartProxy, geo: GeometryProxy) -> TenKBannerPlacement? {
        guard let local = tenKPlotPoint(proxy: proxy, geo: geo) else { return nil }
        let chart = geo.frame(in: .named("progressChart"))
        return TenKBannerPlacement(
            sourceX: chart.minX + local.x,
            sourceY: chart.minY + local.y,
            restY: chart.minY + local.y / 2
        )
    }

    private var goalMarks: [Int] {
        let quarter = max(goal / 4, 1)
        return [quarter, quarter * 2, quarter * 3, goal]
    }

    /// The top of the chart is the goal, unless someone has already walked past it.
    private var goalCeiling: Double {
        let mine = day.points.map(\.cumulativeSteps).filter(StepGoal.possible).max()
            ?? (StepGoal.possible(day.stats.steps) ? day.stats.steps : 0)
        let theirs = friends.flatMap(\.samples).map(\.steps).filter(StepGoal.possible).max() ?? 0
        let typical = day.average.map(\.steps).filter(StepGoal.possible).max() ?? 0
        let peak = max(goal, mine, theirs, typical)
        if peak <= goal { return Double(goal) }
        return Double(peak) * 1.08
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

private struct SelectablePlotMark<Mark: View>: View {
    var name: String
    var steps: Int
    var color: Color
    var selected: Bool
    var nudgeTitle: String?
    var nudgeDisabled: Bool
    var accessoryOffset: CGFloat = 0
    var stepsLift: CGFloat = 38
    var nudgeDrop: CGFloat = 46
    var scalesSelection: Bool = true
    var onAccount: (() -> Void)? = nil
    var onSelect: () -> Void
    var onHold: () -> Void
    @ViewBuilder var mark: () -> Mark

    var body: some View {
        mark()
            .scaleEffect(selected && scalesSelection ? 1.5 : 1)
            .padding(6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .onLongPressGesture(minimumDuration: 0.45) {
                if let onAccount {
                    onAccount()
                    return
                }
                guard nudgeTitle != nil, !nudgeDisabled else { return }
                onHold()
            }
            .overlay {
                if selected, let nudgeTitle {
                    Text(nudgeTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(color, in: Capsule())
                        .fixedSize()
                        .offset(x: accessoryOffset, y: nudgeDrop)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(selected ? "\(name), \(Formatters.steps(steps)) steps" : "Select \(name)")
            .accessibilityHint(onAccount != nil ? "Press and hold to open your account" : (nudgeTitle == nil ? "" : "Push and hold to nudge"))
            .modifier(NudgeAccess(enabled: nudgeTitle != nil && !nudgeDisabled, action: onHold))
            .modifier(NudgeAccess(enabled: onAccount != nil, name: "Account", action: { onAccount?() }))
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: selected)
    }
}

private struct NudgeAccess: ViewModifier {
    var enabled: Bool
    var name: String = "Nudge"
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

/// The photo's center is the last point on the line.
private struct PlotPortraitRow: View {
    var image: UIImage
    var color: Color
    var diameter: CGFloat
    var borderWidth: CGFloat
    var selected: Bool

    var body: some View {
        PlotPortrait(image: image, color: color, diameter: diameter, borderWidth: borderWidth)
            .scaleEffect(selected ? 1.5 : 1)
    }

    /// Selected photos draw at 1.5×. The step count sits above the nudge, and the nudge sits between that count and the circle.
    static func stepsLift(diameter: CGFloat) -> CGFloat {
        let circleTop = diameter * 0.75
        return circleTop + 6 + nudgeHeight + 6 + numberHeight / 2
    }

    static func nudgeDrop(diameter: CGFloat) -> CGFloat {
        let circleTop = diameter * 0.75
        return -(circleTop + 6 + nudgeHeight / 2)
    }

    private static let nudgeHeight: CGFloat = 24
    private static let numberHeight: CGFloat = 16

    /// The circle's center is the last point. A late point shifts left so the photo stays on the chart.
    static func centerX(
        pointX: CGFloat,
        diameter: CGFloat,
        dayEnd: CGFloat,
        borderWidth: Double,
        selected: Bool
    ) -> CGFloat {
        let scale: CGFloat = selected ? 1.5 : 1
        let border = CGFloat(borderWidth)
        var center = pointX
        let visualRight = center + (diameter * scale) / 2 + (border * scale) / 2
        if visualRight > dayEnd {
            center -= visualRight - dayEnd
        }
        return center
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

private struct ScrubSurface: UIViewRepresentable {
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
        press.allowableMovement = 18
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
