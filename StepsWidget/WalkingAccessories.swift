import SwiftUI
import WidgetKit

struct AccessoryCounts: Equatable {
    let days: Int
    let streak: Int
    let qualified: Bool

    func progress(steps: Int) -> Double {
        if qualified { return 1 }
        guard (0...200_000).contains(steps) else { return 0 }
        return min(1, Double(steps) / 10_000)
    }

    static func day(_ date: Date, zone: TimeZone = .current) -> Int {
        WalkingDay.index(date, zone: zone)
    }

    /// Project from the app's last completed calculation. A widget never awards coins
    /// or writes a second ledger. This also handles a threshold crossed with Steps closed.
    static func projected(_ snapshot: [String: Int], counts: [Int: Int], today: Int) -> Self? {
        guard let base = snapshot["day"], base <= today,
              var days = snapshot["days"], var run = snapshot["streak"],
              let qualified = snapshot["qualified"] else { return nil }
        var last = qualified == 1 ? base : base - 1
        for date in counts.keys.sorted() where date >= base && date <= today {
            guard date > last, let steps = counts[date], steps > 10_000, steps <= 200_000 else { continue }
            days += 1
            run = date == last + 1 ? run + 1 : 1
            last = date
        }
        return Self(days: days, streak: last >= today - 1 ? run : 0, qualified: last == today)
    }
}

private struct AccessoryEntry: TimelineEntry {
    let date: Date
    let counts: AccessoryCounts?
    let progress: Double
}

private struct WalkingProvider: TimelineProvider {
    func placeholder(in context: Context) -> AccessoryEntry {
        AccessoryEntry(date: Date(), counts: .init(days: 128, streak: 12, qualified: false), progress: 0.72)
    }

    func getSnapshot(in context: Context, completion: @escaping (AccessoryEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entries(at: Date())[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AccessoryEntry>) -> Void) {
        let now = Date()
        completion(Timeline(entries: entries(at: now), policy: .after(now.addingTimeInterval(30 * 60))))
    }

    private func entries(at now: Date) -> [AccessoryEntry] {
        let current = AccessoryReadings.read(at: now)
        let calendar = Calendar.current
        // Schedule both midnight transitions even if iOS postpones the next refresh.
        let midnight = calendar.startOfDay(for: now)
        let dates = [now] + [1, 2].compactMap { calendar.date(byAdding: .day, value: $0, to: midnight) }
        return dates.map { date in
            let day = AccessoryCounts.day(date)
            let value = current.flatMap {
                AccessoryCounts.projected($0.snapshot, counts: $0.counts, today: day)
            }
            let steps = current?.counts[day] ?? 0
            return AccessoryEntry(date: date, counts: value, progress: value?.progress(steps: steps) ?? 0)
        }
    }
}

struct OverTenKWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StepsOverTenK", provider: WalkingProvider()) { entry in
            WalkingAccessory(entry: entry, isStreak: false)
        }
        .configurationDisplayName("Days Over 10K")
        .description("Total days above 10,000 steps since your Steps account began. An exclamation mark appears until you exceed 10,000 steps today.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct WalkingStreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StepsWalkingStreak", provider: WalkingProvider()) { entry in
            WalkingAccessory(entry: entry, isStreak: true)
        }
        .configurationDisplayName("Step Streak")
        .description("Consecutive days above 10,000 steps. An exclamation mark appears until you exceed 10,000 steps today.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct WalkingAccessory: View {
    @Environment(\.widgetFamily) private var family
    let entry: AccessoryEntry
    let isStreak: Bool

    private func displayValue(grouped: Bool) -> String {
        guard let counts = entry.counts else { return "—" }
        guard counts.qualified else { return "!" }
        let count = isStreak ? counts.streak : counts.days
        return grouped ? count.formatted() : count.formatted(.number.grouping(.never))
    }

    private var inlineText: String {
        guard let counts = entry.counts else { return "Open Steps" }
        guard counts.qualified else { return "! \(title)" }
        let value = displayValue(grouped: true)
        return isStreak ? "\(value)-day streak" : "\(value) days over 10K"
    }

    private var spokenText: String {
        guard let counts = entry.counts else { return "\(title). Open Steps" }
        guard counts.qualified else { return "\(title). Today’s target of 10,001 steps hasn’t been reached." }
        return "\(title), \(displayValue(grouped: true)). Today counts."
    }

    private var icon: String { isStreak ? "shoe.fill" : "medal.fill" }
    private var title: String { isStreak ? "Step streak" : "Days over 10K" }
    private var caption: String {
        guard let counts = entry.counts else { return "Open Steps" }
        return counts.qualified ? "Today counts" : "Target 10,001"
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label(inlineText, systemImage: icon)
            case .accessoryRectangular:
                HStack(spacing: 9) {
                    Image(systemName: icon).font(.title2.bold()).widgetAccentable()
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.caption.bold())
                        Text(displayValue(grouped: true)).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                        Text(caption).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)
            default:
                ZStack {
                    Circle().strokeBorder(.primary.opacity(0.22), lineWidth: 4)
                    if entry.progress > 0 {
                        Circle().inset(by: 2)
                            .trim(from: 0, to: entry.progress)
                            .stroke(style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .widgetAccentable()
                    }
                    CircularCount(value: displayValue(grouped: false), icon: icon,
                                  checked: isStreak && entry.counts?.qualified == true,
                                  needsSetup: entry.counts == nil)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
        .accessibilityValue(family == .accessoryCircular && entry.counts != nil
            ? "\(Int(entry.progress * 100))% of 10,000 steps" : "")
        .privacySensitive()
        .containerBackground(.clear, for: .widget)
    }
}

private struct CircularCount: View {
    let value: String
    let icon: String
    let checked: Bool
    let needsSetup: Bool

    var body: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height)
            let x = proxy.size.width / 2
            let y = proxy.size.height / 2
            // Keep the widest digits inside the ring where it curves above the icon.
            Text(verbatim: value)
                .font(.system(size: min(21, diameter * 0.34), weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .frame(width: diameter * 0.70)
                .position(x: x, y: y - diameter * 0.10)
            Group {
                if needsSetup {
                    Text("OPEN").font(.system(size: diameter * 0.14, weight: .bold, design: .rounded))
                } else {
                    HStack(spacing: 1) {
                        Image(systemName: icon)
                        if checked {
                            Image(systemName: "checkmark").font(.system(size: diameter * 0.13, weight: .heavy))
                        }
                    }
                    .font(.system(size: min(13, diameter * 0.21), weight: .bold))
                }
            }
            .widgetAccentable()
            .position(x: x, y: y + diameter * 0.19)
        }
    }
}
