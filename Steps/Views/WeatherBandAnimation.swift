import SwiftUI
import Charts
import Vortex

/// Snow falls with Vortex across the snow band. Wind is a particle tube: a head
/// particle lays a trail behind it, and that pipe squiggles and loops.
struct WeatherBandAnimation: View {
    let bands: [(kind: WalkForecast.ChartWeather, intervals: [Range<Date>])]
    let proxy: ChartProxy
    var snowSpeed: Double = WeatherSpeed.defaultValue
    var windSpeed: Double = WeatherSpeed.windDefault
    var windFrequency: Double = WeatherSpeed.windFrequencyDefault
    var windStreams: Double = WeatherSpeed.windStreamDefault
    var windLoops: Double = WeatherSpeed.windLoopDefault
    var loopSpeed: Double = WeatherSpeed.loopSpeedDefault
    var waveCount: Double = WeatherSpeed.waveCountDefault
    var waveHeight: Double = WeatherSpeed.waveHeightDefault
    var waveLength: Double = WeatherSpeed.waveLengthDefault
    var waveGap: Double = WeatherSpeed.waveGapDefault
    var replayToken: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var snowSystems: [String: VortexSystem] = [:]
    @State private var windClock = WindClock()
    @State private var now = Date()
    @State private var previewUntil = Date.distantPast

    var body: some View {
        GeometryReader { geo in
            let rects = bandRects(in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(rects) { band in
                    if shouldAnimate(band.kind) {
                        bandView(band)
                            .frame(width: band.rect.width, height: band.rect.height)
                            .clipped()
                            .offset(x: band.rect.minX, y: band.rect.minY)
                    }
                }
            }
            .onAppear {
                previewUntil = Date().addingTimeInterval(10)
                windClock.beginSpawnWindow()
                syncSystems(rects)
            }
            .onChange(of: rects.map(\.id)) { _, _ in syncSystems(rects) }
            .onChange(of: snowSpeed) { _, _ in syncSystems(rects) }
            .onChange(of: replayToken) { _, _ in
                now = Date()
                previewUntil = Date().addingTimeInterval(10)
                windClock.beginSpawnWindow()
                snowSystems = [:]
                syncSystems(rects)
            }
            .task(id: weatherIsCurrent) {
                now = Date()
                if weatherIsCurrent { return }
                previewUntil = Date().addingTimeInterval(10)
                try? await Task.sleep(for: .seconds(10))
                now = Date()
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    now = Date()
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var weatherIsCurrent: Bool {
        bands.contains { band in
            band.intervals.contains { $0.contains(now) }
        }
    }

    private var snowIsCurrent: Bool {
        bands.contains { band in
            band.kind == .snow && band.intervals.contains { $0.contains(now) }
        }
    }

    private var windIsCurrent: Bool {
        bands.contains { band in
            band.kind == .wind && band.intervals.contains { $0.contains(now) }
        }
    }

    private var animate: Bool {
        shouldAnimate(.snow) || shouldAnimate(.wind)
    }

    private func shouldAnimate(_ kind: WalkForecast.ChartWeather) -> Bool {
        guard !reduceMotion, phase == .active else { return false }
        if kind == .snow {
            return snowIsCurrent || now < previewUntil
        }
        // New streams stop starting after 6 seconds, then in-flight particles finish.
        return windClock.allowsAnimation
    }

    @ViewBuilder
    private func bandView(_ band: BandRect) -> some View {
        if band.kind == .snow, let system = snowSystems[band.id] {
            VortexView(system, targetFrameRate: 30) {
                Circle()
                    .fill(.white)
                    .blur(radius: 0.6)
                    .frame(width: 12)
                    .tag("circle")
                Image(systemName: "snowflake")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .tag("flake")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if band.kind == .wind {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate(.wind))) { tick in
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let time = tick.date.timeIntervalSinceReferenceDate
                    let speed = WeatherSpeed.resolvedWind(windSpeed)
                    // Integrate speed so a control change takes effect immediately
                    // without teleporting the particles.
                    let phase = windClock.advance(time: time, speed: speed)
                    drawWind(in: &context, rect: rect, time: time, phase: phase)
                }
            }
        }
    }

    private func bandRects(in size: CGSize) -> [BandRect] {
        var result: [BandRect] = []
        // Wind first, then snow, so flakes stay visible where the two overlap.
        for kind in [WalkForecast.ChartWeather.wind, .snow] {
            guard let band = bands.first(where: { $0.kind == kind }) else { continue }
            for interval in band.intervals {
                guard let start = proxy.position(forX: interval.lowerBound),
                      let end = proxy.position(forX: interval.upperBound) else { continue }
                let rect = CGRect(x: min(start, end), y: 0, width: abs(end - start), height: size.height)
                guard rect.width > 2 else { continue }
                let id = "\(band.kind.rawValue)-\(interval.lowerBound.timeIntervalSince1970)"
                result.append(BandRect(id: id, kind: band.kind, rect: rect))
            }
        }
        return result
    }

    private func syncSystems(_ rects: [BandRect]) {
        var snow: [String: VortexSystem] = [:]
        for band in rects where band.kind == .snow {
            let system = snowSystems[band.id] ?? makeSnow(width: band.rect.width)
            system.birthRate = snowBirthRate(width: band.rect.width)
            applySnowFall(system)
            snow[band.id] = system
        }
        snowSystems = snow
    }

    private func makeSnow(width: CGFloat) -> VortexSystem {
        let system = VortexSystem.snow.makeUniqueCopy()
        system.tags = ["circle", "flake"]
        system.birthRate = snowBirthRate(width: width)
        system.size = 0.38
        system.sizeVariation = 0.22
        system.angle = .degrees(180)
        system.angleRange = .degrees(3)
        system.angularSpeed = [0, 0, 0.45]
        system.angularSpeedVariation = [0, 0, 0.55]
        applySnowFall(system)
        return system
    }

    private func snowBirthRate(width: CGFloat) -> Double {
        Double(max(48, min(110, width / 3.2)))
    }

    /// Snow falls straight down, heavier and denser, and lives long enough to reach the bottom.
    private func applySnowFall(_ system: VortexSystem) {
        let fallSpeed = 0.15 * snowSpeed
        system.speed = fallSpeed
        system.speedVariation = 0.03 * snowSpeed
        system.lifespan = max(12, 1.45 / max(fallSpeed, 0.03))
        system.lifespanVariation = 1.0
        system.acceleration = [0, 0.03 * snowSpeed]
        system.position = [0.5, 0]
        system.shape = .box(width: 1, height: 0)
        system.angle = .degrees(180)
        system.angleRange = .degrees(3)
        system.size = 0.38
        system.sizeVariation = 0.22
    }

    private func drawWind(in context: inout GraphicsContext, rect: CGRect, time: TimeInterval, phase: Double) {
        let gust = 0.92 + 0.08 * sin(time * 0.2)
        let frequency = WeatherSpeed.clamp(windFrequency)
        let streams = Int(WeatherSpeed.resolvedStreams(windStreams))
        let loopers = Int(WeatherSpeed.resolvedLoops(windLoops))
        let lanes = streams
        // Each pipe is a short row of 3–9 pills. Frequency picks the count.
        let circles = min(9, max(3, Int((3 + (frequency - 0.25) / 3.75 * 6).rounded())))
        let trail = circles - 1
        // Same center-to-center gap on every stream and loop.
        let spacing = 16.0
        let gap = 70.0 / frequency
        // Keep drawing past the right edge until the last trail pill has left.
        let exitPad = Double(trail) * spacing + 28

        // Assign thirds for every lane first so a continuing stream cannot land
        // in a third another stream already started from.
        var laneCycles: [(lane: Int, cycle: Double)] = []
        for index in 0..<loopers {
            let lane = lanes + index
            let laneSeed = Double(index + 1) * 19.1 + 4
            let bladeSpeed = 0.85 + hash(laneSeed, 8.8) * 0.2
            let probeSpan = Double(rect.width) + 2 * Double.pi * 28 + exitPad + gap
            // Every tube starts at travel 0 on the left edge. A lane offset would
            // drop later tubes onto the chart already partway through their path.
            let raw = phase * bladeSpeed
            laneCycles.append((lane, floor(raw / probeSpan)))
        }
        for index in 0..<lanes {
            let laneSeed = Double(index + 1) * 13.7
            let bladeSpeed = 0.9 + hash(laneSeed, 9) * 0.2
            let timingFlight = Double(rect.width) + exitPad
            let timingSpan = timingFlight + gap
            let raw = phase * bladeSpeed
            laneCycles.append((index, floor(raw / timingSpan)))
        }
        let rows = windClock.assignRows(laneCycles)

        for index in 0..<loopers {
            let lane = lanes + index
            let laneSeed = Double(index + 1) * 19.1 + 4
            _ = drawLoopingPipe(
                in: &context,
                rect: rect,
                phase: phase,
                laneSeed: laneSeed,
                gust: gust,
                frequency: frequency,
                lane: lane,
                lanes: streams + loopers,
                row: rows[lane] ?? 0,
                exitPad: exitPad
            )
        }

        for index in 0..<lanes {
            let laneSeed = Double(index + 1) * 13.7
            // Lane speed stays constant so travel only moves forward as phase grows.
            let bladeSpeed = 0.9 + hash(laneSeed, 9) * 0.2
            // Stable cycle length so a new start height can be chosen before the flight.
            let timingFlight = Double(rect.width) + exitPad
            let timingSpan = timingFlight + gap
            let raw = phase * bladeSpeed
            let cycle = floor(raw / timingSpan)
            let travel = raw - cycle * timingSpan
            // Every pass starts on the left edge, in its assigned third.
            let spawn = windClock.spawnPoint(lane: index, cycle: cycle, row: rows[index] ?? 0, rect: rect)
            let band = thirdBand(row: spawn.row, in: rect)
            let flight = Double(rect.maxX - spawn.point.x) + exitPad
            let inFlight = travel <= flight
            windClock.note(lane: index, cycle: cycle, inFlight: inFlight)
            guard inFlight else { continue }
            guard windClock.allows(lane: index, cycle: cycle, inFlight: true) else { continue }
            // New path each pass so the tube wriggles in different places.
            let pathSeed = uniqueSeed(lane: index, cycle: cycle, salt: 1)
            let curve = streamCurve(from: spawn.point, band: band, rect: rect, seed: pathSeed, exitPad: exitPad)
            _ = drawPipe(
                in: &context,
                travel: travel,
                trail: trail,
                spacing: spacing,
                gust: gust,
                limit: circles
            ) { along in
                curve.pose(atX: spawn.point.x + CGFloat(along), band: band)
            }
        }
    }

    private func drawLoopingPipe(
        in context: inout GraphicsContext,
        rect: CGRect,
        phase: Double,
        laneSeed: Double,
        gust: Double,
        frequency: Double,
        lane: Int,
        lanes: Int,
        row: Int,
        exitPad: Double
    ) -> Int {
        // Lane speed stays constant so travel only moves forward as phase grows.
        let bladeSpeed = 0.85 + hash(laneSeed, 8.8) * 0.2
        let gap = 70.0 / frequency
        // Stable timing span so each pass can pick a new loop place and wriggle.
        let probeSpan = Double(rect.width) + 2 * Double.pi * 28 + exitPad + gap
        let raw = phase * bladeSpeed
        let cycle = floor(raw / probeSpan)
        let pathSeed = uniqueSeed(lane: lane, cycle: cycle, salt: 2)
        let spawn = windClock.spawnPoint(lane: lane, cycle: cycle, row: row, rect: rect)
        let band = thirdBand(row: spawn.row, in: rect)

        // Keep the loop in the last third of the chart, left to right.
        let lastThirdStart = rect.minX + rect.width * 2 / 3
        let maxRadius = max(16, (rect.maxX - lastThirdStart - 16) / 2)
        let radius = min(max(22, band.height / 2 - 10), 28, maxRadius)
        let cy = min(band.maxY - radius - 4, max(band.minY + radius + 4, spawn.point.y))
        let minCX = lastThirdStart + radius + 4
        let maxCX = rect.maxX - radius - 8
        let rawCX = minCX + max(0, maxCX - minCX) * CGFloat(hash(pathSeed, 6.4))
        let cx = min(max(maxCX, minCX), max(minCX, rawCX))

        let approach = Double(max(28, cx - spawn.point.x))
        let loop = 2 * Double.pi * Double(radius)
        // Continue past the right edge so every trail pill can leave the chart.
        let exit = Double(max(28, rect.maxX - cx)) + exitPad
        let progress = (raw - cycle * probeSpan) / probeSpan
        // Cruise on the tube, then ease linearly into and out of the loop speed.
        let travel = loopTravel(
            progress: progress,
            approach: approach,
            loop: loop,
            exit: exit,
            gap: gap,
            boost: WeatherSpeed.resolvedLoopSpeed(loopSpeed)
        )

        let inFlight = travel < approach + loop + exit
        windClock.note(lane: lane, cycle: cycle, inFlight: inFlight)
        guard inFlight else { return 0 }
        guard windClock.allows(lane: lane, cycle: cycle, inFlight: true) else { return 0 }

        let circles = min(9, max(3, Int((3 + (frequency - 0.25) / 3.75 * 6).rounded())))
        let trail = circles - 1
        let spacing = 16.0
        return drawPipe(
            in: &context,
            travel: travel,
            trail: trail,
            spacing: spacing,
            gust: gust,
            limit: circles
        ) { along in
            loopPose(
                travel: along,
                approach: approach,
                loop: loop,
                exit: exit,
                startX: spawn.point.x,
                cx: cx,
                cy: cy,
                radius: radius,
                band: band,
                seed: pathSeed
            )
        }
    }

    /// Head pill leads a short row with the same gap between every dash.
    private func drawPipe(
        in context: inout GraphicsContext,
        travel: Double,
        trail: Int,
        spacing: Double,
        gust: Double,
        limit: Int,
        pose: (Double) -> (point: CGPoint, angle: Double)?
    ) -> Int {
        var drawn = 0
        // Keep the head when the on-screen cap cuts a row short.
        let keep = min(max(limit, 0), trail + 1)
        // Sample farther back than the dash count because a wriggle is longer than its x travel.
        let back = Double(keep) * spacing * 1.6 + 24
        let path = samplePath(from: max(0, travel - back), to: travel, pose: pose)
        let head = path.length(at: travel)
        for step in stride(from: keep - 1, through: 0, by: -1) {
            let along = head - Double(step) * spacing
            guard along >= 0, let sample = path.pose(at: along) else { continue }
            let alpha = (step == 0 ? 0.96 : 0.82) * gust
            particle(
                in: &context,
                at: sample.point,
                angle: sample.angle,
                alpha: alpha
            )
            drawn += 1
        }
        return drawn
    }

    private func samplePath(
        from start: Double,
        to end: Double,
        pose: (Double) -> (point: CGPoint, angle: Double)?
    ) -> ArcPath {
        var samples: [ArcPath.Sample] = []
        var length = 0.0
        var previous: CGPoint?
        var t = start
        while t <= end + 0.001 {
            if let sample = pose(t) {
                if let previous {
                    length += hypot(Double(sample.point.x - previous.x), Double(sample.point.y - previous.y))
                }
                samples.append(ArcPath.Sample(param: t, point: sample.point, length: length))
                previous = sample.point
            }
            t += 1
        }
        if samples.last?.param != end, let sample = pose(end) {
            if let previous {
                length += hypot(Double(sample.point.x - previous.x), Double(sample.point.y - previous.y))
            }
            samples.append(ArcPath.Sample(param: end, point: sample.point, length: length))
        }
        return ArcPath(samples: samples)
    }

    private func particle(
        in context: inout GraphicsContext,
        at point: CGPoint,
        angle: Double,
        alpha: Double
    ) {
        var local = context
        local.translateBy(x: point.x, y: point.y)
        local.rotate(by: .radians(angle))
        let length: CGFloat = 11
        let thickness: CGFloat = 4.2
        let rect = CGRect(x: -length / 2, y: -thickness / 2, width: length, height: thickness)
        local.fill(
            Path(roundedRect: rect, cornerRadius: thickness / 2),
            with: .color(Color.yellow.opacity(alpha))
        )
        let coreLength = length * 0.42
        let coreThickness = thickness * 0.38
        let core = CGRect(x: -coreLength / 2, y: -coreThickness / 2, width: coreLength, height: coreThickness)
        local.fill(
            Path(roundedRect: core, cornerRadius: coreThickness / 2),
            with: .color(Color.white.opacity(alpha * 0.7))
        )
    }

    private func thirdBand(row: Int, in rect: CGRect) -> CGRect {
        let height = rect.height / 3
        return CGRect(x: rect.minX, y: rect.minY + CGFloat(row) * height, width: rect.width, height: height)
    }

    /// Short peak-and-trough waves that stay inside one third of the chart.
    private func streamCurve(from origin: CGPoint, band: CGRect, rect: CGRect, seed: Double, exitPad: Double) -> WavePath {
        let endX = rect.maxX + CGFloat(exitPad)
        let startY = clampY(origin.y, in: band)
        let endY = clampY(startY + CGFloat(hash(seed, 5.8) - 0.5) * 8, in: band)
        return waveCurve(
            from: CGPoint(x: origin.x, y: startY),
            to: CGPoint(x: endX, y: endY),
            band: band,
            seed: seed
        )
    }

    /// Rounded sine tube with the chosen number of peaks and troughs.
    private func waveCurve(from origin: CGPoint, to end: CGPoint, band: CGRect, seed: Double) -> WavePath {
        let startY = clampY(origin.y, in: band)
        let endY = clampY(end.y, in: band)
        let waves = max(1, Int(WeatherSpeed.resolvedWaveCount(waveCount)))
        let requested = CGFloat(WeatherSpeed.resolvedWaveHeight(waveHeight))
        let room = min(startY - (band.minY + 6), (band.maxY - 6) - startY)
        let amplitude = max(2, min(requested, room))
        let preferredGap = WeatherSpeed.resolvedWaveGap(waveGap)
        // A small height needs a long run so the wave stays gentle.
        let preferredLength = max(
            WeatherSpeed.resolvedWaveLength(waveLength),
            WeatherSpeed.minimumWaveLength(forHeight: Double(amplitude))
        )
        let span = max(Double(end.x - origin.x), 1)
        let gaps = Double(max(waves - 1, 0))
        let needed = preferredLength * Double(waves) + preferredGap * gaps
        // Keep every requested wave on the tube, even if length plus gap is long.
        let scale = needed > span ? span / needed : 1
        let length = preferredLength * scale
        let gap = preferredGap * scale
        return WavePath(
            originX: origin.x,
            endX: end.x,
            startY: startY,
            endY: endY,
            waves: waves,
            amplitude: min(amplitude, CGFloat(length * 0.08)),
            length: length,
            gap: gap,
            startUp: hash(seed, 1.4) < 0.5
        )
    }

    /// Smooth path through random high peaks and deep troughs.
    private func squiggleY(travel: Double, baseY: CGFloat, seed: Double, rect: CGRect) -> CGFloat {
        let y = baseY + CGFloat(squiggleOffset(travel: travel, seed: seed))
        return min(rect.maxY - 8, max(rect.minY + 8, y))
    }

    /// Smooth path through randomly spaced peaks and troughs unique to this seed.
    private func squiggleOffset(travel: Double, seed: Double) -> Double {
        let segment = waveSegment(travel: travel, seed: seed)
        let span = max(segment.x2 - segment.x1, 0.001)
        let t = min(1, max(0, (travel - segment.x1) / span))
        let t2 = t * t
        let t3 = t2 * t
        return 0.5 * (
            (2 * segment.y1)
            + (-segment.y0 + segment.y2) * t
            + (2 * segment.y0 - 5 * segment.y1 + 4 * segment.y2 - segment.y3) * t2
            + (-segment.y0 + 3 * segment.y1 - 3 * segment.y2 + segment.y3) * t3
        )
    }

    private func waveSegment(travel: Double, seed: Double) -> (x1: Double, x2: Double, y0: Double, y1: Double, y2: Double, y3: Double) {
        var index = 0
        var x = -hash(seed, 0.31) * 36
        if travel < x {
            while travel < x && index > -48 {
                index -= 1
                x -= knotSpacing(index, seed: seed)
            }
        } else {
            while index < 96 {
                let next = x + knotSpacing(index, seed: seed)
                if travel < next { break }
                x = next
                index += 1
            }
        }
        let x2 = x + knotSpacing(index, seed: seed)
        return (
            x1: x,
            x2: x2,
            y0: knotY(index - 1, seed: seed),
            y1: knotY(index, seed: seed),
            y2: knotY(index + 1, seed: seed),
            y3: knotY(index + 2, seed: seed)
        )
    }

    private func knotSpacing(_ index: Int, seed: Double) -> Double {
        14 + 34 * hash(seed, Double(index) + 1.7)
    }

    private func knotY(_ index: Int, seed: Double) -> Double {
        let startUp = hash(seed, 4.2) < 0.5
        let even = ((index % 2) + 2) % 2 == 0
        let up = even == startUp
        let height = 12 + 28 * hash(seed, Double(index) * 2.17 + 8.8)
        return up ? -height : height
    }

    /// Maps cycle progress onto the path, with a linear speed ramp into and out of the loop.
    private func loopTravel(
        progress: Double,
        approach: Double,
        loop: Double,
        exit: Double,
        gap: Double,
        boost: Double
    ) -> Double {
        let loopSpeed = max(boost, 0.25)
        let blend = min(36.0, approach, exit, loop / 2)
        let segments: [(length: Double, v0: Double, v1: Double)] = [
            (max(0, approach - blend), 1, 1),
            (blend * 2, 1, loopSpeed),
            (max(0, loop - blend * 2), loopSpeed, loopSpeed),
            (blend * 2, loopSpeed, 1),
            (max(0, exit - blend), 1, 1),
            (gap, 1, 1)
        ]
        let totalTime = segments.reduce(0.0) { sum, segment in
            sum + segment.length / max((segment.v0 + segment.v1) / 2, 0.001)
        }
        var remain = min(max(progress, 0), 0.999999) * totalTime
        var distance = 0.0
        for segment in segments {
            let duration = segment.length / max((segment.v0 + segment.v1) / 2, 0.001)
            if remain <= duration {
                return distance + rampDistance(
                    time: remain,
                    duration: duration,
                    v0: segment.v0,
                    v1: segment.v1
                )
            }
            remain -= duration
            distance += segment.length
        }
        return distance
    }

    /// Distance covered while speed changes linearly over time.
    private func rampDistance(time: Double, duration: Double, v0: Double, v1: Double) -> Double {
        guard duration > 0 else { return 0 }
        let tau = min(max(time, 0), duration)
        return v0 * tau + 0.5 * (v1 - v0) * tau * tau / duration
    }

    private func loopPose(
        travel: Double,
        approach: Double,
        loop: Double,
        exit: Double,
        startX: CGFloat,
        cx: CGFloat,
        cy: CGFloat,
        radius: CGFloat,
        band: CGRect,
        seed: Double
    ) -> (point: CGPoint, angle: Double)? {
        if travel < approach {
            let entryY = clampY(cy + radius, in: band)
            let curve = waveCurve(
                from: CGPoint(x: startX, y: entryY),
                to: CGPoint(x: cx, y: entryY),
                band: band,
                seed: seed
            )
            return curve.pose(atX: startX + CGFloat(travel), band: band)
        }
        if travel < approach + loop {
            // Four cubic Beziers make the loop, still inside this third.
            let along = travel - approach
            return loopBezierPose(along: along, loop: loop, cx: cx, cy: cy, radius: radius, band: band)
        }
        if travel < approach + loop + exit {
            let along = travel - approach - loop
            let entryY = clampY(cy + radius, in: band)
            let curve = waveCurve(
                from: CGPoint(x: cx, y: entryY),
                to: CGPoint(x: cx + CGFloat(exit), y: entryY),
                band: band,
                seed: seed + 17.3
            )
            return curve.pose(atX: cx + CGFloat(along), band: band)
        }
        return nil
    }

    private func loopBezierPose(
        along: Double,
        loop: Double,
        cx: CGFloat,
        cy: CGFloat,
        radius: CGFloat,
        band: CGRect
    ) -> (point: CGPoint, angle: Double) {
        let t = min(1, max(0, along / max(loop, 0.001)))
        let segment = min(3, Int(t * 4))
        let local = CGFloat(t * 4 - Double(segment))
        let kappa: CGFloat = 0.5522847498
        let r = radius
        // Enter at the bottom moving right, then a round loop: bottom -> right -> top -> left -> bottom.
        let curves: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (
                CGPoint(x: cx, y: cy + r),
                CGPoint(x: cx + kappa * r, y: cy + r),
                CGPoint(x: cx + r, y: cy + kappa * r),
                CGPoint(x: cx + r, y: cy)
            ),
            (
                CGPoint(x: cx + r, y: cy),
                CGPoint(x: cx + r, y: cy - kappa * r),
                CGPoint(x: cx + kappa * r, y: cy - r),
                CGPoint(x: cx, y: cy - r)
            ),
            (
                CGPoint(x: cx, y: cy - r),
                CGPoint(x: cx - kappa * r, y: cy - r),
                CGPoint(x: cx - r, y: cy - kappa * r),
                CGPoint(x: cx - r, y: cy)
            ),
            (
                CGPoint(x: cx - r, y: cy),
                CGPoint(x: cx - r, y: cy + kappa * r),
                CGPoint(x: cx - kappa * r, y: cy + r),
                CGPoint(x: cx, y: cy + r)
            )
        ]
        let curve = curves[segment]
        let point = cubic(local, curve.0, curve.1, curve.2, curve.3)
        let slope = bezierDerivative(local, curve.0, curve.1, curve.2, curve.3)
        return (point, atan2(Double(slope.y), Double(slope.x)))
    }

    private func clampY(_ y: CGFloat, in band: CGRect) -> CGFloat {
        min(band.maxY - 6, max(band.minY + 6, y))
    }

    private func cubic(_ t: CGFloat, _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> CGPoint {
        let u = 1 - t
        let x = u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x
        let y = u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y
        return CGPoint(x: x, y: y)
    }

    private func bezierDerivative(_ t: CGFloat, _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x),
            y: 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
        )
    }

    private func wrigglePose(
        travel: Double,
        x: CGFloat,
        baseY: CGFloat,
        seed: Double,
        rect: CGRect,
        fade: Double
    ) -> (point: CGPoint, angle: Double) {
        let y = baseY + CGFloat(squiggleOffset(travel: travel, seed: seed) * fade)
        let y0 = baseY + CGFloat(squiggleOffset(travel: travel - 1.2, seed: seed) * fade)
        let y1 = baseY + CGFloat(squiggleOffset(travel: travel + 1.2, seed: seed) * fade)
        let clamped = min(rect.maxY - 8, max(rect.minY + 8, y))
        return (CGPoint(x: x, y: clamped), atan2(Double(y1 - y0), 2.4))
    }

    /// Independent 0..<1 noise so neighboring lanes do not share a wave pattern.
    private func hash(_ seed: Double, _ salt: Double) -> Double {
        var x = UInt64(bitPattern: Int64((seed * 10007).rounded()))
        var y = UInt64(bitPattern: Int64((salt * 10009).rounded()))
        x &+= 0x9E3779B97F4A7C15
        y &+= 0xBF58476D1CE4E5B9
        var z = x ^ (y &* 0x94D049BB133111EB)
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z % 1_000_003) / 1_000_003.0
    }

    private func uniqueSeed(lane: Int, cycle: Double, salt: Double) -> Double {
        hash(Double(lane) + salt * 19, cycle + 1) * 997 + salt * 13 + Double(lane) * 0.017
    }

    private struct BandRect: Identifiable, Equatable {
        let id: String
        let kind: WalkForecast.ChartWeather
        let rect: CGRect
    }

    /// Rounded sine tube. Amplitude eases in and out so joins stay smooth.
    private struct WavePath {
        var originX: CGFloat
        var endX: CGFloat
        var startY: CGFloat
        var endY: CGFloat
        var waves: Int
        var amplitude: CGFloat
        var length: Double
        var gap: Double
        var startUp: Bool

        func pose(atX x: CGFloat, band: CGRect) -> (point: CGPoint, angle: Double)? {
            let clampedX = min(endX, max(originX, x))
            let sample = offset(at: Double(clampedX - originX))
            let y = startY + CGFloat(sample.y)
            let ahead = offset(at: Double(min(endX, clampedX + 1) - originX))
            let angle = atan2(ahead.y - sample.y, 1)
            return (CGPoint(x: clampedX, y: y), angle)
        }

        private func offset(at local: Double) -> (y: Double, slope: Double) {
            let span = max(Double(endX - originX), 1)
            let train = Double(waves) * length + Double(max(waves - 1, 0)) * gap
            let sign = startUp ? -1.0 : 1.0
            var waveY = 0.0
            var cursor = 0.0
            for wave in 0..<waves {
                let waveEnd = cursor + length
                if local <= waveEnd {
                    let u = min(1, max(0, (local - cursor) / max(length, 0.001)))
                    let fade = trainEnvelope(local, train: train)
                    waveY = sign * Double(amplitude) * fade * sin(2 * Double.pi * u)
                    break
                }
                cursor = waveEnd
                if wave < waves - 1 {
                    let gapEnd = cursor + gap
                    if local <= gapEnd {
                        waveY = 0
                        break
                    }
                    cursor = gapEnd
                }
            }
            let after = max(0, local - train)
            let remain = max(span - train, 1)
            let t = min(1, after / remain)
            let blend = t * t * (3 - 2 * t)
            let y = waveY * (1 - blend) + Double(endY - startY) * blend
            return (y, 0)
        }

        /// Ease the whole wave train in and out so the tube starts and ends flat.
        private func trainEnvelope(_ local: Double, train: Double) -> Double {
            let edge = min(40, max(train * 0.24, 16))
            if local < edge {
                let t = local / edge
                return t * t * (3 - 2 * t)
            }
            if local > train - edge {
                let t = max(0, (train - local) / edge)
                return t * t * (3 - 2 * t)
            }
            return 1
        }
    }

    /// Path samples with cumulative length so dashes can sit at equal distances.
    private struct ArcPath {
        struct Sample {
            var param: Double
            var point: CGPoint
            var length: Double
        }

        var samples: [Sample]

        func length(at param: Double) -> Double {
            guard let first = samples.first, let last = samples.last else { return 0 }
            if param <= first.param { return first.length }
            if param >= last.param { return last.length }
            for index in 1..<samples.count {
                let left = samples[index - 1]
                let right = samples[index]
                if param <= right.param {
                    let span = max(right.param - left.param, 0.0001)
                    let t = (param - left.param) / span
                    return left.length + (right.length - left.length) * t
                }
            }
            return last.length
        }

        func pose(at length: Double) -> (point: CGPoint, angle: Double)? {
            guard let first = samples.first, let last = samples.last else { return nil }
            if length < first.length - 0.01 || length > last.length + 0.01 { return nil }
            if length <= first.length {
                return (first.point, angle(at: 0))
            }
            for index in 1..<samples.count {
                let left = samples[index - 1]
                let right = samples[index]
                if length <= right.length {
                    let span = max(right.length - left.length, 0.0001)
                    let t = (length - left.length) / span
                    let point = CGPoint(
                        x: left.point.x + (right.point.x - left.point.x) * CGFloat(t),
                        y: left.point.y + (right.point.y - left.point.y) * CGFloat(t)
                    )
                    return (point, angle(at: index))
                }
            }
            return (last.point, angle(at: samples.count - 1))
        }

        private func angle(at index: Int) -> Double {
            let left = samples[max(0, index - 1)].point
            let right = samples[min(samples.count - 1, index + 1)].point
            return atan2(Double(right.y - left.y), Double(right.x - left.x))
        }
    }
}

/// Advances wind travel from elapsed time so a speed change takes effect immediately.
/// Also remembers recent start heights so the next pass begins in a different area.
private final class WindClock {
    var phase = 0.0
    var last: TimeInterval?
    private var lastCycle: [Int: Double] = [:]
    private var lastRow: [Int: Int] = [:]
    private var recentRows: [Int] = []
    private let thirds = 3
    private var spawnDeadline = Date.distantPast
    private var finishUntil = Date.distantPast
    private var liveCycle: [Int: Double] = [:]

    init() {
        beginSpawnWindow()
    }

    var allowsAnimation: Bool {
        Date() < finishUntil
    }

    func beginSpawnWindow() {
        let start = Date()
        spawnDeadline = start.addingTimeInterval(6)
        // Leave enough time after the last start for every pill to leave the tube.
        finishUntil = start.addingTimeInterval(24)
        liveCycle = [:]
    }

    /// Remember cycles that started while new streams were still allowed.
    func note(lane: Int, cycle: Double, inFlight: Bool) {
        if Date() < spawnDeadline, inFlight {
            liveCycle[lane] = cycle
        }
    }

    /// After 6 seconds, only cycles that were already in flight may continue.
    func allows(lane: Int, cycle: Double, inFlight: Bool) -> Bool {
        if Date() < spawnDeadline { return true }
        guard let allowed = liveCycle[lane] else { return false }
        return inFlight && cycle <= allowed
    }

    func advance(time: TimeInterval, speed: Double) -> Double {
        if last == time { return phase }
        if let last {
            let dt = min(0.1, max(0, time - last))
            phase += dt * speed
        }
        last = time
        return phase
    }

    /// Keep continuing streams on their third, then give new starts a free third.
    /// A third is reused only after every third already has a stream.
    func assignRows(_ lanes: [(lane: Int, cycle: Double)]) -> [Int: Int] {
        var counts = Array(repeating: 0, count: thirds)
        var assigned: [Int: Int] = [:]
        var pending: [(lane: Int, cycle: Double)] = []

        for item in lanes {
            if lastCycle[item.lane] == item.cycle,
               let row = lastRow[item.lane],
               counts[row] == 0 {
                counts[row] += 1
                assigned[item.lane] = row
            } else {
                pending.append(item)
            }
        }

        for item in pending {
            let row = pickRow(lane: item.lane, cycle: item.cycle, counts: counts)
            counts[row] += 1
            assigned[item.lane] = row
            lastCycle[item.lane] = item.cycle
            lastRow[item.lane] = row
            recentRows.append(row)
            if recentRows.count > 9 {
                recentRows.removeFirst(recentRows.count - 9)
            }
        }
        return assigned
    }

    func spawnPoint(lane: Int, cycle: Double, row: Int, rect: CGRect) -> (point: CGPoint, row: Int) {
        let thirdH = rect.height / CGFloat(thirds)
        // Stay inside the chosen third, with a little inset from the third's edges.
        let jitterY = CGFloat(hash(Double(lane) + cycle, 7.7) - 0.5) * thirdH * 0.28
        let y = rect.minY + (CGFloat(row) + 0.5) * thirdH + jitterY
        let band = CGRect(
            x: rect.minX,
            y: rect.minY + CGFloat(row) * thirdH,
            width: rect.width,
            height: thirdH
        )
        return (
            CGPoint(
                x: rect.minX,
                y: min(band.maxY - 10, max(band.minY + 10, y))
            ),
            row
        )
    }

    private func pickRow(lane: Int, cycle: Double, counts: [Int]) -> Int {
        let previous = lastRow[lane]
        let preferred = preferredRow(lane: lane, cycle: cycle)
        let minCount = counts.min() ?? 0

        var row = preferred
        var bestScore = -1_000.0
        for offset in 0..<thirds {
            let candidate = (preferred + offset) % thirds
            // Only reuse a third after every third already has a stream.
            guard counts[candidate] == minCount else { continue }
            var score = 0.0
            if previous == candidate { score -= 30 }
            if recentRows.contains(candidate) { score -= 12 }
            score += rowDistance(candidate, counts: counts, previous: previous)
            if score > bestScore {
                row = candidate
                bestScore = score
            }
        }
        return row
    }

    private func preferredRow(lane: Int, cycle: Double) -> Int {
        let start = Int((hash(Double(lane) + 11, 2.4) * Double(thirds)).rounded(.down)) % thirds
        let raw = start + Int(cycle) + lane
        return ((raw % thirds) + thirds) % thirds
    }

    private func rowDistance(_ candidate: Int, counts: [Int], previous: Int?) -> Double {
        var blocked = counts.enumerated().compactMap { $0.element > 0 ? $0.offset : nil }
        if let previous { blocked.append(previous) }
        guard !blocked.isEmpty else { return 2 }
        return blocked.map { abs(Double(candidate - $0)) }.min() ?? 2
    }

    private func hash(_ seed: Double, _ salt: Double) -> Double {
        var x = UInt64(bitPattern: Int64((seed * 10007).rounded()))
        var y = UInt64(bitPattern: Int64((salt * 10009).rounded()))
        x &+= 0x9E3779B97F4A7C15
        y &+= 0xBF58476D1CE4E5B9
        var z = x ^ (y &* 0x94D049BB133111EB)
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z % 1_000_003) / 1_000_003.0
    }
}

enum WeatherSpeed {
    static let storageKey = "steps.weather.speed"
    static let snowKey = "steps.weather.snowSpeed"
    static let windKey = "steps.weather.windSpeed"
    static let windFrequencyKey = "steps.weather.windFrequency"
    static let windStreamKey = "steps.weather.windStreams"
    static let windLoopKey = "steps.weather.windLoops"
    static let loopSpeedKey = "steps.weather.loopSpeed"
    static let waveCountKey = "steps.weather.waveCount"
    static let waveHeightKey = "steps.weather.waveHeight"
    static let waveLengthKey = "steps.weather.waveLength"
    static let waveGapKey = "steps.weather.waveGap"
    static let defaultValue = 1.0
    static let windFrequencyDefault = 3.0
    static let minimum = 0.25
    static let maximum = 4.0
    static let step = 0.25
    static let windDefault = 100.0
    static let windMinimum = 10.0
    static let windMaximum = 100.0
    static let windStep = 10.0
    static let windStreamDefault = 1.0
    static let windStreamMinimum = 1.0
    static let windStreamMaximum = 8.0
    static let windStreamStep = 1.0
    static let windLoopDefault = 2.0
    static let windLoopMinimum = 0.0
    static let windLoopMaximum = 4.0
    static let windLoopStep = 1.0
    static let loopSpeedDefault = 3.25
    static let loopSpeedMinimum = 1.0
    static let loopSpeedMaximum = 4.0
    static let loopSpeedStep = 0.25
    static let waveCountDefault = 1.0
    static let waveCountMinimum = 1.0
    static let waveCountMaximum = 12.0
    static let waveCountStep = 1.0
    static let waveHeightDefault = 21.0
    static let waveHeightMinimum = 2.0
    static let waveHeightMaximum = 24.0
    static let waveHeightStep = 1.0
    static let waveLengthDefault = 210.0
    static let waveLengthMinimum = 24.0
    static let waveLengthMaximum = 210.0
    static let waveLengthStep = 4.0
    static let waveGapDefault = 4.0
    static let waveGapMinimum = 0.0
    static let waveGapMaximum = 80.0
    static let waveGapStep = 4.0

    static func stored(_ key: String) -> Double {
        let defaults = UserDefaults.standard
        if key == windKey {
            return storedWind()
        }
        if key == windStreamKey {
            return storedStreams()
        }
        if key == windLoopKey {
            return storedLoops()
        }
        if key == loopSpeedKey {
            return storedLoopSpeed()
        }
        if key == windFrequencyKey {
            return windFrequencyDefault
        }
        if key == waveCountKey {
            return waveCountDefault
        }
        if key == waveHeightKey {
            return waveHeightDefault
        }
        if key == waveLengthKey {
            return waveLengthDefault
        }
        if key == waveGapKey {
            return waveGapDefault
        }
        if defaults.object(forKey: key) != nil {
            return clamp(defaults.double(forKey: key))
        }
        if key != windFrequencyKey, defaults.object(forKey: storageKey) != nil {
            return clamp(defaults.double(forKey: storageKey))
        }
        return defaultValue
    }

    static func storedStreams() -> Double {
        windStreamDefault
    }

    static func resolvedStreams(_ value: Double) -> Double {
        if value < windStreamMinimum {
            return windStreamDefault
        }
        return clampStreams(value)
    }

    static func storedLoops() -> Double {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: windLoopKey) != nil {
            return resolvedLoops(defaults.double(forKey: windLoopKey))
        }
        return windLoopDefault
    }

    static func resolvedLoops(_ value: Double) -> Double {
        if value < windLoopMinimum {
            return windLoopDefault
        }
        return clampLoops(value)
    }

    static func storedLoopSpeed() -> Double {
        loopSpeedDefault
    }

    static func resolvedLoopSpeed(_ value: Double) -> Double {
        if value < loopSpeedMinimum {
            return loopSpeedDefault
        }
        return clampLoopSpeed(value)
    }

    static func storedWaveCount() -> Double {
        waveCountDefault
    }

    static func resolvedWaveCount(_ value: Double) -> Double {
        if value < waveCountMinimum {
            return waveCountDefault
        }
        return clampWaveCount(value)
    }

    static func storedWaveHeight() -> Double {
        waveHeightDefault
    }

    static func resolvedWaveHeight(_ value: Double) -> Double {
        if value < waveHeightMinimum {
            return waveHeightDefault
        }
        return clampWaveHeight(value)
    }

    static func storedWaveLength() -> Double {
        waveLengthDefault
    }

    static func resolvedWaveLength(_ value: Double) -> Double {
        if value < waveLengthMinimum {
            return waveLengthDefault
        }
        return clampWaveLength(value)
    }

    static func storedWaveGap() -> Double {
        waveGapDefault
    }

    static func resolvedWaveGap(_ value: Double) -> Double {
        if value < waveGapMinimum {
            return waveGapDefault
        }
        return clampWaveGap(value)
    }

    static func storedWind() -> Double {
        windDefault
    }

    static func resolvedWind(_ value: Double) -> Double {
        // Old wind speeds were 0.25×–4× multipliers.
        if value > 0, value < 5 {
            return clampWind(value * 10)
        }
        return clampWind(value)
    }

    static func clamp(_ value: Double) -> Double {
        min(maximum, max(minimum, value))
    }

    static func clampWind(_ value: Double) -> Double {
        let stepped = (value / windStep).rounded() * windStep
        return min(windMaximum, max(windMinimum, stepped))
    }

    static func clampStreams(_ value: Double) -> Double {
        min(windStreamMaximum, max(windStreamMinimum, value.rounded()))
    }

    static func clampLoops(_ value: Double) -> Double {
        min(windLoopMaximum, max(windLoopMinimum, value.rounded()))
    }

    static func clampLoopSpeed(_ value: Double) -> Double {
        let stepped = (value / loopSpeedStep).rounded() * loopSpeedStep
        return min(loopSpeedMaximum, max(loopSpeedMinimum, stepped))
    }

    static func clampWaveCount(_ value: Double) -> Double {
        min(waveCountMaximum, max(waveCountMinimum, value.rounded()))
    }

    static func clampWaveHeight(_ value: Double) -> Double {
        let stepped = (value / waveHeightStep).rounded() * waveHeightStep
        return min(waveHeightMaximum, max(waveHeightMinimum, stepped))
    }

    static func clampWaveLength(_ value: Double) -> Double {
        let stepped = (value / waveLengthStep).rounded() * waveLengthStep
        return min(waveLengthMaximum, max(waveLengthMinimum, stepped))
    }

    /// Small heights need a long run, and every height needs enough length to stay smooth.
    static func minimumWaveLength(forHeight height: Double) -> Double {
        let resolved = resolvedWaveHeight(height)
        let span = waveHeightMaximum - waveHeightMinimum
        let smallness = span > 0 ? (waveHeightMaximum - resolved) / span : 0
        let stretched = waveLengthMinimum + smallness * (waveLengthMaximum - waveLengthMinimum)
        let gentle = resolved * 10
        return max(stretched, gentle)
    }

    static func clampWaveGap(_ value: Double) -> Double {
        let stepped = (value / waveGapStep).rounded() * waveGapStep
        return min(waveGapMaximum, max(waveGapMinimum, stepped))
    }
}
