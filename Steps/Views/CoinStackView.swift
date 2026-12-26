import CoreHaptics
import SwiftUI
import UIKit

/// Coins pour through the spout of an invisible face-down funnel and pile up
/// from the wide mouth. The stack is the reason to open the Coins card.
struct CoinStackView: View {
    let balance: Int
    var replayToken: Int = 0
    var onReplay: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?
    @State private var finished = false
    @State private var lastHapticCoin = -1

    var body: some View {
        GeometryReader { geo in
            let layout = FunnelPile.layout(balance: balance, in: geo.size)
            TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let start = startedAt?.timeIntervalSinceReferenceDate ?? now
                Canvas { context, size in
                    FunnelPile.draw(
                        layout: layout,
                        in: &context,
                        size: size,
                        time: now - start,
                        reduceMotion: reduceMotion
                    )
                }
                .onChange(of: FunnelPile.landedCount(layout: layout, time: now - start, reduceMotion: reduceMotion)) { _, landed in
                    playDropHaptics(landed: landed, total: layout.coins.count)
                }
                .onChange(of: FunnelPile.isSettled(layout: layout, time: now - start, reduceMotion: reduceMotion)) { _, settled in
                    if settled { finishPour() }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                replay()
                onReplay()
            }
            .accessibilityHidden(true)
        }
        .onAppear {
            CoinHaptic.prepare()
            beginPour()
        }
        .onDisappear { CoinHaptic.end() }
        .onChange(of: replayToken) { _, _ in replay() }
        .onChange(of: balance) { _, _ in replay() }
    }

    private func beginPour() {
        finished = reduceMotion || balance <= 0
        lastHapticCoin = -1
        startedAt = Date()
        if finished { return }
    }

    private func replay() {
        guard !reduceMotion, balance > 0 else { return }
        finished = false
        lastHapticCoin = -1
        startedAt = Date()
        CoinHaptic.prepare()
    }

    private func playDropHaptics(landed: Int, total: Int) {
        guard !reduceMotion, landed > 0 else { return }
        let first = lastHapticCoin + 1
        guard first < landed else { return }
        for coin in first..<landed {
            CoinHaptic.drop(index: coin, total: total)
        }
        lastHapticCoin = landed - 1
    }

    private func finishPour() {
        guard !finished else { return }
        finished = true
    }
}

/// Sharp, light taps so each landing coin has its own click.
enum CoinHaptic {
    private static var engine: CHHapticEngine?
    private static let fallback = UIImpactFeedbackGenerator(style: .rigid)

    static func prepare() {
        fallback.prepare()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            _ = try prepareEngine()
        } catch {
            engine = nil
        }
    }

    static func drop(index: Int, total: Int) {
        let progress = total <= 1 ? 1 : Float(index) / Float(total - 1)
        let intensity = min(0.78, 0.42 + progress * 0.22 + Float(index % 3) * 0.04)
        let sharpness = min(0.95, 0.72 + Float(index % 4) * 0.05)
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            fallback.impactOccurred(intensity: CGFloat(intensity))
            fallback.prepare()
            return
        }
        do {
            let engine = try prepareEngine()
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
                ],
                relativeTime: 0
            )
            let player = try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            engine = nil
            fallback.impactOccurred(intensity: CGFloat(intensity))
            fallback.prepare()
        }
    }

    static func end() {
        let running = engine
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard engine === running else { return }
            running?.stop()
            engine = nil
        }
    }

    private static func prepareEngine() throws -> CHHapticEngine {
        if let engine {
            try engine.start()
            return engine
        }
        let engine = try CHHapticEngine()
        engine.isAutoShutdownEnabled = false
        engine.playsHapticsOnly = true
        engine.stoppedHandler = { [weak engine] _ in
            DispatchQueue.main.async {
                if self.engine === engine {
                    self.engine = nil
                }
            }
        }
        try engine.start()
        self.engine = engine
        return engine
    }
}

enum FunnelPile {
    struct Coin: Identifiable {
        let id: Int
        let layer: Int
        let slot: Int
        let slotsInLayer: Int
        let xUnit: CGFloat
    }

    struct Layout {
        let coins: [Coin]
        let coinWidth: CGFloat
        let coinHeight: CGFloat
        let thickness: CGFloat
        let spout: CGPoint
        let floorY: CGFloat
        let centerX: CGFloat
        let scale: CGFloat
        let pourDelay: TimeInterval
        let stagger: TimeInterval
        let fall: TimeInterval
        let bounce: TimeInterval
    }

    static let maxVisible = 58

    static func visualCount(for balance: Int) -> Int {
        guard balance > 0 else { return 0 }
        if balance <= 18 { return balance }
        let grown = 18 + Int((log2(Double(balance) / 18) * 11).rounded())
        return min(maxVisible, grown)
    }

    /// Larger balances make a physically bigger pile, even after the coin count caps.
    static func pileScale(for balance: Int) -> CGFloat {
        guard balance > 0 else { return 0.42 }
        let t = min(1, log10(Double(balance) + 1) / 2.35)
        return 0.58 + 0.42 * CGFloat(t)
    }

    static func layout(balance: Int, in size: CGSize) -> Layout {
        let count = visualCount(for: balance)
        let scale = pileScale(for: balance)
        let coins = slots(count: count)
        let layers = max(1, (coins.last?.layer ?? 0) + 1)
        let widthBudget = size.width * 0.92 * scale
        let heightBudget = size.height * 0.90 * scale
        let bottomSlots = CGFloat(coins.filter { $0.layer == 0 }.count)
        let widthFromRow = widthBudget / max(1.15, bottomSlots * 0.78 + 0.3)
        let risePerCoin = 0.42 * 0.46 + 0.16 * 0.72
        let heightFromLayers = heightBudget / (CGFloat(max(layers - 1, 0)) * risePerCoin + 1.15)
        let coinWidth = max(22, min(72, min(widthFromRow, heightFromLayers)))
        let coinHeight = coinWidth * 0.42
        let thickness = coinWidth * 0.16
        let floorY = size.height * 0.94
        let spout = CGPoint(x: size.width / 2, y: max(12, size.height * 0.05))
        let stagger = count <= 1 ? 0 : min(0.055, 1.55 / Double(count))
        return Layout(
            coins: coins,
            coinWidth: coinWidth,
            coinHeight: coinHeight,
            thickness: thickness,
            spout: spout,
            floorY: floorY,
            centerX: size.width / 2,
            scale: scale,
            pourDelay: 0.28,
            stagger: stagger,
            fall: 0.58,
            bounce: 0.20
        )
    }

    /// Face-down funnel: wide mouth on the floor, short spout at the top.
    /// Coins fill from the mouth upward, so a bigger balance grows a taller pile.
    static func slots(count: Int) -> [Coin] {
        guard count > 0 else { return [] }
        let plan = funnelPlan(count: count)
        var remaining = count
        var coins: [Coin] = []
        for (layer, width) in plan.enumerated() {
            guard remaining > 0 else { break }
            let n = min(remaining, width)
            let order = fillOrder(count: n)
            for (slot, xUnit) in order.enumerated() {
                coins.append(Coin(id: coins.count, layer: layer, slot: slot, slotsInLayer: n, xUnit: xUnit))
            }
            remaining -= n
        }
        return coins
    }

    static func mouthWidth(for count: Int) -> Int {
        if count <= 1 { return 1 }
        if count <= 3 { return count }
        if count <= 10 { return 4 }
        if count <= 24 { return 5 }
        if count <= 40 { return 6 }
        return 7
    }

    /// Layer widths from the wide mouth up to a short spout.
    static func funnelPlan(count: Int) -> [Int] {
        let mouth = mouthWidth(for: count)
        let repeats = count > 28 ? 2 : 1
        var widths: [Int] = []
        var width = mouth
        while width >= 1 {
            let copies = width == 1 ? 3 : repeats
            for _ in 0..<copies { widths.append(width) }
            width -= 1
        }
        while widths.reduce(0, +) < count {
            widths.insert(mouth, at: 0)
        }
        return widths
    }

    /// Center first, then alternate outward so the pile spreads like a pour.
    static func fillOrder(count: Int) -> [CGFloat] {
        guard count > 1 else { return [0] }
        let mid = CGFloat(count - 1) / 2
        let units = (0..<count).map { CGFloat($0) - mid }
        var order: [Int] = [count / 2]
        var step = 1
        while order.count < count {
            let right = count / 2 + step
            let left = count / 2 - step
            if count.isMultiple(of: 2) {
                if left >= 0 { order.append(left) }
                if right < count { order.append(right) }
            } else {
                if right < count { order.append(right) }
                if left >= 0 { order.append(left) }
            }
            step += 1
        }
        return order.map { units[$0] }
    }

    static func isSettled(layout: Layout, time: TimeInterval, reduceMotion: Bool) -> Bool {
        if reduceMotion || layout.coins.isEmpty { return true }
        let last = layout.pourDelay + Double(max(0, layout.coins.count - 1)) * layout.stagger + layout.fall + layout.bounce
        return time >= last
    }

    /// A coin counts as dropped when it hits the pile.
    static func landedCount(layout: Layout, time: TimeInterval, reduceMotion: Bool) -> Int {
        if reduceMotion || layout.coins.isEmpty { return 0 }
        var landed = 0
        for coin in layout.coins {
            let hit = layout.pourDelay + Double(coin.id) * layout.stagger + layout.fall
            if time >= hit { landed += 1 } else { break }
        }
        return landed
    }

    static func draw(
        layout: Layout,
        in context: inout GraphicsContext,
        size: CGSize,
        time: TimeInterval,
        reduceMotion: Bool
    ) {
        drawFloor(layout: layout, in: &context)
        if layout.coins.isEmpty {
            drawEmptySpout(layout: layout, in: &context)
            return
        }

        let shimmerTime = isSettled(layout: layout, time: time, reduceMotion: reduceMotion) ? time : 0
        let painted = layout.coins.sorted {
            $0.layer == $1.layer ? abs($0.xUnit) > abs($1.xUnit) : $0.layer > $1.layer
        }
        for coin in painted {
            guard let pose = pose(for: coin, layout: layout, time: time, reduceMotion: reduceMotion) else { continue }
            let shine: Double
            if shimmerTime > 0 {
                shine = 0.45 + 0.55 * (0.5 + 0.5 * sin(shimmerTime * 1.35 + Double(coin.id) * 0.37))
            } else {
                shine = pose.falling ? 0.85 : 0.4
            }
            drawCoin(
                in: &context,
                center: pose.center,
                width: layout.coinWidth * pose.scale,
                height: layout.coinHeight * pose.scale,
                thickness: layout.thickness * pose.scale,
                spin: pose.spin,
                opacity: pose.opacity,
                shine: shine
            )
        }
    }

    private struct Pose {
        var center: CGPoint
        var scale: CGFloat
        var spin: CGFloat
        var opacity: Double
        var falling: Bool
    }

    private static func pose(for coin: Coin, layout: Layout, time: TimeInterval, reduceMotion: Bool) -> Pose? {
        let landed = landingPoint(for: coin, layout: layout)
        if reduceMotion {
            return Pose(center: landed, scale: 1, spin: restSpin(coin), opacity: 1, falling: false)
        }
        let delay = layout.pourDelay + Double(coin.id) * layout.stagger
        let t = time - delay
        if t < 0 { return nil }

        let fall = min(1, t / layout.fall)
        let gravity = fall * fall
        let drift = 1 - pow(1 - fall, 2.4)
        var center = CGPoint(
            x: layout.spout.x + (landed.x - layout.spout.x) * drift,
            y: layout.spout.y + (landed.y - layout.spout.y) * gravity
        )
        var scale = 0.26 + 0.74 * CGFloat(fall)
        var spin = restSpin(coin) + CGFloat(1 - fall) * spinAmount(coin)
        var opacity = min(1, 0.25 + fall * 1.1)

        if t > layout.fall {
            let bounceT = min(1, (t - layout.fall) / layout.bounce)
            let hop = sin(bounceT * .pi) * (1 - bounceT) * layout.coinHeight * 0.42
            center.y -= hop
            scale = 1 + sin(bounceT * .pi) * 0.045
            spin = restSpin(coin)
            opacity = 1
        }

        return Pose(center: center, scale: scale, spin: spin, opacity: opacity, falling: t < layout.fall + layout.bounce)
    }

    static func landingPoint(for coin: Coin, layout: Layout) -> CGPoint {
        let rowSpan = layout.coinWidth * 0.82
        let x = layout.centerX + coin.xUnit * rowSpan
        let rise = layout.coinHeight * 0.46 + layout.thickness * 0.72
        let y = layout.floorY - layout.coinHeight * 0.55 - CGFloat(coin.layer) * rise
        return CGPoint(x: x, y: y)
    }

    private static func restSpin(_ coin: Coin) -> CGFloat {
        CGFloat((coin.id * 17) % 9 - 4) * 0.035
    }

    private static func spinAmount(_ coin: Coin) -> CGFloat {
        CGFloat((coin.id * 13) % 2 == 0 ? 1 : -1) * (0.55 + CGFloat(coin.id % 5) * 0.08)
    }

    private static func drawFloor(layout: Layout, in context: inout GraphicsContext) {
        let mouth = CGFloat(layout.coins.filter { $0.layer == 0 }.count)
        let width = layout.coinWidth * max(2.4, mouth * 0.92)
        let rect = CGRect(x: layout.centerX - width / 2, y: layout.floorY - 7, width: width, height: 16)
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [Color.yellow.opacity(0.16), Color.black.opacity(0)]),
                center: CGPoint(x: rect.midX, y: rect.midY),
                startRadius: 0,
                endRadius: width / 2
            )
        )
    }

    private static func drawEmptySpout(layout: Layout, in context: inout GraphicsContext) {
        let r: CGFloat = 7
        let rect = CGRect(x: layout.spout.x - r, y: layout.spout.y - r, width: r * 2, height: r * 2)
        context.fill(Path(ellipseIn: rect), with: .color(Color.yellow.opacity(0.18)))
    }

    private static func drawCoin(
        in context: inout GraphicsContext,
        center: CGPoint,
        width: CGFloat,
        height: CGFloat,
        thickness: CGFloat,
        spin: CGFloat,
        opacity: Double,
        shine: Double
    ) {
        var coin = context
        coin.opacity = opacity
        coin.translateBy(x: center.x, y: center.y)
        coin.rotate(by: .radians(Double(spin)))

        let face = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        let rim = face.offsetBy(dx: 0, dy: thickness)
        let shadow = rim.offsetBy(dx: 0, dy: thickness * 0.7).insetBy(dx: width * 0.06, dy: 0)

        coin.fill(Path(ellipseIn: shadow), with: .color(.black.opacity(0.28)))
        coin.fill(
            Path(ellipseIn: rim),
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.72, green: 0.48, blue: 0.08),
                    Color(red: 0.48, green: 0.30, blue: 0.04)
                ]),
                startPoint: CGPoint(x: rim.minX, y: rim.minY),
                endPoint: CGPoint(x: rim.maxX, y: rim.maxY)
            )
        )
        coin.fill(
            Path(ellipseIn: face),
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 1.00, green: 0.94, blue: 0.58),
                    Color(red: 0.98, green: 0.78, blue: 0.22),
                    Color(red: 0.82, green: 0.56, blue: 0.10)
                ]),
                startPoint: CGPoint(x: face.minX, y: face.minY),
                endPoint: CGPoint(x: face.maxX, y: face.maxY)
            )
        )
        coin.stroke(
            Path(ellipseIn: face.insetBy(dx: width * 0.10, dy: height * 0.12)),
            with: .color(Color(red: 0.72, green: 0.48, blue: 0.08).opacity(0.55)),
            lineWidth: max(0.8, width * 0.035)
        )
        let gleam = CGRect(
            x: face.minX + width * 0.16,
            y: face.minY + height * 0.14,
            width: width * 0.34,
            height: height * 0.24
        )
        coin.fill(Path(ellipseIn: gleam), with: .color(.white.opacity(0.22 + 0.28 * shine)))
    }
}

#Preview("Coin pile") {
    ZStack {
        Color.black.ignoresSafeArea()
        CoinStackView(balance: 86)
            .frame(height: 420)
            .padding()
    }
}
