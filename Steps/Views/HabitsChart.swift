import SwiftUI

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

struct HabitsChart: View {
    @State private var range = HabitRange.year
    @State private var days: [DaySteps] = RewardStore.shared.savedDailySteps(length: HabitRange.year.days)
    @State private var selected: Date? = Calendar.current.startOfDay(for: Date())
    @State private var loading = false
    @State private var holidays: [Date] = []
    @State private var holidayHits = 0
    @State private var showCalendar = UserDefaults.standard.bool(forKey: "steps.habits.showCalendar")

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
            Picker("Range", selection: $range) {
                ForEach(HabitRange.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Chart range")
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.spring(duration: 0.38, bounce: 0.08), value: showCalendar)
        .animation(.spring(duration: 0.38, bounce: 0.08), value: range)
        .task(id: range) { await reload() }
        .task { await loadHolidays() }
    }

    private var selectedDay: DaySteps? {
        let day = selected ?? days.last?.date
        return days.first { Calendar.current.isDate($0.date, inSameDayAs: day ?? .distantPast) } ?? days.last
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
        let inRange = days.contains { Calendar.current.isDate($0.date, inSameDayAs: date) }
        let steps = days.first { Calendar.current.isDate($0.date, inSameDayAs: date) }?.steps ?? 0
        let hit = inRange && WalkingLedger.qualifies(steps)
        let chosen = selectedDay.map { Calendar.current.isDate($0.date, inSameDayAs: date) } ?? false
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
        let peak = days.map(\.steps).filter(StepGoal.possible).max() ?? 0
        let top = max(10_000, ((peak + 4_999) / 5_000) * 5_000)
        let marks = Array(stride(from: 5_000, through: top, by: 5_000))
        return GeometryReader { geo in
            let axis: CGFloat = 22
            let yWidth: CGFloat = 28
            let plot = max(8, geo.size.height - axis)
            let plotWidth = max(8, geo.size.width - yWidth)
            VStack(spacing: 6) {
                HStack(alignment: .bottom, spacing: 4) {
                    ZStack(alignment: .bottom) {
                        HStack(alignment: .bottom, spacing: barSpacing) {
                            ForEach(days) { day in
                                let walked = StepGoal.possible(day.steps) ? day.steps : 0
                                let fraction = min(1, max(0, CGFloat(walked) / CGFloat(top)))
                                let chosen = selectedDay.map { Calendar.current.isDate($0.date, inSameDayAs: day.date) } ?? false
                                let holiday = holidays.contains { Calendar.current.isDate($0, inSameDayAs: day.date) }
                                RoundedRectangle(cornerRadius: range == .month ? 3 : 1.5, style: .continuous)
                                    .fill(holiday ? Color.yellow : walked > 10_000 ? Color.mint : Color.mint.opacity(walked > 0 ? 0.38 : 0.16))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: walked > 0 ? max(3, plot * fraction) : 2)
                                    .overlay {
                                        if chosen {
                                            RoundedRectangle(cornerRadius: range == .month ? 3 : 1.5, style: .continuous)
                                                .stroke(Color.white, lineWidth: 1.5)
                                        }
                                    }
                                    .accessibilityLabel("\(day.date.formatted(.dateTime.month(.abbreviated).day())), \(walked.formatted()) steps\(holiday ? ", holiday" : "")")
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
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
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in pick(at: value.location.x, width: plotWidth) }
                            .onEnded { value in pick(at: value.location.x, width: plotWidth) }
                    )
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
                        let index = days.firstIndex { Calendar.current.isDate($0.date, inSameDayAs: date) } ?? 0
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

    private func pick(at x: CGFloat, width: CGFloat) {
        guard !days.isEmpty, width > 0 else { return }
        let index = min(max(Int((x / width) * CGFloat(days.count)), 0), days.count - 1)
        selected = days[index].date
    }

    private func reload() async {
        loading = true
        days = RewardStore.shared.savedDailySteps(length: range.days)
        if let selected, days.contains(where: { Calendar.current.isDate($0.date, inSameDayAs: selected) }) {
            // Keep the day the user already picked when it still sits in this range.
        } else {
            selected = days.last?.date
        }
        days = await RewardStore.shared.loadDailySteps(length: range.days)
        loading = false
    }

    private func loadHolidays() async {
        let region = await HolidayCalendar.region()
        let year = Calendar.current.component(.year, from: Date())
        holidays = HolidayCalendar.holidays(in: year, region: region)
        let elapsed = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        let yearDays = await RewardStore.shared.loadDailySteps(length: elapsed)
        holidayHits = holidays.filter { holiday in
            if RewardStore.shared.qualified(on: holiday) { return true }
            return yearDays.contains {
                Calendar.current.isDate($0.date, inSameDayAs: holiday) && WalkingLedger.qualifies($0.steps)
            }
        }.count
    }
}
