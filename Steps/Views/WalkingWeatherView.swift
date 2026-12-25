import SwiftUI
import CoreLocation

struct WeatherHistoryButton<Content: View>: View {
    let days: [DaySteps]
    let select: (Date) -> Void
    @ViewBuilder let content: () -> Content
    @State private var showingHistory = false

    var body: some View {
        Button {
            showingHistory = true
        } label: {
            content().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens your walking history by observed weather")
        .sheet(isPresented: $showingHistory) {
            WeatherHistorySheet(days: days, select: select)
        }
    }
}

private struct WeatherHistorySheet: View {
    let days: [DaySteps]
    let select: (Date) -> Void
    private let history = StationHistory.shared
    @State private var choosing = false
    @State private var confirmingClear = false
    private var summary: WalkingWeather.Summary { .init(days: days, journal: history.journal) }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    WeatherCredit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHint("Opens Apple Weather data sources")
                    Button { history.sync() } label: {
                        Label(history.syncStatus, systemImage: history.syncing ? "arrow.triangle.2.circlepath" : "icloud")
                            .font(.callout)
                    }
                    .disabled(history.syncing)
                    .accessibilityHint("Sync weather with your private iCloud database")
                    if let station = history.archive?.station, history.archive?.journal.isEmpty == false {
                        Text("Imported from \(station.name) · \(station.id)").font(.headline)
                    }
                    if history.loading {
                        ProgressView("Loading observations…")
                    } else {
                        if let message = history.message { Text(message).font(.callout) }
                        if history.archive == nil {
                            Button("Import the previous 30 days once") { choosing = true }
                        }
                        if history.archive != nil || !history.journal.isEmpty {
                            Button("Clear weather history", role: .destructive) { confirmingClear = true }
                                .confirmationDialog("Clear saved weather on this device and in private iCloud? Apple Weather will continue recording new conditions.", isPresented: $confirmingClear) {
                                    Button("Clear weather history", role: .destructive) { history.clear() }
                                }
                        }
                    }
                } header: {
                    Text("Weather history")
                } footer: {
                    Text("Steps records current conditions when Apple Weather refreshes. The optional station import runs once for past days only.")
                }
                Section {
                    Text(summary.insight).font(.headline)
                    average("Dry", "cloud.sun", summary.dry)
                    average("Precipitation", "cloud.rain", summary.wet)
                } header: {
                    Text("Last 30 days · average steps")
                } footer: {
                    Text("Averages use completed days with recorded steps. Partial days without reported precipitation are excluded. These patterns can reflect your schedule as well as the weather.")
                }
                if !summary.entries.isEmpty {
                    Section("Steps by condition") {
                        ForEach(WalkForecast.ChartWeather.allCases, id: \.self) { kind in
                            let steps = summary.steps(for: kind)
                            if !steps.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    average(kind.label, kind.symbol, steps, color: kind.color)
                                    if let comparison = summary.comparison(for: kind) {
                                        Text(comparison).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    if summary.entries.isEmpty {
                        Text("No matching days with steps and weather reports yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(summary.entries) { entry in
                        Button {
                            dismiss()
                            select(entry.day.date)
                        } label: {
                            LabeledContent {
                                Text("\(entry.day.steps.formatted()) steps").monospacedDigit()
                            } label: {
                                Label {
                                    Text(entry.day.date.formatted(.dateTime.weekday().month().day()))
                                    Text(entry.condition.label + (entry.condition.sampledHours == nil ? " · Station" : " · Apple Weather"))
                                } icon: {
                                    Image(systemName: entry.condition.symbol)
                                        .foregroundStyle(entry.condition.symbol == WalkForecast.ChartWeather.wind.symbol
                                            ? WalkForecast.ChartWeather.wind.color : Color.cyan)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens this day’s step chart")
                    }
                } header: {
                    Text("Daily observations · Tap a day to view")
                } footer: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Times group reported conditions by hour. Partial means some hours were missed. Imported days use one station and skip days missing more than two hours.")
                        Link("Iowa Environmental Mesonet · METAR", destination: URL(string: "https://mesonet.agron.iastate.edu/request/download.phtml")!)
                    }
                }
                Section("How conditions are counted") {
                    Text("Heat and cold use feels-like temperatures of 95°F or above and \(WalkForecast.ChartWeather.coldThresholdF)°F or below. Strong winds include sustained winds of 20 mph or gusts of 30 mph. Apple Weather can also flag hot or windy conditions.")
                    Text("One day can appear under several conditions. Comparisons need three days with that condition and three fully sampled days without it. Forecasts aren’t counted as observations.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .sheet(isPresented: $choosing) { StationChooser() }
            .onAppear { history.sync() }
            .navigationTitle("Weather & steps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }

    private func average(_ title: String, _ symbol: String, _ values: [Int], color: Color = .cyan) -> some View {
        LabeledContent {
            Text(WalkingWeather.Summary.mean(values)?.formatted() ?? "—").monospacedDigit()
        } label: {
            Label {
                Text(title)
                Text(values.count == 1 ? "1 day" : "\(values.count) days")
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
        }
    }
}

private struct StationChooser: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var nearby: [WeatherStation] = []
    @State private var location: CLLocation?

    private var matches: [WeatherStation] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return nearby }
        let stations = WeatherStation.all.filter { $0.id.localizedCaseInsensitiveContains(term) || $0.name.localizedCaseInsensitiveContains(term) }
        return Array(stations.sorted { ($0.id.uppercased() == term.uppercased() ? 0 : 1, $0.name) <
            ($1.id.uppercased() == term.uppercased() ? 0 : 1, $1.name) }.prefix(50))
    }

    var body: some View {
        NavigationStack {
            List {
                Text("Choose where you walked most over the previous 30 days. This one-time request sends the station code and dates to Iowa State. Your steps and GPS coordinates stay out of the request. Existing Apple Weather days are kept.")
                    .font(.callout).foregroundStyle(.secondary)
                if search.isEmpty && nearby.isEmpty { Text("Search by city, airport or station code.") }
                ForEach(matches) { station in
                    Button {
                        dismiss()
                        Task { await StationHistory.shared.backfill(using: station) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(station.name)
                            Text(station.id + (location.map { " · \(Int(station.distance(from: $0) / 1000)) km away" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Weather station")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "City, airport or code")
            .toolbar { Button("Cancel") { dismiss() } }
            .task {
                guard let point = WalkPlace.shared.backgroundCoordinate else { return }
                let here = CLLocation(latitude: point.latitude, longitude: point.longitude)
                location = here
                nearby = WeatherStation.all.map { ($0, $0.distance(from: here)) }
                    .sorted { $0.1 < $1.1 }.prefix(10).map { $0.0 }
            }
        }
    }
}
