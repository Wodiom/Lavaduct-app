import Combine
import SwiftUI

/// The converting card's centerpiece: the extension's tile in the middle and
/// the parts it's made of (manifest, scripts, images, styles, pages, build)
/// orbiting on flattened ellipses with depth. As each stage completes, parts
/// spiral in and are absorbed; the tile bumps and its glow flares. While
/// finishing, the rest cascade in, the finished tile holds for a beat, then
/// `onComplete` fires once.
struct ConversionOrbit: View {
    /// How many parts the stages so far have absorbed (0…6).
    var absorbed: Int
    var icon: NSImage?
    /// The run finished: absorb the rest, then call `onComplete` once.
    var finishing = false
    var onComplete: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each part's absorption start (reference-date seconds); nil while it orbits.
    @State private var absorbStart: [TimeInterval?] = Array(repeating: nil, count: Satellite.all.count)
    @State private var didComplete = false

    private let ticker = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    private let stageWidth: CGFloat = 250
    private let stageHeight: CGFloat = 150
    private let tileSize: CGFloat = 60
    private let absorbDuration: TimeInterval = 0.7

    private struct Satellite {
        let symbol: String
        let rx: CGFloat
        let ry: CGFloat
        let speed: Double
        let theta0: Double
        let tilt: Double

        // Pairs absorbed around the same time share a speed and start π
        // apart, so the last few stay spread out instead of clumping.
        static let all: [Satellite] = [
            .init(symbol: "doc.text",           rx: 84, ry: 26, speed: 0.55, theta0: 0.0,  tilt: -0.15),
            .init(symbol: "curlybraces",        rx: 74, ry: 32, speed: 0.70, theta0: 2.1,  tilt:  0.20),
            .init(symbol: "photo",              rx: 92, ry: 22, speed: 0.50, theta0: 1.2,  tilt:  0.05),
            .init(symbol: "paintbrush.pointed", rx: 68, ry: 28, speed: 0.50, theta0: 4.34, tilt: -0.15),
            .init(symbol: "globe",              rx: 80, ry: 30, speed: 0.58, theta0: 0.6,  tilt:  0.12),
            .init(symbol: "gearshape",          rx: 90, ry: 24, speed: 0.58, theta0: 3.74, tilt: -0.08),
        ]
    }

    private var targetAbsorbed: Int { finishing ? Satellite.all.count : min(absorbed, Satellite.all.count) }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                glow(t)
                ForEach(Array(Satellite.all.enumerated()), id: \.offset) { index, satellite in
                    satelliteView(index, satellite, t)
                }
                tile(t).zIndex(1)
            }
        }
        .frame(width: stageWidth, height: stageHeight)
        .onReceive(ticker) { _ in tick() }
        .onAppear { tick() }
        .accessibilityHidden(true)
    }

    private func progress(_ index: Int, _ t: TimeInterval) -> Double {
        guard let start = absorbStart[index] else { return 0 }
        if reduceMotion { return 1 }
        return min(max((t - start) / absorbDuration, 0), 1)
    }

    @ViewBuilder
    private func satelliteView(_ index: Int, _ sat: Satellite, _ t: TimeInterval) -> some View {
        let s = progress(index, t)
        if s < 1 {
            // Suck-in: the radius collapses with an ease-in while the angle speeds up.
            let pull = s * s
            let theta = sat.theta0 + (reduceMotion ? 0 : t * sat.speed) + s * 3.5
            let r = 1 - pull
            let ox = CGFloat(cos(theta)) * sat.rx * r
            let oy = CGFloat(sin(theta)) * sat.ry * r
            let x = ox * CGFloat(cos(sat.tilt)) - oy * CGFloat(sin(sat.tilt))
            let y = ox * CGFloat(sin(sat.tilt)) + oy * CGFloat(cos(sat.tilt))
            // Depth: +sin(theta) is the near side of the orbit.
            let front = (sin(theta) + 1) / 2
            let scale = (0.78 + 0.28 * front) * (1 - 0.5 * pull)
            let fade = s > 0.7 ? 1 - (s - 0.7) / 0.3 : 1
            ZStack {
                Circle().fill(Theme.Colors.surfaceElevated)
                Image(systemName: sat.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.Colors.primary)
            }
            .frame(width: 24, height: 24)
            .overlay(Circle().strokeBorder(Theme.Colors.hairline, lineWidth: 1))
            .scaleEffect(CGFloat(scale))
            .opacity((0.55 + 0.45 * front) * fade)
            .position(x: stageWidth / 2 + x, y: stageHeight / 2 + y)
            .zIndex(front > 0.5 ? 2 : 0)
        }
    }

    /// The swallow bump: a decaying spike right after each absorption lands.
    private func pulse(_ t: TimeInterval) -> Double {
        absorbStart.compactMap { $0 }.reduce(0) { acc, start in
            let dt = t - (start + absorbDuration)
            guard dt > 0, dt < 1 else { return acc }
            return acc + exp(-dt / 0.22)
        }
    }

    private func glow(_ t: TimeInterval) -> some View {
        let swallowed = absorbStart.compactMap { $0 }.count
        return Circle()
            .fill(Theme.Colors.primary.opacity(min(0.05 + 0.012 * Double(swallowed) + 0.12 * pulse(t), 0.28)))
            .frame(width: tileSize + 8, height: tileSize + 8)
            .blur(radius: 16)
    }

    private func tile(_ t: TimeInterval) -> some View {
        ExtensionTile(image: icon)
            .scaleEffect(1 + 0.06 * min(pulse(t), 1.4))
    }

    /// Starts every absorption the stage (or the finishing race) says is due,
    /// staggered so simultaneous ones cascade. After the last lands, holds
    /// the finished tile for a beat before `onComplete`.
    private func tick() {
        let now = Date().timeIntervalSinceReferenceDate
        var delay: TimeInterval = 0
        for index in 0..<targetAbsorbed where absorbStart[index] == nil {
            absorbStart[index] = now + delay
            delay += 0.18
        }
        if finishing, !didComplete, absorbStart.allSatisfy({ $0 != nil }),
           let last = absorbStart.compactMap({ $0 }).max(), now > last + absorbDuration + 1.5 {
            didComplete = true
            onComplete?()
        }
    }
}

/// A slim glass track with a green fill that models real work (ProgressModel).
struct GlassProgressBar: View {
    /// Where the real work is, 0…1.
    var fraction: Double
    var finishing = false

    @State private var shown: Double = 0
    private let ticker = Timer.publish(every: ProgressModel.tick, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Colors.hairline)
                Capsule()
                    .fill(Theme.Colors.accentGreen)
                    .frame(width: max(6, proxy.size.width * shown))
            }
        }
        .frame(height: 6)
        .onAppear { shown = fraction }
        .onReceive(ticker) { _ in shown = ProgressModel.next(shown, fraction: fraction, finishing: finishing) }
        .accessibilityElement()
        .accessibilityLabel("Conversion progress")
        .accessibilityValue("\(Int(shown * 100)) percent")
    }
}
