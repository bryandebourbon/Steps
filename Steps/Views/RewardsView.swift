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

struct RewardsRow: View {
    let friends: FriendStore
    private let rewards = RewardStore.shared
    @State private var open = false

    var body: some View {
        let totals = rewards.totals
        Button { open = true } label: {
            ViewThatFits(in: .horizontal) {
                stats(compact: false)
                stats(compact: true)
            }
            .font(TodaySummaryRow.font)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minHeight: TodaySummaryRow.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .accessibilityLabel("\(totals.streak) day streak, \(totals.days) days over 10,000 steps, \(rewards.wallet.balance) coins")
        .accessibilityHint("Open milestones and rewards")
        .sheet(isPresented: $open) { RewardsView(friends: friends) }
    }

    private func stats(compact: Bool) -> some View {
        let totals = rewards.totals
        let days = totals.days == 1 ? "day" : "days"
        return HStack(spacing: compact ? 2 : 8) {
            stat("flame.fill", .orange, totals.streak, "streak")
            Spacer(minLength: 0)
            stat("figure.walk", .mint, totals.days, compact ? days : days + " >10K")
            Spacer(minLength: 0)
            stat("centsign.circle.fill", .yellow, rewards.wallet.balance, "coins")
            TodaySummaryRow.chevron
        }
    }

    private func stat(_ icon: String, _ color: Color, _ value: Int, _ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(color).frame(width: TodaySummaryRow.iconWidth)
            Text(value.formatted()).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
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
                    ForEach([7, 30, 100], id: \.self) { level in
                        HStack {
                            Text("\(level) days").frame(width: 78, alignment: .leading)
                            ProgressView(value: Double(min(level, stats.streak)), total: Double(level)).tint(.orange)
                            Text("+\(WalkingLedger.milestones[level] ?? 0)").foregroundStyle(.yellow).monospacedDigit()
                        }
                    }
                } footer: {
                    Text("Only days above 10,000 steps count toward your streak and lifetime days. Each milestone pays once per streak. Missing a day resets the streak. Your walking days and coins stay.")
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
