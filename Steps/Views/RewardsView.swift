import SwiftUI

enum TodaySummaryRow {
    static let font = Font.subheadline.weight(.semibold)
    static let height: CGFloat = 34
    static let iconWidth: CGFloat = 21

    static var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
    }

    struct WeatherLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon.frame(width: iconWidth)
                configuration.title
            }
        }
    }
}

enum RewardMetric: String, CaseIterable {
    case streak = "Streak", days = "Habits", coins = "Coins", awards = "Awards"

    var icon: String {
        switch self {
        case .streak: "flame.fill"
        case .days: "figure.walk"
        case .coins: "centsign.circle.fill"
        case .awards: "trophy.fill"
        }
    }

    var tint: Color {
        switch self {
        case .streak: .orange
        case .days: .mint
        case .coins: .yellow
        case .awards: .purple
        }
    }

    @MainActor var value: Int {
        let rewards = RewardStore.shared
        switch self {
        case .streak: return rewards.totals.streak
        case .days: return rewards.totals.days
        case .coins: return rewards.wallet.balance
        case .awards: return WalkingBadge.allCases.filter { $0.earned }.count
        }
    }

    var caption: String {
        switch self {
        case .streak: "Consecutive days over 10,000 steps"
        case .days: "Daily steps over the days you choose"
        case .coins: "Coins earned by source"
        case .awards: "Badges earned"
        }
    }

    @MainActor var bars: [RewardBar] {
        let rewards = RewardStore.shared
        let totals = rewards.totals
        switch self {
        case .streak, .days:
            return rewards.recentRewards().map {
                RewardBar($0.date.formatted(.dateTime.weekday(.abbreviated)),
                          self == .streak ? $0.streak : $0.days)
            }
        case .coins:
            let prior = totals.priorCoins + max(0, rewards.wallet.earned - totals.earned)
            var bars = [RewardBar("Steps", totals.base), RewardBar("Goals", totals.goals * 5),
                        RewardBar("Streaks", totals.bonus)]
            if prior > 0 { bars.append(RewardBar("Prior", prior)) }
            return bars
        case .awards: return []
        }
    }
}

struct RewardBar {
    let label: String
    let value: Int
    init(_ label: String, _ value: Int) {
        self.label = label
        self.value = value
    }
}

struct RewardSelection {
    let metric: RewardMetric
    let frame: CGRect
}

private struct RewardSurface: View {
    let tint: Color
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(.black)
            .overlay(shape.fill(LinearGradient(colors: [tint.opacity(0.15), .white.opacity(0.055)],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(tint.opacity(0.23), lineWidth: 1))
    }
}

struct RewardCards: View {
    @Binding var selection: RewardSelection?
    var onSpendCoin: (CGRect) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 7) {
            ForEach(RewardMetric.allCases, id: \.self) { metric in
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named("stepsScreen"))
                    card(metric, frame: frame)
                        .opacity(selection?.metric == metric ? 0 : 1)
                        .background {
                            if metric == .coins {
                                Color.clear.preference(key: CoinCardFrameKey.self, value: frame)
                            }
                        }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func card(_ metric: RewardMetric, frame: CGRect) -> some View {
        let face = Self.face(metric)
            .background(RewardSurface(tint: metric.tint, radius: 18))
            .contentShape(Rectangle())
        if metric == .coins {
            face
                .onTapGesture {
                    selection = RewardSelection(metric: metric, frame: frame)
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 18)
                        .onEnded { value in
                            let up = value.translation.height < -36
                            let vertical = abs(value.translation.height) > abs(value.translation.width)
                            if up && vertical { onSpendCoin(frame) }
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Coins, \(metric.value.formatted())")
                .accessibilityHint("Opens the coin stack. Swipe up to spend a coin for a step.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { selection = RewardSelection(metric: metric, frame: frame) }
                .accessibilityAction(named: "Spend a coin for a step") { onSpendCoin(frame) }
        } else {
            Button {
                selection = RewardSelection(metric: metric, frame: frame)
            } label: {
                face
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(metric.rawValue), \(metric.value.formatted())")
            .accessibilityHint(metric == .awards ? "Show badge collection" : metric == .streak ? "Show streak flame" : metric == .days ? "Show daily steps" : "Show chart")
        }
    }

    static func coinLabel(_ balance: Int) -> String {
        guard balance >= 1_000 else { return balance.formatted() }
        guard balance >= 1_000_000 else { return "\(balance / 1_000)k" }
        let tenths = balance / 100_000
        let amount = (Double(tenths) / 10).formatted(.number.precision(.fractionLength(0...1)))
        return amount + "M"
    }

    static func face(_ metric: RewardMetric) -> some View {
        let value = metric.value
        return VStack(spacing: 3) {
            Image(systemName: metric.icon)
                .font(.system(size: 21, weight: .semibold))
                .frame(height: 25)
                .foregroundStyle(metric.tint)
            Text(metric == .coins ? coinLabel(value) : value.formatted())
                .font(.system(size: 27, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.38)
                .frame(height: 35)
                .contentTransition(.numericText())
            Text(metric.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.76))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.55)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HabitsDrawerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct RewardOverlay: View {
    let selection: RewardSelection
    let friends: FriendStore
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var currentMetric: RewardMetric?
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var showRewards = false
    @State private var badge: WalkingBadge?
    @State private var shownCoins = 0
    @State private var coinReplay = 0
    @State private var coinPour: Task<Void, Never>?
    @State private var habitsDrawerHeight: CGFloat = 420
    @State private var streakPicked: Date?

    private var metric: RewardMetric { currentMetric ?? selection.metric }
    private var motion: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .spring(duration: 0.42, bounce: 0.1)
    }

    var body: some View {
        GeometryReader { geo in
            let source = selection.frame
            let layout = RewardOverlayLayout(available: geo.size, metric: expanded ? metric : selection.metric, drawerHeight: habitsDrawerHeight)
            let size = layout.cardSize
            let large = expanded || reduceMotion
            let bottomDrawer = metric == .days
            Color.black.opacity(expanded ? 0.72 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityHidden(true)
            RewardSurface(tint: (expanded ? metric : selection.metric).tint, radius: large ? 30 : 18)
                .overlay {
                    RewardCards.face(selection.metric)
                        .frame(width: source.width, height: source.height)
                        .opacity(expanded ? 0 : 1)
                        .accessibilityHidden(true)
                }
                .overlay {
                    detail
                        .id(metric)
                        .frame(width: size.width, alignment: .top)
                        .fixedSize(horizontal: false, vertical: bottomDrawer)
                        .background {
                            if bottomDrawer {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: HabitsDrawerHeightKey.self, value: proxy.size.height)
                                }
                            }
                        }
                        .frame(width: size.width, height: large ? size.height : source.height, alignment: .top)
                        .transition(.opacity)
                        .opacity(expanded ? 1 : 0)
                        .accessibilityHidden(!expanded)
                }
                .clipShape(RoundedRectangle(cornerRadius: large ? 30 : 18, style: .continuous))
                .frame(width: large ? size.width : source.width, height: large ? size.height : source.height)
                .contentShape(RoundedRectangle(cornerRadius: large ? 30 : 18, style: .continuous))
                .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { drag in
                    handleDrag(drag)
                })
                .accessibilityElement(children: .contain)
                .accessibilityActions {
                    if badge == nil, let previous = RewardCardNavigation.neighbor(of: metric, offset: -1) {
                        Button("Previous stats card") { showCard(previous) }
                    }
                    if badge == nil, let next = RewardCardNavigation.neighbor(of: metric, offset: 1) {
                        Button("Next stats card") { showCard(next) }
                    }
                }
                .position(x: large ? geo.size.width / 2 : source.midX,
                          y: large ? layout.cardCenterY : source.midY)
                .animation(motion, value: size.height)
                .opacity(reduceMotion && !expanded ? 0 : 1)

            bottomCloseButton
                .position(x: geo.size.width / 2, y: layout.closeCenterY)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
        .onAppear {
            withAnimation(motion) { expanded = true }
            if metric == .coins { pourCoins() }
        }
        .accessibilityAction(.escape) {
            if badge == nil { close() } else { selectBadge(nil) }
        }
        .sheet(isPresented: $showRewards) { RewardsView(friends: friends) }
        .onDisappear { coinPour?.cancel() }
        .onPreferenceChange(HabitsDrawerHeightKey.self) { height in
            guard metric == .days, height > 0 else { return }
            habitsDrawerHeight = height
        }
    }

    private var bottomCloseButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 18, weight: .bold))
                .frame(width: 52, height: 52)
                .background(.white.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel("Close stats")
    }

    private func handleDrag(_ drag: DragGesture.Value) {
        guard expanded, badge == nil else { return }
        switch RewardCardNavigation.intent(for: drag.translation) {
        case .page(let offset):
            let step = layoutDirection == .leftToRight ? offset : -offset
            guard let next = RewardCardNavigation.neighbor(of: metric, offset: step) else { return }
            showCard(next)
        case .close:
            // Leave vertical drags inside the badge grid for scrolling.
            if (metric != .awards && metric != .days && metric != .streak) || drag.startLocation.y < 104 { close() }
        case nil:
            break
        }
    }

    private func showCard(_ next: RewardMetric) {
        guard expanded, badge == nil, next != metric else { return }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.16 : 0.24)) {
            currentMetric = next
        }
        coinPour?.cancel()
        if next == .coins { pourCoins() }
    }

    private func selectBadge(_ value: WalkingBadge?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { badge = value }
    }

    private func close() {
        guard expanded else { return }
        withAnimation(motion, completionCriteria: .removed) {
            expanded = false
        } completion: {
            dismiss()
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if badge != nil {
                    Button { selectBadge(nil) } label: {
                        Label("Awards", systemImage: "chevron.left")
                            .font(.headline)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to awards")
                } else {
                    Label(metric.rawValue, systemImage: metric.icon)
                        .font(.title3.bold())
                        .foregroundStyle(metric.tint)
                }
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                        .foregroundStyle(.white, .white.opacity(0.15))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
            }
            if metric == .awards {
                ZStack {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(metric.value) of \(WalkingBadge.allCases.count) badges earned")
                            .font(.headline)
                        BadgeCollection(onSelect: selectBadge)
                    }
                    .opacity(badge == nil ? 1 : 0)
                    .accessibilityHidden(badge != nil)
                    .allowsHitTesting(badge == nil)
                    if let badge {
                        AwardViewer(badge: badge)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.84).combined(with: .opacity))
                    }
                }
            } else if metric == .coins {
                coinsDetail
            } else if metric == .streak {
                streakDetail
            } else if metric == .days {
                HabitsChart()
            } else {
                HStack(spacing: 12) {
                    Text(metric.value.formatted())
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                Text(metric.caption)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                chart
            }
        }
        .padding(20)
        .foregroundStyle(.white)
    }

    private var streakDetail: some View {
        let streak = metric.value
        let totals = RewardStore.shared.totals
        let history = RewardStore.shared.streakHistory()
        let status = streak == 0
            ? "Walk 10,000 steps to start a streak"
            : totals.countedToday ? "Today counts" : "Reach 10,000 to keep it going"
        let picked = history.first { day in
            streakPicked.map { Calendar.current.isDate(day.date, inSameDayAs: $0) } ?? false
        } ?? history.last
        return VStack(spacing: 8) {
            Text(streak.formatted())
                .font(.system(size: 48, weight: .bold, design: .rounded))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
            Text(status)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            StreakFlame(playing: expanded && streak > 0, streak: streak)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .saturation(streak > 0 ? 1 : 0)
                .opacity(streak > 0 ? 1 : 0.42)
                .accessibilityHidden(true)
            Text(picked.map { "\($0.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))  \($0.streak)-day streak" } ?? "Streak history")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
            StreakHistoryChart(days: history, selected: $streakPicked)
                .frame(height: 118)
            if totals.longest > 0 {
                Text("Best \(totals.longest.formatted())")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Streak \(streak.formatted()). \(status)")
    }

    private var coinsDetail: some View {
        VStack(spacing: 8) {
            Text(shownCoins.formatted())
                .font(.system(size: 48, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity)
            Text("Available to spend")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            CoinStackView(balance: metric.value, replayToken: coinReplay) {
                pourCoins()
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(metric.value.formatted()) coins")
                .accessibilityHint("Plays the coin pour again")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    coinReplay += 1
                    pourCoins()
                }
            Button { showRewards = true } label: {
                Label("Spend coins", systemImage: "bag.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .foregroundStyle(.black)
        }
    }

    private func pourCoins() {
        coinPour?.cancel()
        let target = metric.value
        if reduceMotion || target <= 0 {
            shownCoins = target
            return
        }
        shownCoins = 0
        coinPour = Task { @MainActor in
            let steps = min(max(target, 1), 32)
            let slice = 2.15 / Double(steps)
            try? await Task.sleep(nanoseconds: 280_000_000)
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: slice)) {
                    shownCoins = target * step / steps
                }
                try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
            }
            shownCoins = target
        }
    }

    private var chart: some View {
        let bars = metric.bars
        let peak = max(1, bars.map(\.value).max() ?? 0)
        return GeometryReader { geo in
            if bars.isEmpty {
                Text(RewardStore.shared.healthStatus)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(bars, id: \.label) { bar in
                        VStack(spacing: 6) {
                            Text(bar.value.formatted()).font(.caption.bold()).monospacedDigit()
                            RoundedRectangle(cornerRadius: 5)
                                .fill(metric.tint.gradient)
                                .frame(maxWidth: 46)
                                .frame(height: max(2, (geo.size.height - 54) * CGFloat(bar.value) / CGFloat(peak)))
                                .opacity(bar.value == 0 ? 0.25 : 1)
                            Text(bar.label).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(bar.label), \(bar.value.formatted())")
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

private final class RewardOverlayLayout {
    let cardSize: CGSize
    let cardCenterY: CGFloat
    let closeCenterY: CGFloat

    init(available: CGSize, metric: RewardMetric, drawerHeight: CGFloat) {
        let cardBottom = max(0, available.height - 76)
        let cap: CGFloat = switch metric {
        case .awards: 650
        case .coins: 640
        case .days: max(280, drawerHeight)
        case .streak: 700
        default: 380
        }
        let height = max(0, min(cardBottom - 12, cap))
        cardSize = CGSize(width: max(0, min(available.width - 32, 460)), height: height)
        cardCenterY = cardBottom - height / 2
        closeCenterY = available.height - 38
    }
}

private final class RewardCardNavigation {
    enum Intent {
        case page(Int)
        case close
    }

    static func intent(for translation: CGSize) -> Intent? {
        let horizontal = abs(translation.width)
        let vertical = abs(translation.height)
        if horizontal >= 48 && horizontal > vertical * 1.25 {
            return .page(translation.width < 0 ? 1 : -1)
        }
        if translation.height > 55 && vertical > horizontal * 1.25 {
            return .close
        }
        return nil
    }

    static func neighbor(of metric: RewardMetric, offset: Int) -> RewardMetric? {
        let cards = RewardMetric.allCases
        guard let index = cards.firstIndex(of: metric), cards.indices.contains(index + offset) else { return nil }
        return cards[index + offset]
    }
}

typealias WalkingBadge = WalkingLedger.Event

struct BadgeHistory: Hashable {
    let count: Int
    let firstDay: Int?
    let limited: Bool

    var dateLabel: String { limited ? "First recorded" : "First earned" }
    var dateText: String {
        guard let firstDay else { return "Date unavailable" }
        // Day keys are calendar ordinals, not instants. Format in UTC to avoid
        // shifting an award to yesterday when the device changes time zone.
        let utc = TimeZone(secondsFromGMT: 0)!
        let reference = Date(timeIntervalSinceReferenceDate: 0)
        let offset = firstDay - WalkingLedger.index(reference, zone: utc)
        let date = reference.addingTimeInterval(Double(offset) * 86_400)
        var format = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        format.timeZone = utc
        return date.formatted(format)
    }

    var description: String {
        guard count > 0 else { return "Locked" }
        let times = count == 1 ? "once" : "\(count.formatted()) times"
        return "Earned \(times). " + (firstDay == nil ? dateText : "\(dateLabel) \(dateText)")
    }
}

extension WalkingBadge {
    var title: String {
        switch self {
        case .early: "Early Riser"
        case .weekend: "Weekend Warrior"
        case .storm: "Storm Walker"
        case .cheer: "Cheerleader"
        case .back: "Back in Stride"
        case .double: "Double Duty"
        case .lunch: "Lunch Break"
        case .night: "Night Owl"
        case .photoFinish: "Photo Finish"
        case .together: "Better Together"
        case .walkingBuddies: "Walking Buddies"
        case .response: "Perfect Response"
        case .personalBest: "Personal Best"
        case .comebackKid: "The Comeback Kid"
        case .week: "On Fire"
        case .month: "Trailblazer"
        case .century: "Centurion"
        case .firstCoin: "First Coin"
        case .nestEgg: "Nest Egg"
        case .spender: "Big Spender"
        }
    }

    var artwork: (symbol: String, top: Color, bottom: Color, ink: Color, sides: Int) {
        switch self {
        case .early: ("sunrise.fill", .yellow, .pink, .white, 16)
        case .weekend: ("figure.hiking", .mint, .teal, .indigo, 6)
        case .storm: ("cloud.rain.fill", .cyan, .indigo, .white, 8)
        case .cheer: ("heart.fill", .pink, .purple, .white, 12)
        case .back: ("arrow.uturn.up.circle.fill", .green, .teal, .white, 10)
        case .double: ("shoe.2.fill", .yellow, .orange, .brown, 7)
        case .lunch: ("fork.knife", .yellow, .green, .black, 8)
        case .night: ("moon.stars.fill", .indigo, .purple, .yellow, 12)
        case .photoFinish: ("flag.checkered", .orange, .pink, .white, 6)
        case .together: ("person.3.fill", .teal, .blue, .white, 10)
        case .walkingBuddies: ("person.2.fill", .mint, .green, .black, 12)
        case .response: ("bolt.fill", .purple, .pink, .yellow, 14)
        case .personalBest: ("medal.fill", .yellow, .orange, .indigo, 16)
        case .comebackKid: ("arrow.up.forward", .cyan, .green, .indigo, 7)
        case .week: ("flame.fill", .orange, .red, .yellow, 14)
        case .month: ("mountain.2.fill", .blue, .purple, .white, 6)
        case .century: ("crown.fill", .purple, .indigo, .yellow, 10)
        case .firstCoin: ("dollarsign.circle.fill", .yellow, .orange, .white, 12)
        case .nestEgg: ("lock.fill", .mint, .teal, .white, 8)
        case .spender: ("bag.fill", .yellow, .orange, .brown, 8)
        }
    }

    var rule: String {
        switch self {
        case .early: "Walk 2,000 steps between 5 and 8 AM in one day."
        case .weekend: "Go over 10,000 steps on both Saturday and Sunday of the same weekend."
        case .storm: "Go over 10,000 steps on a day with 6 rainy hours, including 2,000 steps during rain. Indoor steps count."
        case .cheer: "Send a friend congratulations for reaching 10,000 steps."
        case .back: "Go over 10,000 steps again after a break of at least one day."
        case .double: "Walk at least 20,000 steps in a single day."
        case .lunch: "Walk 3,000 steps between noon and 2 PM in one day."
        case .night: "Walk 2,000 steps between 9 PM and midnight."
        case .photoFinish: "Reach 10,000 steps in the last 15 minutes of the day."
        case .together: "Reach 10,000 steps on the same day as every friend in one of your groups."
        case .walkingBuddies: "In Friends, record a Buddy Walk on both iPhones. Compare at the end to earn a medal when most of both walks line up."
        case .response: "Receive a nudge, then reach 10,000 steps later that day."
        case .personalBest: "Beat your highest daily step count since joining Steps."
        case .comebackKid: "Have fewer than 2,000 steps at 5 PM and finish the day above 10,000."
        case .week: "Go over 10,000 steps for 7 days in a row."
        case .month: "Go over 10,000 steps for 30 days in a row."
        case .century: "Go over 10,000 steps for 100 days in a row."
        case .firstCoin: "Spend a coin."
        case .nestEgg: "Earn 100 coins and spend fewer than 10."
        case .spender: "Spend more than 100 coins."
        }
    }

    @MainActor var history: BadgeHistory {
        let days = RewardStore.shared.totals.badgeDays[self] ?? []
        let legacy = self == .cheer && days.isEmpty && FriendStore.shared.hasSentCongrats
        return BadgeHistory(count: legacy ? 1 : days.count, firstDay: days.min(),
                            limited: [.cheer, .response, .together, .storm].contains(self))
    }

    @MainActor var earned: Bool { history.count > 0 }
}

struct BadgeSeal: Shape {
    let sides: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width, rect.height) / 2
        for i in 0..<(2 * sides) {
            let angle = CGFloat(i) * .pi / CGFloat(sides) - .pi / 2
            let r = radius * (i.isMultiple(of: 2) ? 1 : 0.88)
            let point = CGPoint(x: rect.midX + r * cos(angle), y: rect.midY + r * sin(angle))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

private struct BadgeCollection: View {
    let onSelect: (WalkingBadge) -> Void
    private let columns = [GridItem(.adaptive(minimum: 78), spacing: 6)]

    var body: some View {
        VStack(spacing: 10) {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(WalkingBadge.allCases, id: \.self) { badge in
                        let history = badge.history
                        Button { onSelect(badge) } label: {
                            VStack(spacing: 5) {
                                sticker(badge)
                                    .saturation(badge.earned ? 1 : 0.1)
                                    .opacity(badge.earned ? 1 : 0.39)
                                    .overlay(alignment: .bottomTrailing) {
                                        if history.count > 1 {
                                            Text("×" + history.count.formatted())
                                                .font(.system(size: 13, weight: .heavy, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(.black)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.white, in: Capsule())
                                                .overlay(Capsule().stroke(.black, lineWidth: 1.5))
                                                .accessibilityHidden(true)
                                        }
                                    }
                                Text(badge.title)
                                    .font(.caption.weight(.semibold))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2, reservesSpace: true)
                                    .foregroundStyle(.white.opacity(badge.earned ? 1 : 0.7))
                            }
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(badge.title)
                        .accessibilityValue(history.description)
                        .accessibilityHint(badge.rule)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Text("Tap a badge to view it in 3D")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .task { await RewardStore.shared.checkWalkingEvents() }
    }

    private func sticker(_ badge: WalkingBadge) -> some View {
        let art = badge.artwork
        let shape = BadgeSeal(sides: art.sides)
        return ZStack {
            shape.fill(LinearGradient(colors: [art.top, art.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.stroke(.white, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
            Circle().stroke(.white.opacity(0.48), lineWidth: 1).padding(9)
            Image(systemName: art.symbol)
                .font(.system(size: 28, weight: .bold))
                .minimumScaleFactor(0.65)
                .frame(maxWidth: 45)
                .foregroundStyle(art.ink)
                .shadow(color: .black.opacity(0.22), radius: 1, y: 2)
            Image(systemName: "sparkle").font(.caption2.bold()).offset(x: 17, y: -17)
        }
        .frame(width: 68, height: 68)
        .shadow(color: art.bottom.opacity(0.28), radius: 5, y: 3)
        .padding(3)
    }
}

private struct RewardsView: View {
    let friends: FriendStore
    private let rewards = RewardStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var choice: WalkStyle?
    @State private var recipient: FriendCurve?
    @State private var sending = false
    @State private var result = ""

    var body: some View {
        let stats = rewards.totals
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "flame.fill").foregroundStyle(.orange)
                        Text("\(stats.streak)-day streak").font(.title2.bold())
                        Spacer()
                        Text("Best \(stats.longest)").foregroundStyle(.secondary)
                    }
                    Text(stats.countedToday ? "Today counts. You’ve exceeded 10,000 steps on \(stats.days.formatted()) days." :
                            "Reach 10,001 steps today to \(stats.streak == 0 ? "start" : "extend") your streak.")
                    ForEach(WalkingLedger.milestones.keys.sorted(), id: \.self) { level in
                        HStack {
                            Text("\(level) days").frame(width: 78, alignment: .leading)
                            ProgressView(value: Double(min(level, stats.streak)), total: Double(level)).tint(.orange)
                            Text("+\(WalkingLedger.milestones[level] ?? 0)").foregroundStyle(.yellow).monospacedDigit()
                        }
                    }
                } footer: {
                    Text("Only days above 10,000 steps count toward your streak and lifetime days. Each milestone pays once per streak. Missing a day resets the streak. Your walking days and coins stay.")
                }
                Section {
                    ForEach(WalkingLedger.milestones.keys.sorted(), id: \.self) { level in
                        LabeledContent {
                            Text(stats.awardsByMilestone[level, default: 0].formatted()).monospacedDigit()
                        } label: {
                            Label("\(level)-day streak", systemImage: "trophy.fill")
                                .foregroundStyle(stats.awardsByMilestone[level] == nil ? Color.secondary : .purple)
                        }
                    }
                } header: {
                    Text("Streak milestones · \(stats.awards.formatted())")
                } footer: {
                    Text("Each streak earns one award at 7, 30 and 100 days. A new streak can earn them again.")
                }
                Section("Your coins") {
                    LabeledContent("Every 1,000 steps", value: "+\(stats.base.formatted())")
                    LabeledContent("\(stats.goals.formatted()) goals × 5", value: "+\((stats.goals * 5).formatted())")
                    LabeledContent("Streak bonuses", value: "+\(stats.bonus.formatted())")
                    if stats.priorCoins > 0 || rewards.wallet.earned > stats.earned {
                        LabeledContent("Previously earned", value: (stats.priorCoins + max(0, rewards.wallet.earned - stats.earned)).formatted())
                    }
                    LabeledContent("Spent", value: (rewards.wallet.earned - rewards.wallet.balance).formatted())
                    LabeledContent("Available", value: rewards.wallet.balance.formatted()).bold().foregroundStyle(.yellow)
                }
                if !friends.friends.isEmpty { friendSection }
                Section {
                    ForEach(WalkStyle.allCases) { style in
                        let owned = rewards.wallet.owned.contains(style)
                        let active = rewards.equipped.contains(style)
                        Button {
                            if owned { rewards.select(style) } else { choice = style }
                        } label: {
                            HStack {
                                Image(systemName: style == .halo ? "circle.circle" : style == .tide ? "chart.xyaxis.line" : "sparkles")
                                    .foregroundStyle(style == .halo ? Color.yellow : style == .tide ? .mint : .cyan)
                                    .frame(width: 25)
                                Text(style.title).foregroundStyle(.primary)
                                Spacer()
                                Text(owned ? (active ? "On ✓" : "Use") : "\(style.cost) coins")
                                    .font(.subheadline.bold()).foregroundStyle(owned ? Color.mint : .yellow)
                            }
                        }
                        .disabled(!owned && (rewards.syncing || rewards.wallet.balance < style.cost))
                    }
                } header: { Text("Spend coins") } footer: {
                    Text("Unlock once, then tap to switch on or off. The frame appears on your chart photo. Aurora changes the 10,000-step celebration.")
                }
                Section("History & sync") {
                    if let start = rewards.countingFrom {
                        LabeledContent("Counting since", value: start.formatted(date: .abbreviated, time: .omitted))
                    }
                    Text(rewards.healthStatus)
                    Button(rewards.importing ? "Reading Apple Health…" : "Refresh Apple Health history") {
                        Task { await rewards.refresh(force: true) }
                    }.disabled(rewards.importing)
                    Button(rewards.cloudStatus) { rewards.sync() }.disabled(rewards.syncing)
                    Text("Walking days and streaks start on the day your Steps profile was created. Historical goal bonuses use the goal in effect when each day was first imported. Your daily credits stay on this device.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .onAppear { rewards.sync() }
            .navigationTitle("Walking rewards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Unlock \(choice?.title ?? "")?", isPresented: Binding(
                get: { choice != nil }, set: { if !$0 { choice = nil } }
            ), titleVisibility: .visible, presenting: choice) { style in
                Button("Spend \(style.cost) coins") { rewards.select(style) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Send to \(recipient?.name ?? "")?", isPresented: Binding(
                get: { recipient != nil }, set: { if !$0 { recipient = nil } }
            ), titleVisibility: .visible, presenting: recipient) { friend in
                if let reaction = friends.availableReaction(to: friend.id) {
                    let done = friends.sentBadges(to: friend.id).includes(reaction)
                    Button(done ? reaction.sentLabel : reaction.actionLabel) {
                        sending = true
                        Task {
                            let ok = await friends.send(reaction, to: friend.id)
                            let name = reaction == .nudge ? "Nudge" : "Congrats"
                            result = ok || friends.sentBadges(to: friend.id).includes(reaction) ? "\(name) sent to \(friend.name)" : "Couldn’t send. Check today’s steps and try again."
                            sending = false
                        }
                    }.disabled(done)
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
    }

    private var friendSection: some View {
        Section {
            ForEach(friends.friends) { friend in
                let streak = friends.sharedStreaks[friend.id] ?? 0
                let reaction = friends.availableReaction(to: friend.id)
                let done = reaction.map { friends.sentBadges(to: friend.id).includes($0) } ?? false
                Button { recipient = friend } label: {
                    HStack {
                        FaceAvatar(image: friends.memberPhotos[friend.id], name: friend.name, size: 34)
                        VStack(alignment: .leading) {
                            Text(friend.name).foregroundStyle(.white)
                            Text(streak == 0 ? "No shared streak yet" : "\(streak)+ consecutive days" + (WalkingLedger.milestones[streak] == nil ? "" : " 🎉"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(done ? "Sent ✓" : reaction.map { $0 == .nudge ? "Nudge" : "Congrats" } ?? "Waiting").font(.subheadline.bold())
                    }
                }.disabled(sending || reaction == nil || done)
            }
            if !result.isEmpty { Text(result).font(.footnote) }
        } header: { Text("Walks with friends") } footer: {
            Text("Send each friend one Nudge below 10,000 steps and one Congrats when they reach 10,000. Both reset at their local midnight. Waiting means today’s steps haven’t synced yet. Streaks show consecutive days above 10,000 steps we can verify from shared steps. Your friends may have longer streaks.")
        }
    }
}

private struct StreakHistoryChart: View {
    let days: [WalkingLedger.Progress]
    @Binding var selected: Date?

    var body: some View {
        let peak = days.map(\.streak).max() ?? 0
        let top = max(peak, 1)
        let marks = yMarks(top: top)
        return GeometryReader { geo in
            let axis: CGFloat = 18
            let yWidth: CGFloat = 22
            let plot = max(8, geo.size.height - axis)
            let plotWidth = max(8, geo.size.width - yWidth)
            VStack(spacing: 4) {
                HStack(alignment: .bottom, spacing: 4) {
                    ZStack(alignment: .bottom) {
                        HStack(alignment: .bottom, spacing: 0.5) {
                            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                                let fraction = CGFloat(day.streak) / CGFloat(top)
                                let chosenDate = selected ?? days.last?.date
                                let chosen = chosenDate.map { Calendar.current.isDate(day.date, inSameDayAs: $0) } ?? false
                                RoundedRectangle(cornerRadius: 1, style: .continuous)
                                    .fill(day.streak > 0 ? Color.orange : Color.orange.opacity(0.16))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: day.streak > 0 ? max(3, plot * fraction) : 2)
                                    .overlay {
                                        if chosen {
                                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                                .stroke(Color.white, lineWidth: 1.5)
                                        }
                                    }
                                    .accessibilityLabel("\(day.date.formatted(.dateTime.month(.abbreviated).day())), \(day.streak)-day streak")
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        ForEach(marks, id: \.self) { mark in
                            let y = plot * (1 - CGFloat(mark) / CGFloat(top))
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: plotWidth, y: y))
                            }
                            .stroke(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4]))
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
                    .frame(width: plotWidth, height: axis - 4, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Streak count for each day over the last 3 months")
    }

    private func pick(at x: CGFloat, width: CGFloat) {
        guard !days.isEmpty, width > 0 else { return }
        let index = min(max(Int((x / width) * CGFloat(days.count)), 0), days.count - 1)
        selected = days[index].date
    }

    private func yMarks(top: Int) -> [Int] {
        if top <= 4 { return Array(1...top) }
        let step = top <= 12 ? 3 : top <= 30 ? 5 : top <= 60 ? 10 : 20
        var marks = Array(stride(from: step, through: top, by: step))
        if marks.last != top { marks.append(top) }
        return marks
    }

    private func yAxis(marks: [Int], top: Int, height: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            ForEach(marks, id: \.self) { mark in
                Text(mark.formatted())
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
                        if Calendar.current.isDate(date, inSameDayAs: days.first?.date ?? .distantPast) { return 0 }
                        if Calendar.current.isDate(date, inSameDayAs: days.last?.date ?? .distantPast) { return guide.width - width }
                        return guide.width / 2 - center
                    }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private var axisMarks: [Date] {
        guard let first = days.first?.date, let last = days.last?.date else { return [] }
        var marks = [first]
        let calendar = Calendar.current
        // Keep month ticks clear of the wider first/last date labels.
        let gap = 12
        for (index, day) in days.enumerated() where calendar.component(.day, from: day.date) == 1 {
            if index >= gap && index <= days.count - gap {
                marks.append(day.date)
            }
        }
        if !calendar.isDate(marks.last ?? last, inSameDayAs: last) { marks.append(last) }
        return marks
    }

    private func axisLabel(_ date: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: days.first?.date ?? .distantPast)
            || Calendar.current.isDate(date, inSameDayAs: days.last?.date ?? .distantPast) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated))
    }
}

private struct StreakFlame: View {
    let playing: Bool
    var streak: Int = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let animate = playing && !reduceMotion && phase == .active
        let heat = streak <= 0 ? 0.55 : min(1.18, 0.62 + 0.11 * log2(Double(max(streak, 1))))
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { tick in
            let t = animate ? tick.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                let scale = min(size.width, size.height) / 100 * heat
                context.translateBy(x: size.width / 2, y: size.height / 2 + 8)
                context.scaleBy(x: scale, y: scale)
                let center = CGPoint(x: 0, y: 12)
                context.fill(Path(ellipseIn: CGRect(x: -50, y: -38, width: 100, height: 100)),
                             with: .radialGradient(Gradient(colors: [.orange.opacity(0.55), .red.opacity(0)]),
                                                   center: center, startRadius: 4, endRadius: 50))
                for i in 0..<7 {
                    let seed = Double(i)
                    let age = CGFloat((t * (0.67 + seed * 0.042) + seed * 0.382).truncatingRemainder(dividingBy: 1))
                    let drift = CGFloat(sin(t * 3 + seed * 9)) * 5
                    let x = (i.isMultiple(of: 2) ? -1.0 : 1.0) * (21 + 12 * age) + drift
                    let r = 1.9 - age
                    let ember = CGRect(x: x, y: 15 - age * 64, width: r, height: 2.2 * r)
                    context.fill(Path(ellipseIn: ember), with: .color(.yellow.opacity(Double(1 - age))))
                }
                for layer in 0..<3 {
                    let time = t + Double(layer) * 0.37
                    let bend = CGFloat(sin(time * 5.3) * 5 + sin(time * 9.2) * 2)
                    let lift = CGFloat(sin(time * 7) * 3 + cos(time * 11) * 2)
                    var fire = context
                    fire.translateBy(x: 0, y: 40)
                    fire.scaleBy(x: [1.0, 0.71, 0.39][layer], y: [1.0, 0.71, 0.42][layer])
                    var path = Path()
                    path.move(to: .zero)
                    path.addCurve(to: CGPoint(x: -25, y: -52 + lift),
                                  control1: CGPoint(x: -28, y: 0), control2: CGPoint(x: -35, y: -30))
                    path.addQuadCurve(to: CGPoint(x: -16, y: -35), control: CGPoint(x: -25, y: -41))
                    path.addCurve(to: CGPoint(x: bend - 7, y: -83 + lift),
                                  control1: CGPoint(x: -20, y: -57), control2: CGPoint(x: 1 + bend, y: -55))
                    path.addCurve(to: CGPoint(x: 15, y: -32),
                                  control1: CGPoint(x: 13 + bend, y: -68), control2: CGPoint(x: 19, y: -53))
                    path.addQuadCurve(to: CGPoint(x: 23, y: -55 - lift), control: CGPoint(x: 25, y: -42))
                    path.addCurve(to: .zero, control1: CGPoint(x: 40, y: -25), control2: CGPoint(x: 25, y: 0))
                    let colors: [[Color]] = [[.red, .orange], [.orange, .yellow], [.yellow, .white]]
                    fire.fill(path, with: .linearGradient(Gradient(colors: colors[layer]),
                                                          startPoint: CGPoint(x: 0, y: -75), endPoint: .zero))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
