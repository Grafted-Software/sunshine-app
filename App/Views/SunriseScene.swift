import SwiftUI

/// The intro's golden-hour scene, drawn in one Canvas from an `IntroFrame`:
/// sky, sun, beams, four hills with haze between them, and the birds. Gradient
/// fills only, no blur filters, so a frame is a handful of GPU fills. It owns its
/// palette, the same in light and dark, with the warm tints taken from Theme.accent.
struct SunriseScene: View {
    let frame: IntroFrame

    var body: some View {
        // Linear float rendering: smooth golden-hour gradients on large iPad
        // displays, where 8-bit rendering bands. Not .extendedLinear (1.5.3): it
        // let the additive bloom push the disc past 1.0, and the EDR tone mapping
        // of those out-of-range values posterized the sun on iPad.
        Canvas(opaque: true, colorMode: .linear) { context, size in
            Self.draw(frame, in: &context, size: size)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: Palette

    private static func rgb(_ red: Double, _ green: Double, _ blue: Double) -> Color {
        Color(red: red, green: green, blue: blue)
    }

    private static let gold = Theme.accent.mix(with: .white, by: 0.45)
    private static let light = Theme.accent.mix(with: .white, by: 0.65) // beams and bloom
    private static let sunCore = rgb(1.0, 0.97, 0.9)
    private static let sunRim = Theme.accent.mix(with: rgb(1.0, 0.97, 0.9), by: 0.4)
    private static let dawn = rgb(0.3, 0.32, 0.4) // cools the hills before the sun is up
    private static let bird = rgb(0.16, 0.09, 0.11)

    private static let dawnSky = Gradient(stops: [
        .init(color: rgb(0.17, 0.19, 0.27), location: 0),
        .init(color: rgb(0.31, 0.34, 0.43), location: 0.35),
        .init(color: rgb(0.52, 0.53, 0.59), location: 0.55),
        .init(color: rgb(0.68, 0.65, 0.66), location: 0.63),
    ])
    // Dusky at the top, so the warm white title and the light status bar read on it.
    private static let goldenSky = Gradient(stops: [
        .init(color: rgb(0.24, 0.2, 0.34), location: 0),
        .init(color: rgb(0.47, 0.3, 0.4), location: 0.28),
        .init(color: rgb(0.72, 0.42, 0.38), location: 0.42),
        .init(color: Theme.accent.mix(with: rgb(0.85, 0.45, 0.35), by: 0.35), location: 0.54),
        .init(color: gold, location: 0.62),
    ])

    /// Far to near: hazy peach to deep plum, each lighter at its ridge.
    private static let hills: [(top: Color, bottom: Color)] = [
        (rgb(0.9, 0.63, 0.48), rgb(0.82, 0.52, 0.42)),
        (rgb(0.7, 0.43, 0.38), rgb(0.58, 0.33, 0.31)),
        (rgb(0.45, 0.25, 0.25), rgb(0.33, 0.18, 0.19)),
        (rgb(0.22, 0.12, 0.13), rgb(0.12, 0.07, 0.08)),
    ]
    /// Warm mist above each nearer ridge.
    private static let haze = [0.3, 0.22, 0.14]

    /// Twelve rays around the sun: angle (radians, 0 is right), half width,
    /// strength, and a breathing period. Those pointing down fade out, so about
    /// eight fan over the sky and terrain at a time.
    private static let rays: [(angle: Double, width: Double, strength: Double, period: Double)] = [
        (0.0, 0.05, 0.8, 7), (0.55, 0.035, 0.6, 9), (1.02, 0.06, 1, 6.5),
        (1.6, 0.04, 0.7, 8), (2.08, 0.055, 0.9, 10), (2.6, 0.03, 0.6, 7.5),
        (3.14, 0.05, 0.85, 9.5), (3.7, 0.065, 1, 6), (4.19, 0.04, 0.75, 8.5),
        (4.71, 0.05, 0.9, 11), (5.2, 0.035, 0.65, 7), (5.76, 0.06, 0.95, 9),
    ]
    private static let turn = 2 * Double.pi / 200 // radians a second: one turn in 200 s

    // MARK: Drawing

    private static func draw(_ f: IntroFrame, in context: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let full = Path(CGRect(origin: .zero, size: size))
        let top = CGPoint(x: 0, y: 0)
        let bottom = CGPoint(x: 0, y: h)

        // Sky: dawn, then golden hour over it as the sun warms the scene.
        context.fill(full, with: .linearGradient(dawnSky, startPoint: top, endPoint: bottom))
        context.opacity = f.warmth
        context.fill(full, with: .linearGradient(goldenSky, startPoint: top, endPoint: bottom))
        context.opacity = 1

        let radius = min(0.12 * w, IntroTimeline.sunMaxRadius * h)
        let sunY = IntroTimeline.sunStartY + (IntroTimeline.sunRestY - IntroTimeline.sunStartY) * f.sun
        let sun = CGPoint(x: IntroTimeline.sunX * w, y: sunY * h)
        let shine = 0.35 + 0.65 * f.sun

        // A wide, flat glow along the horizon.
        var horizon = context
        horizon.translateBy(x: sun.x, y: IntroTimeline.ridge(0, IntroTimeline.sunX) * h)
        // Flatter on a wide screen, so landscape keeps the phone's low band of glow.
        horizon.scaleBy(x: 1, y: 0.45 * min(1, h / w / 1.7))
        let reach = w * 0.95
        horizon.fill(
            circle(.zero, reach),
            with: .radialGradient(
                Gradient(colors: [gold.opacity(0.55 * f.warmth), gold.opacity(0)]),
                center: .zero, startRadius: 0, endRadius: reach
            )
        )

        var additive = context
        additive.blendMode = .plusLighter

        // The sun: one additive bloom, then the disc, orange low down and whiter
        // as it rises. Both use many eased stops, so the falloff stays smooth when
        // it's interpolated in linear light and stretched over a 13" display.
        let bloom = radius * 3.2
        additive.fill(
            circle(sun, bloom),
            with: .radialGradient(
                Gradient(stops: (0...12).map { i in
                    let t = Double(i) / 12
                    return .init(color: light.opacity(0.5 * shine * pow(1 - t, 2.2)), location: t)
                }),
                center: sun, startRadius: radius * 0.8, endRadius: bloom
            )
        )
        let core = sunCore.mix(with: Theme.accent, by: 0.5 * (1 - f.sun))
        context.fill(
            circle(sun, radius * 1.06),
            with: .radialGradient(discGradient(core), center: sun, startRadius: 0, endRadius: radius * 1.06)
        )

        // Hills far to near, mist between them; the beams fall over the far two.
        for layer in 0..<IntroTimeline.hillCount {
            drawHill(layer, f, in: &context, size: size)
            if layer == 1 {
                drawBeams(f, from: sun, radius: radius, in: &additive, size: size)
            }
        }

        // Birds, in front of everything.
        guard f.birds > 0 else { return }
        for pose in IntroTimeline.birds(at: f.time) {
            let s = 0.022 * min(w, h) * pose.scale // half the wingspan; the short side, so landscape birds aren't giants
            let p = CGPoint(x: pose.x * w, y: pose.y * h)
            let tip = -pose.flap * s * 0.55
            var wings = Path()
            wings.move(to: CGPoint(x: p.x - s, y: p.y + tip))
            wings.addQuadCurve(to: CGPoint(x: p.x, y: p.y + s * 0.12), control: CGPoint(x: p.x - s * 0.45, y: p.y - s * 0.3 + tip * 0.35))
            wings.addQuadCurve(to: CGPoint(x: p.x + s, y: p.y + tip), control: CGPoint(x: p.x + s * 0.45, y: p.y - s * 0.3 + tip * 0.35))
            context.stroke(
                wings,
                with: .color(bird.opacity(pose.opacity * f.birds)),
                style: StrokeStyle(lineWidth: max(1, 1.6 * pose.scale), lineCap: .round, lineJoin: .round)
            )
        }
    }

    private static func drawHill(_ layer: Int, _ f: IntroFrame, in context: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        var ridge = Path()
        var highest = h
        for step in 0...48 {
            let x = Double(step) / 48
            let point = CGPoint(x: x * w, y: IntroTimeline.ridge(layer, x) * h)
            highest = min(highest, point.y)
            if step == 0 { ridge.move(to: point) } else { ridge.addLine(to: point) }
        }
        var body = ridge
        body.addLine(to: CGPoint(x: w, y: h))
        body.addLine(to: CGPoint(x: 0, y: h))
        body.closeSubpath()

        let cool = 0.5 * (1 - f.warmth)
        let colors = hills[layer]
        context.fill(body, with: .linearGradient(
            Gradient(colors: [colors.top.mix(with: dawn, by: cool), colors.bottom.mix(with: dawn, by: cool)]),
            startPoint: CGPoint(x: 0, y: highest), endPoint: CGPoint(x: 0, y: h)
        ))
        // Backlit rim along the ridge.
        context.stroke(ridge, with: .color(gold.opacity((layer == 3 ? 0.18 : 0.32) * f.warmth)), lineWidth: 1)

        guard layer < haze.count else { return }
        let base = IntroTimeline.ridge(layer + 1, 0.5) * h
        let mist = gold.opacity(haze[layer] * (0.4 + 0.6 * f.warmth))
        context.fill(
            Path(CGRect(x: 0, y: base - 0.08 * h, width: w, height: h - base + 0.08 * h)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: mist.opacity(0), location: 0),
                    .init(color: mist, location: 0.35),
                    .init(color: mist, location: 1),
                ]),
                startPoint: CGPoint(x: 0, y: base - 0.08 * h), endPoint: CGPoint(x: 0, y: base + 0.08 * h)
            )
        )
    }

    /// Soft, low-opacity wedges from the sun, each three nested widths so the
    /// edges feather without a blur. They turn slowly and breathe.
    private static func drawBeams(_ f: IntroFrame, from sun: CGPoint, radius: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        guard f.beams > 0 else { return }
        let reach = hypot(size.width, size.height) * (0.35 + 0.65 * f.beams)
        for (index, ray) in rays.enumerated() {
            let angle = ray.angle + f.time * turn
            let up = -sin(angle) // 1 pointing straight up
            let facing = min(1, max(0, (up + 0.3) / 0.6))
            let breath = 0.7 + 0.3 * sin(2 * .pi * f.time / ray.period + Double(index))
            let alpha = 0.11 * ray.strength * f.beams * facing * breath
            guard alpha > 0.002 else { continue }
            for (scale, share) in [(1.0, 0.4), (0.55, 0.35), (0.25, 0.25)] {
                let half = ray.width * scale
                var wedge = Path()
                // Each ray starts at the disc's edge, so it reads as coming from
                // behind the sun rather than across its face.
                wedge.move(to: CGPoint(x: sun.x + radius * cos(angle - half), y: sun.y + radius * sin(angle - half)))
                wedge.addLine(to: CGPoint(x: sun.x + reach * cos(angle - half), y: sun.y + reach * sin(angle - half)))
                wedge.addLine(to: CGPoint(x: sun.x + reach * cos(angle + half), y: sun.y + reach * sin(angle + half)))
                wedge.addLine(to: CGPoint(x: sun.x + radius * cos(angle + half), y: sun.y + radius * sin(angle + half)))
                wedge.closeSubpath()
                context.fill(wedge, with: .radialGradient(
                    Gradient(colors: [light.opacity(alpha * share), light.opacity(0)]),
                    center: sun, startRadius: radius, endRadius: reach
                ))
            }
        }
    }

    /// A solid core to 55% of the radius, an eased blend to the amber rim by 90%,
    /// then a short eased fade at the edge, so the limb is crisp but not stepped.
    private static func discGradient(_ core: Color) -> Gradient {
        func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        var stops: [Gradient.Stop] = [.init(color: core, location: 0)]
        for i in 0...6 {
            let t = Double(i) / 6
            stops.append(.init(color: core.mix(with: sunRim, by: ease(t)), location: 0.55 + 0.35 * t))
        }
        for i in 1...4 {
            let t = Double(i) / 4
            stops.append(.init(color: sunRim.opacity(1 - ease(t)), location: 0.9 + 0.1 * t))
        }
        return Gradient(stops: stops)
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}
