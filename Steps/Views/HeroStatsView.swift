import SwiftUI

struct HeroStatsView: View {
    let steps: Int
    var scale: CGFloat = 1

    var body: some View {
        VStack(spacing: 2 * scale) {
            Text(Formatters.steps(steps))
                .font(.system(size: 92 * scale, weight: .thin, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.4)
                .lineLimit(1)
                .contentTransition(.numericText())
            Text("STEPS")
                .font(.system(size: max(11, 14 * scale), weight: .semibold))
                .tracking(2.4)
                .foregroundStyle(Color.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy(duration: 0.15), value: steps)
    }
}
