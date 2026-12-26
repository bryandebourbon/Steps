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
    case streak = "Streak", days = "Days >10K", coins = "Coins", awards = "Awards"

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
        case .days: "Total qualifying days by date"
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

    var body: some View {
        HStack(spacing: 7) {
            ForEach(RewardMetric.allCases, id: \.self) { metric in
                GeometryReader { proxy in
                    Button {
                        selection = RewardSelection(metric: metric, frame: proxy.frame(in: .named("stepsScreen")))
                    } label: {
                        Self.face(metric)
                            .background(RewardSurface(tint: metric.tint, radius: 18))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(metric.rawValue), \(metric.value.formatted())")
                    .accessibilityHint(metric == .awards ? "Show badge collection" : "Show chart")
                    .opacity(selection?.metric == metric ? 0 : 1)
                }
            }
        }
        .padding(.vertical, 4)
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

    private var metric: RewardMetric { currentMetric ?? selection.metric }
    private var motion: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .spring(duration: 0.42, bounce: 0.1)
    }

    var body: some View {
        GeometryReader { geo in
            let source = selection.frame
            let layout = RewardOverlayLayout(available: geo.size, metric: expanded ? metric : selection.metric)
            let size = layout.cardSize
            let large = expanded || reduceMotion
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
                        .frame(width: size.width, height: size.height)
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
                .opacity(reduceMotion && !expanded ? 0 : 1)

            bottomCloseButton
                .position(x: geo.size.width / 2, y: layout.closeCenterY)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
        .onAppear { withAnimation(motion) { expanded = true } }
        .accessibilityAction(.escape) {
            if badge == nil { close() } else { selectBadge(nil) }
        }
        .sheet(isPresented: $showRewards) { RewardsView(friends: friends) }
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
            if metric != .awards || drag.startLocation.y < 104 { close() }
        case nil:
            break
        }
    }

    private func showCard(_ next: RewardMetric) {
        guard expanded, badge == nil, next != metric else { return }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.16 : 0.24)) {
            currentMetric = next
        }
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
            } else {
                Text(metric.value.formatted())
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(metric.caption)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                chart
            }
            if metric == .coins {
                Button { showRewards = true } label: {
                    Label("Walking rewards", systemImage: "chevron.right.circle")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .tint(metric.tint)
            }
        }
        .padding(20)
        .foregroundStyle(.white)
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

    init(available: CGSize, metric: RewardMetric) {
        let cardBottom = max(0, available.height - 76)
        let height = max(0, min(cardBottom - 12, metric == .awards ? 650 : 380))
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
