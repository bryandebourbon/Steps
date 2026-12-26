import SwiftUI
import UIKit

private enum HabitRange: String, CaseIterable, Identifiable {
    case month = "Month"
    case twoMonths = "2 Months"
    case half = "6 Months"
    case year = "Year"

    var id: String { rawValue }

    var monthCount: Int {
        switch self {
        case .month: 1
        case .twoMonths: 2
        case .half: 6
        case .year: 12
        }
    }

    /// Days from the first of the oldest month in this range through today.
    var days: Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)),
              let start = calendar.date(byAdding: .month, value: 1 - monthCount, to: monthStart) else {
            return monthCount * 30
        }
        return (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1
    }
}

// Owned by TodayScreen, so dismissing the carousel leaves the data and artwork intact.
@MainActor @Observable
final class HabitsCache {
    let day = Calendar.current.startOfDay(for: Date())
    fileprivate var range = HabitRange.year {
        didSet { if range != oldValue { applyRange() } }
    }
    fileprivate var chartTop = 10_000
    fileprivate var positions: [Date: Int] = [:]
    fileprivate var history: [DaySteps] = []
    fileprivate var days: [DaySteps] = []
    fileprivate var byDate: [Date: DaySteps] = [:]
    fileprivate var refreshed = false
    fileprivate var holidays: Set<Date> = []
    fileprivate var holidayHits = 0

    private struct Artwork {
        let size: CGSize
        let scale: CGFloat
        let typeSize: DynamicTypeSize
        let locale: Locale
        let image: UIImage
    }
    @ObservationIgnored private var images: [HabitRange: Artwork] = [:]

    fileprivate func image(size: CGSize, scale: CGFloat, typeSize: DynamicTypeSize,
                           locale: Locale, draw: () -> UIImage?) -> UIImage? {
        if let hit = images[range], hit.size == size, hit.scale == scale,
           hit.typeSize == typeSize, hit.locale == locale { return hit.image }
        guard let result = draw() else { return nil }
        images[range] = Artwork(size: size, scale: scale, typeSize: typeSize, locale: locale, image: result)
        return result
    }

    private func applyRange() {
        days = Array(history.suffix(range.days))
        positions = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element.date, $0.offset) })
        let peak = days.map(\.steps).filter(StepGoal.possible).max() ?? 0
        chartTop = max(10_000, ((peak + 4_999) / 5_000) * 5_000)
        byDate = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
    }

    fileprivate func replace(_ values: [DaySteps], holidays dates: Set<Date>) {
        guard history != values || holidays != dates else { return }
        images.removeAll()
        history = values
        holidays = dates
        applyRange()
        let qualified = Set(values.filter { WalkingLedger.qualifies($0.steps) }.map(\.date))
        holidayHits = dates.filter { qualified.contains($0) || RewardStore.shared.qualified(on: $0) }.count
    }

    func update(date: Date, steps: Int) {
        let key = Calendar.current.startOfDay(for: date)
        guard let index = history.lastIndex(where: { $0.date == key }), steps > history[index].steps else { return }
        var next = history
        next[index].steps = steps
        replace(next, holidays: holidays)
    }
}

struct HabitsChart: View, Equatable {
    @Bindable var cache: HabitsCache
    let settled: Bool
    let scrubGate: StatsScrubGate
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var selected: Date? = Calendar.current.startOfDay(for: Date())
    @State private var loading = false
    @State private var showCalendar = UserDefaults.standard.bool(forKey: "steps.habits.showCalendar")

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cache === rhs.cache && lhs.settled == rhs.settled && lhs.scrubGate === rhs.scrubGate
    }

    private var range: HabitRange { cache.range }
    private var days: [DaySteps] { cache.days }
    private var holidays: Set<Date> { cache.holidays }
    private var holidayHits: Int { cache.holidayHits }
    private var byDate: [Date: DaySteps] { cache.byDate }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(RewardStore.shared.totals.days.formatted())
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text("days over 10,000")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(holidays.isEmpty ? "–/–" : "\(holidayHits)/\(holidays.count)")
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text("holidays")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(holidays.isEmpty ? "Holiday walks loading" : "\(holidayHits) of \(holidays.count) holidays over 10,000 steps")
            }
            selectedLabel
            if showCalendar {
                calendar
            } else {
                chart
                    .frame(height: 210)
            }
            Button {
                showCalendar.toggle()
                UserDefaults.standard.set(showCalendar, forKey: "steps.habits.showCalendar")
            } label: {
                Label(showCalendar ? "Bar chart" : "Calendar",
                      systemImage: showCalendar ? "chart.bar.fill" : "calendar")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .tint(.mint)
            .accessibilityLabel(showCalendar ? "Show bar chart" : "Show calendar")
            Picker("Range", selection: $cache.range) {
                ForEach(HabitRange.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Chart range")
            .onChange(of: range) { _, _ in
                selected = selectedDay?.date
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.spring(duration: 0.38, bounce: 0.08), value: showCalendar)
        .animation(.spring(duration: 0.38, bounce: 0.08), value: range)
        .task {
            guard cache.history.isEmpty else { return }
            cache.replace(RewardStore.shared.savedDailySteps(length: HabitRange.year.days), holidays: [])
        }
        .task(id: settled) {
            guard settled, !cache.refreshed else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await refresh()
        }
    }

    private var selectedDay: DaySteps? {
        selected.flatMap { byDate[$0] } ?? days.last
    }

    private var selectedLabel: some View {
        Group {
            if let day = selectedDay {
                Text("\(day.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))  \(day.steps.formatted()) steps")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            } else {
                Text(loading ? "Loading daily steps…" : "No daily steps yet")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var calendar: some View {
        let months = calendarMonths
        let columns = calendarColumns(months.count)
        let rows = stride(from: 0, to: months.count, by: columns).map { start in
            Array(months[start..<min(start + columns, months.count)])
        }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row, id: \.self) { month in
                        monthGrid(month)
                    }
                    if row.count < columns {
                        ForEach(0..<(columns - row.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Calendar of days over 10,000 steps")
    }

    private func calendarColumns(_ count: Int) -> Int {
        if range == .month { return 1 }
        if range == .twoMonths { return 2 }
        return min(max(count, 1), 3)
    }

    private var calendarMonths: [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let current = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) else { return [] }
        return (0..<range.monthCount).compactMap { offset in
            calendar.date(byAdding: .month, value: offset - (range.monthCount - 1), to: current)
        }
    }

    private var cellHeight: CGFloat {
        switch range {
        case .month: 22
        case .twoMonths: 18
        case .half: 14
        case .year: 12
        }
    }

    private func monthGrid(_ month: Date) -> some View {
        let calendar = Calendar.current
        let weekdaySymbols = calendar.veryShortWeekdaySymbols
        let firstWeekday = calendar.component(.weekday, from: month)
        let leading = (firstWeekday - calendar.firstWeekday + 7) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let weekRows = Int(ceil(Double(leading + dayCount) / 7.0))
        let showWeekdays = range == .month
        let compact = range == .half || range == .year
        let current = calendar.isDate(month, equalTo: Date(), toGranularity: .month)
        return VStack(alignment: .leading, spacing: 2) {
            Text(range == .month ? month.formatted(.dateTime.month(.wide)) : month.formatted(.dateTime.month(.abbreviated)))
                .font(.system(size: compact ? 11 : 13, weight: .bold))
                .foregroundStyle(current ? Color.red : .white)
            if showWeekdays {
                HStack(spacing: 1) {
                    ForEach(0..<7, id: \.self) { offset in
                        let index = (calendar.firstWeekday - 1 + offset) % 7
                        Text(weekdaySymbols[index])
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                ForEach(0..<weekRows, id: \.self) { row in
                    GridRow {
                        ForEach(0..<7, id: \.self) { column in
                            let slot = row * 7 + column
                            let dayNumber = slot - leading + 1
                            if dayNumber >= 1 && dayNumber <= dayCount,
                               let date = calendar.date(byAdding: .day, value: dayNumber - 1, to: month) {
                                daySquare(date, number: dayNumber, height: cellHeight)
                            } else {
                                Color.clear.frame(maxWidth: .infinity, minHeight: cellHeight, maxHeight: cellHeight)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func daySquare(_ date: Date, number: Int, height: CGFloat) -> some View {
        let day = byDate[date]
        let inRange = day != nil
        let steps = day?.steps ?? 0
        let hit = inRange && WalkingLedger.qualifies(steps)
        let chosen = selected == date
        let today = Calendar.current.isDateInToday(date)
        return Button {
            if inRange { selected = date }
        } label: {
            Text("\(number)")
                .font(.system(size: min(range == .half || range == .year ? 9 : 12, max(8, height - 2)), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(hit ? .black : today ? .white : .white.opacity(inRange ? 0.9 : 0.28))
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(
                    RoundedRectangle(cornerRadius: range == .half || range == .year ? 3 : 5, style: .continuous)
                        .fill(hit ? Color.mint : today ? Color.red : Color.clear)
                )
                .overlay {
                    if chosen && !today {
                        RoundedRectangle(cornerRadius: range == .half || range == .year ? 3 : 5, style: .continuous)
                            .stroke(Color.white, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .disabled(!inRange)
        .accessibilityLabel("\(date.formatted(.dateTime.month(.abbreviated).day())), \(steps.formatted()) steps\(hit ? ", over 10,000" : "")")
    }

    private var chart: some View {
        GeometryReader { geo in
            let size = geo.size
            let width = max(8, size.width - 28)
            let height = max(8, size.height - 22)
            if !days.isEmpty, size.width > 28, size.height > 22 {
                let image = cache.image(size: size, scale: displayScale, typeSize: typeSize, locale: locale) {
                    let renderer = ImageRenderer(content: artwork
                        .frame(width: size.width, height: size.height)
                        .environment(\.colorScheme, .dark)
                        .environment(\.dynamicTypeSize, typeSize)
                        .environment(\.locale, locale))
                    renderer.scale = displayScale
                    return renderer.uiImage
                }
                ZStack(alignment: .topLeading) {
                    if let image {
                        Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                    } else {
                        artwork
                    }
                    if let date = selected, let index = cache.positions[date] {
                        let rect = barRect(index, size: CGSize(width: width, height: height), top: chartTop)
                        RoundedRectangle(cornerRadius: min(range == .month ? 3 : 1.5, rect.width / 2))
                            .stroke(.white, lineWidth: 1.5)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                    StatsGraphScrubber(gate: scrubGate, count: days.count, width: width) { index in
                        guard days.indices.contains(index) else { return }
                        selected = days[index].date
                    }
                    .frame(width: width, height: height)
                }
                .accessibilityChildren {
                    HStack(spacing: 0) {
                        ForEach(days) { day in
                            Color.clear.accessibilityLabel("\(day.date.formatted(.dateTime.month(.abbreviated).day())), \(day.steps.formatted()) steps\(holidays.contains(day.date) ? ", holiday" : "")")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Daily steps for \(range.rawValue.lowercased())")
    }

    private var chartTop: Int { cache.chartTop }

    private func barRect(_ index: Int, size: CGSize, top: Int) -> CGRect {
        let pitch = (size.width + barSpacing) / CGFloat(days.count)
        let steps = days[index].steps
        let height = steps > 0 && StepGoal.possible(steps) ? max(3, size.height * min(1, CGFloat(steps) / CGFloat(top))) : 2
        return CGRect(x: CGFloat(index) * pitch, y: size.height - height, width: max(0.5, pitch - barSpacing), height: height)
    }

    private var artwork: some View {
        let top = chartTop
        let marks = Array(stride(from: 5_000, through: top, by: 5_000))
        return GeometryReader { geo in
            let axis: CGFloat = 22
            let yWidth: CGFloat = 28
            let plot = max(8, geo.size.height - axis)
            let plotWidth = max(8, geo.size.width - yWidth)
            VStack(spacing: 6) {
                HStack(alignment: .bottom, spacing: 4) {
                    ZStack(alignment: .bottom) {
                        bars(top: top)
                        ForEach(marks, id: \.self) { mark in
                            let y = plot * (1 - CGFloat(mark) / CGFloat(top))
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: plotWidth, y: y))
                            }
                            .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4]))
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(width: plotWidth, height: plot)
                    yAxis(marks: marks, top: top, height: plot)
                        .frame(width: yWidth - 4, height: plot)
                }
                xAxis(width: plotWidth)
                    .frame(width: plotWidth, height: axis - 6, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Daily steps for \(range.rawValue.lowercased())")
    }

    // Draw the year in one layer while preserving per-day VoiceOver labels.
    private func bars(top: Int) -> some View {
        let spacing = barSpacing
        let radius: CGFloat = range == .month ? 3 : 1.5
        let values = days
        let special = holidays
        return Canvas { context, size in
            guard !values.isEmpty else { return }
            let pitch = (size.width + spacing) / CGFloat(values.count)
            let width = max(0.5, pitch - spacing)
            for (index, day) in values.enumerated() {
                let steps = StepGoal.possible(day.steps) ? day.steps : 0
                let height = steps > 0 ? max(3, size.height * min(1, CGFloat(steps) / CGFloat(top))) : 2
                let rect = CGRect(x: CGFloat(index) * pitch, y: size.height - height, width: width, height: height)
                let bar = Path(roundedRect: rect, cornerRadius: min(radius, width / 2))
                let color: Color = special.contains(day.date) ? .yellow : steps > 10_000 ? .mint : .mint.opacity(steps > 0 ? 0.38 : 0.16)
                context.fill(bar, with: .color(color))
            }
        }
    }

    private var barSpacing: CGFloat {
        switch range {
        case .month: 2
        case .twoMonths: 1
        case .half: 0.6
        case .year: 0.4
        }
    }

    private func yAxis(marks: [Int], top: Int, height: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            ForEach(marks, id: \.self) { mark in
                Text(StepGoal.axisMark(mark))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .fixedSize()
                    .offset(y: height * (1 - CGFloat(mark) / CGFloat(top)) - 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
    }

    private func xAxis(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(axisMarks, id: \.self) { date in
                Text(axisLabel(date))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .alignmentGuide(.leading) { guide in
                        let index = cache.positions[date] ?? 0
                        let center = (CGFloat(index) + 0.5) / CGFloat(max(days.count, 1)) * width
                        if date == days.first?.date { return 0 }
                        if date == days.last?.date { return guide.width - width }
                        return guide.width / 2 - center
                    }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private var axisMarks: [Date] {
        guard let first = days.first?.date, let last = days.last?.date else { return [] }
        if range == .month {
            let mid = days[days.count / 2].date
            return [first, mid, last]
        }
        var marks = [first]
        let calendar = Calendar.current
        let gap = max(8, days.count / 10)
        for (index, day) in days.enumerated() where calendar.component(.day, from: day.date) == 1 {
            if index >= gap && index <= days.count - gap {
                marks.append(day.date)
            }
        }
        if marks.last != last { marks.append(last) }
        return marks
    }

    private func axisLabel(_ date: Date) -> String {
        if range == .month { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.month(.abbreviated))
    }


    private func refresh() async {
        loading = true
        defer { loading = false }
        let fresh = await RewardStore.shared.loadDailySteps(length: HabitRange.year.days)
        guard !Task.isCancelled else { return }
        let region = await HolidayCalendar.region()
        guard !Task.isCancelled else { return }
        let calendar = Calendar.current
        let year = calendar.component(.year, from: Date())
        let dates = Set(HolidayCalendar.holidays(in: year, region: region).map { calendar.startOfDay(for: $0) })
        let merged = fresh.map { day in
            DaySteps(date: day.date, steps: max(day.steps, cache.byDate[day.date]?.steps ?? 0))
        }
        cache.replace(merged, holidays: dates)
        cache.refreshed = true
    }
}
