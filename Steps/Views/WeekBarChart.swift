import SwiftUI

struct FriendWeekMark: Identifiable {
    var id: String
    var name: String
    var colorIndex: Int
    var days: [DaySteps]
}

struct WeekBarChart: View {
    var days: [DaySteps]
    var chartHeight: CGFloat = 180
    var selected: Date
    var friends: [FriendWeekMark] = []
    var rewards: Binding<RewardSelection?>?
    var onSpendCoin: (CGRect) -> Void = { _ in }
    @AppStorage("steps.week.showGraph") private var showGraph = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onEditGroup: (String) -> Void
    var onAddFriend: () -> Void
    var onSelect: (Date) -> Void

    /// Nil stays on the latest week. Older weeks sit to its left.
    @State private var page: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                GroupSelector(onEdit: onEditGroup)
                if rewards != nil {
                    SelectorPill(title: showGraph ? title : "Your stats") {
                        Picker("View", selection: $showGraph) {
                            Text("Your stats").tag(false)
                            Text(title).tag(true)
                        }
                        .pickerStyle(.inline)
                    }
                    .accessibilityHint("Choose your stats or the weekly chart")
                    .layoutPriority(1)
                } else {
                    titleText.lineLimit(1).minimumScaleFactor(0.7)
                        .font(.headline)
                }
                Spacer(minLength: 0)
                AddGroupOrFriendMenu(onEditGroup: onEditGroup, onAddFriend: onAddFriend)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let rewards, !showGraph {
                RewardCards(selection: rewards, onSpendCoin: onSpendCoin)
                    .frame(height: chartHeight)
            } else {
                accessibleWeek
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showGraph)
        .onChange(of: weeks.count) { _, count in
            if let page, page >= count { self.page = max(count - 1, 0) }
        }
        .onChange(of: selected) { _, date in
            reveal(date)
        }
        .onAppear { reveal(selected) }
    }

    private var accessibleWeek: some View {
        weekPages
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .accessibilityAction(named: "Previous week") { shift(-1) }
            .accessibilityAction(named: "Next week") { shift(1) }
    }

    /// “This week” plus the selected weekday in the same blue as the bar border.
    private var titleText: Text {
        let base = Text(title).foregroundStyle(.white)
        guard let selectedWeekday else { return base }
        let blue = Color(red: 0.35, green: 0.72, blue: 1)
        return base + Text(" \(selectedWeekday)").foregroundStyle(blue)
    }

    private var selectedWeekday: String? {
        let slice = weeks.indices.contains(resolvedPage) ? weeks[resolvedPage] : []
        guard slice.contains(where: { Calendar.current.isDate($0.date, inSameDayAs: selected) }) else { return nil }
        return selected.formatted(.dateTime.weekday(.wide))
    }

    private var weekPages: some View {
        GeometryReader { geo in
            let width = geo.size.width
            HStack(spacing: 0) {
                ForEach(weeks.indices, id: \.self) { index in
                    weekPage(weeks[index], width: width)
                        .frame(width: width, height: geo.size.height)
                        .clipped()
                }
            }
            .offset(x: -CGFloat(resolvedPage) * width)
            .animation(pageAnimation, value: resolvedPage)
            .frame(width: width, height: geo.size.height, alignment: .leading)
            .clipped()
        }
        .frame(height: chartHeight, alignment: .top)
        .clipped()
        .padding(.horizontal, 8)
    }

    private var pageAnimation: Animation {
        .spring(response: 0.38, dampingFraction: 0.86)
    }

    /// Oldest week first, so it sits to the left of this week.
    private var weeks: [[DaySteps]] {
        let sorted = days.sorted { $0.date < $1.date }
        let full = sorted.count - (sorted.count % 7)
        guard full >= 7 else { return [sorted] }
        let recent = Array(sorted.suffix(full))
        return stride(from: 0, to: recent.count, by: 7).map { start in
            Array(recent[start..<(start + 7)])
        }
    }

    private var resolvedPage: Int {
        let last = max(weeks.count - 1, 0)
        guard let page else { return last }
        return min(max(page, 0), last)
    }

    private var title: String { title(for: resolvedPage) }

    private func title(for index: Int) -> String {
        guard weeks.indices.contains(index) else { return "This week" }
        if index == weeks.count - 1 { return "This week" }
        let slice = weeks[index]
        guard let first = slice.first?.date, let last = slice.last?.date else { return "This week" }
        return "\(dayMark(first))-\(dayMark(last))"
    }

    private func dayMark(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day], from: date)
        return String(format: "%02d/%02d", parts.month ?? 0, parts.day ?? 0)
    }

    private func weekPage(_ pageDays: [DaySteps], width: CGFloat) -> some View {
        GeometryReader { geo in
            let labelHeight: CGFloat = 22
            let maxBarHeight = max(8, geo.size.height - labelHeight)
            let counts = pageDays.flatMap { shares(for: $0).map(\.steps) }
            let scale = StepChartScale(counts).ceiling

            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(pageDays) { day in
                        let walked = StepGoal.possible(day.steps) ? day.steps : 0
                        let hasSteps = walked > 0
                        let fraction = min(1, max(0, Double(walked) / scale))
                        let barHeight: CGFloat = hasSteps ? max(4, maxBarHeight * CGFloat(fraction)) : 2.5
                        let isSelected = Calendar.current.isDate(day.date, inSameDayAs: selected)
                        VStack(spacing: 2) {
                            Spacer(minLength: 0)
                            CrossedShareBar(people: shares(for: day), cornerRadius: 5)
                                .frame(height: barHeight)
                                .overlay {
                                    if isSelected {
                                        GlowingBarBorder(cornerRadius: 5)
                                    }
                                }
                                .padding(.horizontal, 3)
                            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(isSelected ? Color(red: 0.35, green: 0.72, blue: 1) : Color.white.opacity(0.72))
                                .frame(height: labelHeight - 2, alignment: .bottom)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 8)
                .padding(.trailing, 18)

                Path { path in
                    path.move(to: CGPoint(x: 8, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width - 4, y: 0))
                }
                .stroke(
                    Color.white.opacity(0.28),
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4])
                )
                Text(StepGoal.axisMark(Int(scale)))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.95), radius: 2, y: 0)
                    .fixedSize()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.trailing, 2)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > 36, abs(dx) > abs(dy) {
                            shift(dx > 0 ? -1 : 1)
                            return
                        }
                        guard hypot(dx, dy) < 16, !pageDays.isEmpty else { return }
                        let inset: CGFloat = 8
                        let usable = max(1, width - inset * 2 - (18))
                        let x = value.startLocation.x - inset
                        let index = min(max(Int((x / usable) * CGFloat(pageDays.count)), 0), pageDays.count - 1)
                        onSelect(Calendar.current.startOfDay(for: pageDays[index].date))
                    }
            )
        }
    }

    private func shift(_ direction: Int) {
        let next = resolvedPage + direction
        guard weeks.indices.contains(next) else { return }
        page = next
    }

    private func reveal(_ date: Date) {
        let calendar = Calendar.current
        guard let index = weeks.firstIndex(where: { slice in
            slice.contains { calendar.isDate($0.date, inSameDayAs: date) }
        }) else { return }
        guard resolvedPage != index else { return }
        page = index
    }

    /// You at the bottom, then friends. Each color's slice is that person's share of the day's total.
    private func shares(for day: DaySteps) -> [(steps: Int, color: Color)] {
        var people: [(steps: Int, color: Color)] = []
        if day.steps > 0, StepGoal.possible(day.steps) {
            people.append((day.steps, Palette.actual))
        }
        for friend in friends {
            guard let match = friend.days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: day.date) }),
                  match.steps > 0, StepGoal.possible(match.steps) else { continue }
            people.append((match.steps, Palette.friendColor(friend.colorIndex)))
        }
        return people
    }

    private var accessibilityText: String {
        let slice = weeks.indices.contains(resolvedPage) ? weeks[resolvedPage] : days
        let total = slice.reduce(0) { $0 + $1.steps }
        let day = selectedWeekday.map { ", \($0)" } ?? ""
        return "\(title)\(day), \(total.formatted()) steps"
    }
}

/// A soft blue halo around the selected day's bar.
private struct GlowingBarBorder: View {
    var cornerRadius: CGFloat

    var body: some View {
        let glow = Color(red: 0.35, green: 0.72, blue: 1)
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(glow.opacity(0.7), lineWidth: 5)
                .blur(radius: 7)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(glow, lineWidth: 2)
                .blur(radius: 2)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(glow, lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Two 50% fills, one at +5° and one at −5°, stacked so the colors mix across the bar.
private struct CrossedShareBar: View {
    var people: [(steps: Int, color: Color)]
    var cornerRadius: CGFloat

    private static let tilt = 5.0 * Double.pi / 180

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if people.contains(where: { $0.steps > 0 }) {
            shape.fill(Color.black)
                .overlay { shape.fill(shareGradient(tilt: Self.tilt)).opacity(0.5) }
                .overlay { shape.fill(shareGradient(tilt: -Self.tilt)).opacity(0.5) }
        } else {
            shape.fill(Color.white.opacity(0.16))
        }
    }

    private func shareGradient(tilt: Double) -> LinearGradient {
        let start = UnitPoint(x: 0.5 - 0.5 * sin(tilt), y: 1)
        let end = UnitPoint(x: 0.5 + 0.5 * sin(tilt), y: 0)
        let total = people.reduce(0) { $0 + $1.steps }
        guard total > 0 else {
            return LinearGradient(colors: [Color.white.opacity(0.16)], startPoint: start, endPoint: end)
        }
        var acc = 0.0
        var stops: [Gradient.Stop] = []
        for (index, band) in people.enumerated() {
            let from = acc / Double(total)
            acc += Double(band.steps)
            let to = acc / Double(total)
            if index == 0 {
                stops.append(.init(color: band.color, location: 0))
            }
            stops.append(.init(color: band.color, location: (from + to) / 2))
            if index == people.count - 1 {
                stops.append(.init(color: band.color, location: 1))
            }
        }
        return LinearGradient(stops: stops, startPoint: start, endPoint: end)
    }
}
