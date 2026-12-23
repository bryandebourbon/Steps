/// A chart's range depends only on the people plotted, never on personal
/// targets or the historical average. Shared by the app and widget extension.
struct StepChartScale {
    let top: Int
    let marks: [Int]
    var ceiling: Double { Double(top) }

    init(_ counts: some Sequence<Int>) {
        let peak = counts.lazy.filter { (0...200_000).contains($0) }.max() ?? 0
        let step = [5_000, 10_000, 20_000, 50_000].first { peak <= 5 * $0 } ?? 50_000
        top = max(20_000, ((peak + step - 1) / step) * step)
        marks = Array(stride(from: step, through: top, by: step))
    }
}
