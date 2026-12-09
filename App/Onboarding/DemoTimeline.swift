import Foundation

/// One instant of page 8's demo stage. Positions are points on the device's mini
/// screen (`DemoDevice.width` × `height`); every other field runs from 0 (hidden,
/// resting) to 1 (shown, done).
struct DemoFrame: Equatable {
    var fingerX = 112.0
    var fingerY = 150.0
    var finger = 0.0 // the finger dot's opacity
    var press = 0.0
    var ripple = 1.0 // 0 at a tap, springs out to 1
    var shield = 0.0
    var banner = 0.0
    var ownApp = 0.0 // this app's screen, opened from the banner
    var prompt = 0.0 // the screen-share prompt, a centered card
    var rec = 0.0 // the red pill, and the swipe-back arrow
    var swipe = 0.0 // the blocked app slides in from the left
    var lock = 0.0
    var home = 0.0
    var off = 0.0
    var chip = 0.0
}

/// The mini device the demo plays on: an iPhone, or (regular width) a landscape
/// iPad. Each has its own screen size and finger targets; the beats, captions
/// and timing are the same.
enum DemoDevice: CaseIterable {
    case phone, pad

    struct Point: Equatable {
        let x: Double
        let y: Double
    }

    /// Where the finger rests and lands. They match DemoStage's layout.
    struct Targets {
        let rest: Point // before the first tap
        let blockedApp: Point
        let startMonitoring: Point // the block screen's Start
        let banner: Point
        let startBroadcast: Point // on the centered share card
        let swipe: (from: Double, to: Double, y: Double) // along the bottom edge
        let homeIn: Point // where it reappears over Home
        let homeRing: Point
    }

    var width: Double { self == .phone ? 158 : 560 }
    var height: Double { self == .phone ? 344 : 420 }

    var targets: Targets {
        switch self {
        case .phone:
            return Targets(
                rest: Point(x: 112, y: 150),
                blockedApp: Point(x: 98, y: 97),
                startMonitoring: Point(x: 79, y: 301),
                banner: Point(x: 79, y: 43),
                startBroadcast: Point(x: 79, y: 206),
                swipe: (from: 46, to: 118, y: 338),
                homeIn: Point(x: 110, y: 220),
                homeRing: Point(x: 79, y: 148)
            )
        case .pad:
            // 6 × 3 icon grid on an 80 × 72 pitch from (80, 78); the blocked app is
            // row 2, column 3. Start sits 105.5 shield-points (scale 560/1366) above
            // the bottom, as on the phone. The share card is 200 × 150, centered.
            return Targets(
                rest: Point(x: 300, y: 210),
                blockedApp: Point(x: 240, y: 150),
                startMonitoring: Point(x: 280, y: 377),
                banner: Point(x: 280, y: 37),
                startBroadcast: Point(x: 280, y: 249),
                swipe: (from: 200, to: 360, y: 414),
                homeIn: Point(x: 330, y: 260),
                homeRing: Point(x: 280, y: 170)
            )
        }
    }
}

/// The demo as data: the spec's six beats and when each part of the stage moves.
/// Foundation-only, so the harness checks it, and Reduce Motion's stills read the
/// same poses the animation passes through.
enum DemoTimeline {
    struct Beat {
        let start: Double
        let end: Double
        let caption: String
    }

    /// The choreography below is written on a 5 s motion clock. Played back, motion
    /// runs `pace` times slower, and each beat ends with a `hold`-second still.
    static let pace = 1.5
    static let hold = 1.5
    private static let motion: [(end: Double, caption: String)] = [
        (0.8, "Open a blocked app"),
        (1.6, "Start monitoring"),
        (2.5, "Confirm"),
        (3.4, "Swipe back"),
        (4.2, "Locking stops it"),
        (5.0, "Off tells partners"),
    ]

    /// Motion-clock seconds to playback seconds. A cue on a beat's boundary
    /// belongs to the next beat, so it lands after that beat's hold.
    static func time(_ motionSeconds: Double) -> Double {
        let holds = motion.filter { $0.end <= motionSeconds }.count
        return motionSeconds * pace + Double(holds) * hold
    }

    /// Each beat's `end` includes its hold.
    static let beats = motion.indices.map { index in
        Beat(
            start: index == 0 ? 0 : time(motion[index - 1].end),
            end: time(motion[index].end),
            caption: motion[index].caption
        )
    }

    static let loopSeconds = beats.last!.end

    /// The stage's one accessibility label.
    static let summary = beats.map(\.caption).joined(separator: ", ")

    /// At `at` seconds, spring to `to`. With `from`, jump there first: resets
    /// hidden under another layer, and each tap's ripple.
    struct Cue {
        let at: Double
        let to: Double
        var from: Double? = nil
    }

    /// Which spring a track uses; DemoPage maps these to SwiftUI springs.
    enum Feel { case snappy, smooth, tap, ripple }

    struct Track {
        let feel: Feel
        let cues: [Cue]
    }

    private static let taps = [0.35, 1.15, 1.85, 2.38, 4.55]

    /// Every track in playback seconds (see `time`), per device.
    static func tracks(_ device: DemoDevice) -> [WritableKeyPath<DemoFrame, Double>: Track] {
        playback[device]!
    }

    private static let playback = Dictionary(uniqueKeysWithValues: DemoDevice.allCases.map { device in
        (device, choreography(device).mapValues { track in
            Track(feel: track.feel, cues: track.cues.map { Cue(at: time($0.at), to: $0.to, from: $0.from) })
        })
    })

    /// The tracks on the motion clock. Before a track's first cue it holds whatever
    /// was showing, so a replay starts under the Home layer that ended the last
    /// loop, while it fades out.
    private static func choreography(_ device: DemoDevice) -> [WritableKeyPath<DemoFrame, Double>: Track] {
        let spot = device.targets
        return [
            \.fingerX: Track(feel: .smooth, cues: [
                Cue(at: 0, to: spot.rest.x, from: spot.rest.x),
                Cue(at: 0.05, to: spot.blockedApp.x),
                Cue(at: 0.8, to: spot.startMonitoring.x),
                Cue(at: 1.6, to: spot.banner.x),
                Cue(at: 2.0, to: spot.startBroadcast.x),
                Cue(at: 2.55, to: spot.swipe.from),
                Cue(at: 2.92, to: spot.swipe.to),
                Cue(at: 4.22, to: spot.homeIn.x, from: spot.homeIn.x),
                Cue(at: 4.28, to: spot.homeRing.x),
            ]),
            \.fingerY: Track(feel: .smooth, cues: [
                Cue(at: 0, to: spot.rest.y, from: spot.rest.y),
                Cue(at: 0.05, to: spot.blockedApp.y),
                Cue(at: 0.8, to: spot.startMonitoring.y),
                Cue(at: 1.6, to: spot.banner.y),
                Cue(at: 2.0, to: spot.startBroadcast.y),
                Cue(at: 2.55, to: spot.swipe.y),
                Cue(at: 4.22, to: spot.homeIn.y, from: spot.homeIn.y),
                Cue(at: 4.28, to: spot.homeRing.y),
            ]),
            \.finger: Track(feel: .smooth, cues: [
                Cue(at: 0, to: 1, from: 0),
                Cue(at: 3.25, to: 0),
                Cue(at: 4.22, to: 1),
                Cue(at: 4.8, to: 0),
            ]),
            // Down 0.1 s before each tap, up on it; held down along the bottom bar.
            \.press: Track(feel: .tap, cues: ([
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 2.85, to: 1),
                Cue(at: 3.2, to: 0),
            ] + taps.flatMap { tap -> [Cue] in [
                Cue(at: tap - 0.1, to: 1),
                Cue(at: tap, to: 0),
            ] }).sorted { $0.at < $1.at }),
            \.ripple: Track(feel: .ripple, cues: [Cue(at: 0, to: 1, from: 1)] + taps.map {
                Cue(at: $0, to: 1, from: 0)
            }),
            \.shield: Track(feel: .snappy, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 0.45, to: 1),
                Cue(at: 2.45, to: 0, from: 0), // under this app's screen; the blocked app opens later
                Cue(at: 3.85, to: 1, from: 1), // while the screen is dark
            ]),
            \.banner: Track(feel: .snappy, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 1.25, to: 1),
                Cue(at: 1.9, to: 0),
            ]),
            \.ownApp: Track(feel: .snappy, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 1.9, to: 1),
                Cue(at: 3.85, to: 0, from: 0),
            ]),
            \.prompt: Track(feel: .smooth, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 2.0, to: 1),
                Cue(at: 2.5, to: 0), // held through Confirm's hold, like the system's countdown
            ]),
            \.rec: Track(feel: .snappy, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 2.55, to: 1),
                Cue(at: 3.5, to: 0), // fades as the lock stops sharing; the island is drawn above the dark layer
            ]),
            \.swipe: Track(feel: .smooth, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 2.95, to: 1),
                Cue(at: 3.85, to: 0, from: 0),
            ]),
            \.lock: Track(feel: .smooth, cues: [
                Cue(at: 0, to: 0, from: 0),
                Cue(at: 3.45, to: 1),
                Cue(at: 3.95, to: 0),
            ]),
            \.home: Track(feel: .snappy, cues: [
                Cue(at: 0, to: 0),
                Cue(at: 4.2, to: 1),
            ]),
            \.off: Track(feel: .snappy, cues: [
                Cue(at: 0.5, to: 0, from: 0), // once Home has faded out
                Cue(at: 4.58, to: 1),
            ]),
            \.chip: Track(feel: .snappy, cues: [
                Cue(at: 0.5, to: 0, from: 0),
                Cue(at: 4.65, to: 1),
            ]),
        ]
    }

    /// One keyframe: spring to `to` over `seconds`, or jump there when nil.
    struct Step: Equatable {
        let to: Double
        let seconds: Double?
    }

    /// A track as keyframes: hold `now` until the first cue, then cue to cue,
    /// each cue lasting until the next and the last until the loop's end.
    static func steps(_ track: Track, from now: Double) -> [Step] {
        let first = track.cues.first?.at ?? loopSeconds
        var steps = [Step(to: now, seconds: first > 0 ? first : nil)]
        for (index, cue) in track.cues.enumerated() {
            let next = index + 1 < track.cues.count ? track.cues[index + 1].at : loopSeconds
            if let from = cue.from {
                steps.append(Step(to: from, seconds: nil))
            }
            steps.append(Step(to: cue.to, seconds: next - cue.at))
        }
        return steps
    }

    /// The pose each track has settled toward at `t`.
    static func frame(at t: Double, on device: DemoDevice) -> DemoFrame {
        var frame = DemoFrame()
        for (path, track) in tracks(device) {
            if let cue = track.cues.last(where: { $0.at <= t }) {
                frame[keyPath: path] = cue.to
            }
        }
        return frame
    }

    /// Reduce Motion's still for a beat: its closing pose, without the finger.
    static func still(_ beat: Int, on device: DemoDevice) -> DemoFrame {
        var frame = frame(at: beats[beat].end - 0.05, on: device)
        frame.finger = 0
        return frame
    }
}
