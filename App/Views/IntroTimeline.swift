import Foundation

/// One instant of the Welcome intro. Fractions run from 0 (hidden, resting) to
/// 1 (shown, done); `title` is a spring, so it overshoots a hair before settling.
struct IntroFrame: Equatable {
    var sun = 0.0 // 0 behind the far hill, 1 risen
    var warmth = 0.0 // dawn blue-gray to golden hour
    var beams = 0.0
    var title = 0.0 // the float down
    var titleFade = 0.0
    var tagline = 0.0
    var button = 0.0
    var bobAmount = 0.0
    var bob = 0.0 // points, from `bobAmount` and the clock
    var birds = 1.0 // the flock's opacity; it fades out on a skip
    var time = 0.0 // seconds; beams turn and birds fly on it
}

/// The intro as data: the spec's beats, the curves through them, and the scene's
/// layout in unit space (0...1 of the screen's width and height). Foundation-only,
/// so the harness checks it, and Reduce Motion and tap-to-skip land on the same
/// final frame the animation does.
enum IntroTimeline {
    // The spec table, in seconds.
    static let sunRise = 0.0...2.0
    static let beamsFan = 1.2...3.0
    static let birdsFly = 1.8...3.9 // out of frame well before `length`
    static let titleFloat = 2.2...3.4
    static let taglineIn = 3.4...4.0
    static let buttonIn = 4.0...4.5
    static let length = buttonIn.upperBound

    /// Taps skip until Begin starts fading in; the skip settles over this long.
    static let skipUntil = buttonIn.lowerBound
    static let skipSeconds = 0.35

    static let bobPoints = 3.0
    static let bobPeriod = 5.0
    static let titleDrop = 70.0 // points above its rest

    // Layout. The sun's radius is at most `sunMaxRadius` of the height.
    static let sunX = 0.5
    static let sunMaxRadius = 0.07
    static let sunStartY = 0.7 // its top under the far valley (0.615)
    static let sunRestY = 0.57 // its bottom tucked behind it
    static let titleY = 0.355
    static let taglineY = 0.415
    static let titlePoints = 60.0 // every iPhone in portrait

    /// How much larger the title and tagline draw: 1 on every iPhone; up to 1.6
    /// on an iPad, bounded by the height so a landscape iPad keeps them clear of the sun.
    static func textScale(width: Double, height: Double) -> Double {
        min(1.6, max(1, min(width / 500, height / 880)))
    }

    /// The title's size in points: `titlePoints` × `textScale`, and at most 0.11
    /// of the height, so a short landscape window (an iPhone on its side, a
    /// Stage Manager strip) shrinks it rather than crowding the sun.
    static func titleSize(width: Double, height: Double) -> Double {
        min(titlePoints * textScale(width: width, height: height), 0.11 * height)
    }

    /// Points from the title's center down to the tagline's. Portrait keeps the
    /// unit layout (0.06 of the height); landscape also keeps it at least 0.85 of
    /// the title's size, so they never touch.
    static func taglineGap(width: Double, height: Double) -> Double {
        let gap = (taglineY - titleY) * height
        guard width > height else { return gap }
        return max(gap, 0.85 * titleSize(width: width, height: height))
    }

    /// The settled scene: Reduce Motion's still and where a skip lands.
    static let final = IntroFrame(
        sun: 1, warmth: 1, beams: 1, title: 1, titleFade: 1, tagline: 1, button: 1,
        bobAmount: 1, time: length
    )

    static func frame(at t: Double) -> IntroFrame {
        guard t < length else { return settled(final, at: t) }
        var f = IntroFrame()
        f.sun = spring(t - sunRise.lowerBound, duration: 1.8)
        f.warmth = spring(t - sunRise.lowerBound, duration: 2.0)
        f.beams = spring(t - beamsFan.lowerBound, duration: 1.6)
        f.title = spring(t - titleFloat.lowerBound, duration: 0.9, bounce: 0.2)
        f.titleFade = easeOut(progress(t, titleFloat.lowerBound...titleFloat.lowerBound + 0.7))
        f.tagline = easeOut(progress(t, taglineIn))
        f.button = easeOut(progress(t, buttonIn))
        f.bobAmount = easeOut(progress(t, titleFloat.upperBound...titleFloat.upperBound + 1))
        return settled(f, at: t)
    }

    /// After a tap at `skippedAt`, every value eases from where it was to `final`,
    /// and the flock fades. The clock keeps running, so nothing jumps.
    static func frame(at t: Double, skippedAt: Double?) -> IntroFrame {
        guard let s = skippedAt, s < length else { return frame(at: t) }
        let k = easeOut(progress(t, s...s + skipSeconds))
        let from = frame(at: s)
        var f = final
        for path in mixed {
            f[keyPath: path] = from[keyPath: path] + (final[keyPath: path] - from[keyPath: path]) * k
        }
        f.birds = 1 - k
        return settled(f, at: t)
    }

    private static let mixed: [WritableKeyPath<IntroFrame, Double>] = [
        \.sun, \.warmth, \.beams, \.title, \.titleFade, \.tagline, \.button, \.bobAmount,
    ]

    private static func settled(_ frame: IntroFrame, at t: Double) -> IntroFrame {
        var f = frame
        f.time = t
        f.bob = bobPoints * f.bobAmount * sin(2 * .pi * (t - titleFloat.upperBound) / bobPeriod)
        return f
    }

    // MARK: Terrain

    /// Four hill ridges, far (0) to near (3): a base height, a tilt, two gentle
    /// sines and a knoll. The far one dips at the middle, a valley for the sun; the
    /// near one rises to a knoll on the left, where the birds sit against the light.
    private static let hills: [(base: Double, tilt: Double, waves: [(amp: Double, freq: Double, phase: Double)], knoll: (height: Double, x: Double, width: Double))] = [
        (0.598, 0, [(0.012, 1, -.pi / 2), (0.005, 2.3, 1.0)], (0, 0, 1)),
        (0.668, 0.02, [(0.016, 0.85, 2.2), (0.007, 2.4, 0.4)], (0, 0, 1)),
        (0.745, -0.06, [(0.018, 0.75, 4.0), (0.008, 2.1, 1.3)], (0, 0, 1)),
        (0.875, -0.02, [(0.01, 1.2, 0.9), (0.005, 2.9, 2.4)], (0.14, 0.1, 0.36)),
    ]
    static let hillCount = hills.count

    /// The ridge's height (fraction of the screen, down) at `x`.
    static func ridge(_ layer: Int, _ x: Double) -> Double {
        let hill = hills[layer]
        let knoll = hill.knoll.height * exp(-pow((x - hill.knoll.x) / hill.knoll.width, 2))
        return hill.waves.reduce(hill.base + hill.tilt * (x - 0.5) - knoll) {
            $0 + $1.amp * sin(2 * .pi * $1.freq * x + $1.phase)
        }
    }

    // MARK: Birds

    struct BirdPose: Equatable {
        let x: Double
        let y: Double
        let scale: Double // shrinks as it flies away
        let flap: Double // -1...1, wing tips down to up
        let opacity: Double
    }

    /// Six birds lift off the knoll, staggered, and arc up and out to the left
    /// over the golden horizon, clear of the title and the sun.
    private static let flock: [(x: Double, endX: Double, endY: Double)] = [
        (0.07, -0.14, 0.42), (0.12, -0.12, 0.49), (0.16, -0.17, 0.38),
        (0.21, -0.11, 0.53), (0.25, -0.16, 0.45), (0.3, -0.13, 0.34),
    ]
    static let birdCount = flock.count
    static let birdStagger = 0.08
    static let birdFlight = birdsFly.upperBound - birdsFly.lowerBound - birdStagger * Double(flock.count - 1)

    /// The flock's poses at `t`: only the birds in the air.
    static func birds(at t: Double) -> [BirdPose] {
        flock.indices.compactMap { bird(at: t, $0) }
    }

    static func bird(at t: Double, _ index: Int) -> BirdPose? {
        let start = birdsFly.lowerBound + birdStagger * Double(index)
        let p = (t - start) / birdFlight
        guard p >= 0, p < 1 else { return nil }
        let b = flock[index]
        let y0 = ridge(3, b.x) - 0.004
        // A quadratic arc: up first, then away to the left. The spring starts from
        // rest, like a takeoff, and is still moving as the bird leaves the frame.
        let cx = b.x + 0.02, cy = y0 - 0.2
        let u = spring(p * birdFlight, duration: 1.65)
        let x = (1 - u) * (1 - u) * b.x + 2 * u * (1 - u) * cx + u * u * b.endX
        let y = (1 - u) * (1 - u) * y0 + 2 * u * (1 - u) * cy + u * u * b.endY
        return BirdPose(
            x: x,
            y: y,
            scale: 1 - 0.4 * u,
            flap: sin(2 * .pi * 3.6 * (t - start) + Double(index) * 1.3),
            opacity: min(1, p / 0.1)
        )
    }

    // MARK: Curves

    /// `Spring(duration:bounce:)`'s step response from rest, 0 at `t <= 0`.
    static func spring(_ t: Double, duration: Double, bounce: Double = 0) -> Double {
        guard t > 0 else { return 0 }
        let omega = 2 * .pi / duration
        let zeta = 1 - bounce
        guard zeta < 1 else { return 1 - (1 + omega * t) * exp(-omega * t) }
        let damped = omega * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * omega * t) * (cos(damped * t) + zeta * omega / damped * sin(damped * t))
    }

    static func easeOut(_ p: Double) -> Double {
        1 - pow(1 - p, 3)
    }

    static func progress(_ t: Double, _ window: ClosedRange<Double>) -> Double {
        min(1, max(0, (t - window.lowerBound) / (window.upperBound - window.lowerBound)))
    }
}
