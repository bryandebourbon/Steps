import SwiftUI
import SceneKit

struct AwardViewer: View {
    let badge: WalkingBadge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var paused = false
    @State private var flips = 0

    var body: some View {
        let history = badge.history
        let earned = history.count > 0
        VStack(spacing: 10) {
            Text(badge.title).font(.title2.bold()).minimumScaleFactor(0.65).lineLimit(1)
            Label(earned ? "Earned" : "Locked", systemImage: earned ? "checkmark.seal.fill" : "lock.fill")
                .accessibilityLabel(history.description)
                .font(.subheadline.bold()).foregroundStyle(earned ? badge.artwork.top : Color.gray)
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                MedalScene(badge: badge, history: history, paused: paused || reduceMotion,
                           active: phase == .active, reduced: reduceMotion, flips: flips)
                    .id(history)
                    .frame(width: side, height: side)
                    .background(RadialGradient(colors: [badge.artwork.bottom.opacity(earned ? 0.34 : 0.1), .clear],
                                               center: .center, startRadius: 0, endRadius: side / 2))
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .accessibilityHidden(true)
            }
            Text("Drag to rotate").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 24) {
                if !reduceMotion {
                    Button { paused.toggle() } label: {
                        Label(paused ? "Spin" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                    }
                }
                Button { paused = true; flips += 1 } label: {
                    Label("Flip", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            Text(badge.rule).font(.subheadline).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MedalFace: View {
    let badge: WalkingBadge
    let history: BadgeHistory
    private var earned: Bool { history.count > 0 }
    let back: Bool

    var body: some View {
        let art = badge.artwork
        let gold = Color(red: 1, green: 0.85, blue: 0.52)
        ZStack {
            Circle().fill(RadialGradient(colors: [art.bottom, Color(white: 0.07)], center: .topLeading,
                                         startRadius: 0, endRadius: 460))
            Circle().stroke(gold, lineWidth: 3).padding(13)
            Circle().stroke(gold.opacity(0.6), style: StrokeStyle(lineWidth: 6, dash: [2, 8])).padding(23)
            if back {
                VStack(spacing: 8) {
                    Image(systemName: earned ? "trophy.fill" : "lock.fill")
                        .font(.system(size: 33))
                    Text(badge.title)
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if earned {
                        Text("×" + history.count.formatted())
                            .font(.system(size: 58, weight: .black, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.55)
                        if history.firstDay != nil {
                            Text(history.dateLabel.uppercased())
                                .font(.system(size: 15, weight: .bold)).tracking(2)
                        }
                        Text(history.dateText)
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(width: 208)
                    } else {
                        Text("STEPS WITH FRIENDS").font(.system(size: 13, weight: .bold)).tracking(2)
                    }
                }
                .foregroundStyle(gold).frame(width: 260).shadow(color: .black, radius: 2, y: 3)
            } else {
                BadgeSeal(sides: art.sides)
                    .fill(LinearGradient(colors: [art.top, art.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(BadgeSeal(sides: art.sides).stroke(.white, style: StrokeStyle(lineWidth: 7, lineJoin: .round)))
                    .padding(47).shadow(color: .black.opacity(0.7), radius: 7, y: 7)
                Image(systemName: art.symbol).resizable().scaledToFit()
                    .frame(width: 155, height: 145).foregroundStyle(art.ink)
                    .shadow(color: .black.opacity(0.48), radius: 3, y: 6)
                Image(systemName: "sparkle").font(.system(size: 38)).foregroundStyle(.white).offset(x: 78, y: -78)
            }
        }
        .frame(width: 400, height: 400)
        .saturation(earned ? 1 : 0.08)
        .brightness(earned ? 0 : -0.22)
    }
}

private struct MedalScene: UIViewRepresentable {
    let badge: WalkingBadge
    let history: BadgeHistory
    private var earned: Bool { history.count > 0 }
    let paused: Bool
    let active: Bool
    let reduced: Bool
    let flips: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        let scene = SCNScene()
        let root = scene.rootNode
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.13
        camera.position.z = 5
        root.addChildNode(camera)
        view.pointOfView = camera
        func light(_ type: SCNLight.LightType, _ position: SCNVector3, _ intensity: CGFloat) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.position = position
            if type != .ambient { node.look(at: SCNVector3Zero) }
            root.addChildNode(node)
        }
        light(.ambient, SCNVector3Zero, 460)
        light(.directional, SCNVector3(-3, 4, 5), 850)
        light(.directional, SCNVector3(3, -1, -4), 700)
        let coin = context.coordinator.coin
        root.addChildNode(coin)
        let gold = SCNMaterial()
        gold.lightingModel = .blinn
        gold.diffuse.contents = earned ? UIColor(red: 0.92, green: 0.7, blue: 0.26, alpha: 1) : UIColor.gray
        gold.specular.contents = UIColor.white
        gold.shininess = 0.42
        let cylinder = SCNCylinder(radius: 1, height: 0.16)
        cylinder.radialSegmentCount = 96
        cylinder.materials = [gold]
        let edge = SCNNode(geometry: cylinder)
        edge.eulerAngles.x = .pi / 2
        coin.addChildNode(edge)
        let grooves = SCNNode()
        let rib = SCNBox(width: 0.018, height: 0.022, length: 0.13, chamferRadius: 0.004)
        rib.materials = [gold]
        for i in 0..<96 {
            let angle = Float(i) * .pi / 48
            let ridge = SCNNode(geometry: rib)
            ridge.position = SCNVector3(cos(angle), sin(angle), 0)
            ridge.eulerAngles.z = angle
            grooves.addChildNode(ridge)
        }
        coin.addChildNode(grooves.flattenedClone())
        for back in [false, true] {
            let sign: Float = back ? -1 : 1
            let rim = SCNTorus(ringRadius: 0.985, pipeRadius: 0.025)
            rim.ringSegmentCount = 96
            rim.materials = [gold]
            let lip = SCNNode(geometry: rim)
            lip.eulerAngles.x = .pi / 2
            lip.position.z = sign * 0.08
            coin.addChildNode(lip)
            let renderer = ImageRenderer(content: MedalFace(badge: badge, history: history, back: back))
            renderer.scale = 2
            let face = SCNPlane(width: 1.96, height: 1.96)
            face.cornerRadius = 0.98
            face.cornerSegmentCount = 24
            let surface = SCNMaterial()
            surface.diffuse.contents = renderer.uiImage
            surface.lightingModel = .blinn
            surface.specular.contents = UIColor(white: 0.32, alpha: 1)
            face.materials = [surface]
            let side = SCNNode(geometry: face)
            side.position.z = sign * 0.082
            if back { side.eulerAngles.y = .pi }
            coin.addChildNode(side)
        }
        view.scene = scene
        context.coordinator.start(view, flips: flips)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.link?.invalidate()
        coordinator.link = nil
        view.scene = nil
    }

    @MainActor final class Coordinator: NSObject {
        let coin = SCNNode()
        var link: CADisplayLink?
        private var pitch: Float = 0.12
        private var yaw: Float = 0
        private var speed = SIMD2<Float>.zero
        private var dragging = false
        private var paused = false
        private var active = true
        private var reduced = false
        private var flips = 0
        private var previous: CFTimeInterval = 0

        func start(_ view: SCNView, flips: Int) {
            self.flips = flips
            coin.eulerAngles.x = pitch
            let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
            view.addGestureRecognizer(pan)
            let clock = CADisplayLink(target: self, selector: #selector(tick(_:)))
            clock.preferredFramesPerSecond = 60
            clock.add(to: .main, forMode: .common)
            link = clock
        }

        func update(_ configuration: MedalScene) {
            paused = configuration.paused
            active = configuration.active
            reduced = configuration.reduced
            if paused { speed = .zero }
            if flips != configuration.flips {
                flips = configuration.flips
                let front = cos(yaw) * cos(pitch) >= 0
                let target: Float = front ? .pi : 0
                let turn = Float.pi * 2
                yaw = target + ((yaw - target) / turn).rounded(.toNearestOrEven) * turn
                pitch = 0
                SCNTransaction.begin()
                SCNTransaction.animationDuration = reduced ? 0 : 0.45
                coin.eulerAngles = SCNVector3(pitch, yaw, 0)
                SCNTransaction.commit()
            }
            link?.isPaused = !active || paused || dragging
        }

        @objc private func drag(_ pan: UIPanGestureRecognizer) {
            let delta = pan.translation(in: pan.view)
            pan.setTranslation(.zero, in: pan.view)
            dragging = pan.state == .began || pan.state == .changed
            pitch += Float(delta.y) * 0.018
            yaw += Float(delta.x) * 0.018
            let velocity = pan.velocity(in: pan.view)
            speed = reduced ? .zero : SIMD2(max(-5, min(5, Float(velocity.y) * 0.018)),
                                            max(-5, min(5, Float(velocity.x) * 0.018)))
            coin.eulerAngles = SCNVector3(pitch, yaw, 0)
            link?.isPaused = !active || dragging || paused
        }

        @objc private func tick(_ clock: CADisplayLink) {
            let dt = Float(min(clock.timestamp - previous, 0.04))
            previous = clock.timestamp
            pitch += speed.x * dt
            yaw += (speed.y + 0.5) * dt
            speed *= exp(-3 * dt)
            coin.eulerAngles = SCNVector3(pitch, yaw, 0)
        }
    }
}
