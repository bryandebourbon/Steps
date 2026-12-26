import SwiftUI

struct CoinCardFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct YouPortraitFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct StepCountFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct CoinFlight: Identifiable, Equatable {
    let id: UUID
    let start: CGPoint
    let end: CGPoint
}

/// A spent coin arcs up from the Coins card to the person's circle.
struct CoinFlightView: View {
    let flight: CoinFlight
    var onArrived: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    @State private var arrived = false

    var body: some View {
        let point = position(progress)
        CoinToken()
            .frame(width: 28, height: 28)
            .scaleEffect(arrived ? 0.72 : 1)
            .opacity(arrived ? 0 : 1)
            .position(point)
            .allowsHitTesting(false)
            .onAppear { fly() }
    }

    private func fly() {
        if reduceMotion {
            progress = 1
            land()
            return
        }
        withAnimation(.timingCurve(0.18, 0.72, 0.22, 1, duration: 0.72)) {
            progress = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
            land()
        }
    }

    private func land() {
        guard !arrived else { return }
        arrived = true
        onArrived()
    }

    private func position(_ t: CGFloat) -> CGPoint {
        let mid = CGPoint(
            x: (flight.start.x + flight.end.x) / 2 + 28,
            y: min(flight.start.y, flight.end.y) - 70
        )
        let u = 1 - t
        return CGPoint(
            x: u * u * flight.start.x + 2 * u * t * mid.x + t * t * flight.end.x,
            y: u * u * flight.start.y + 2 * u * t * mid.y + t * t * flight.end.y
        )
    }
}

struct CoinToken: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 1, green: 0.94, blue: 0.58),
                            Color(red: 0.96, green: 0.74, blue: 0.16),
                            Color(red: 0.72, green: 0.48, blue: 0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Circle()
                .stroke(Color(red: 0.72, green: 0.48, blue: 0.08), lineWidth: 1.4)
                .padding(3)
            Circle()
                .fill(.white.opacity(0.45))
                .frame(width: 8, height: 5)
                .offset(x: -5, y: -6)
        }
        .shadow(color: Color.yellow.opacity(0.55), radius: 6, y: 1)
    }
}
