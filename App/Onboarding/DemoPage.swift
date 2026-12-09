import SwiftUI
import UIKit

/// Not in onboarding since 1.6.0; kept for later (see `AppRoute.guided`).
/// A 16.5 s demo on a mini phone (a landscape iPad on an iPad with room for
/// it), each beat held a moment. It plays twice, then holds the last frame.
/// Reduce Motion: the six beats as still frames, a tap apiece.
struct DemoPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var large = LargeScreen()
    let nav: OnboardingNav

    /// The page's content width once measured; until then an iPad assumes it fits.
    @State private var width: CGFloat?

    /// The iPad stage only on an iPad with room for it; an iPhone always shows the phone.
    private var device: DemoDevice {
        guard large.isOn, UIDevice.current.userInterfaceIdiom == .pad else { return .phone }
        return (width ?? .infinity) >= DemoStage.outerWidth(.pad) ? .pad : .phone
    }

    var body: some View {
        OnboardingPage(nav: nav, title: "How to start monitoring") {
            Group {
                if reduceMotion {
                    DemoStills(device: device)
                } else {
                    DemoPlayer(device: device)
                }
            }
            // A new device is a new stage and a fresh run.
            .id(device)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
        } footer: {
            Button("Continue", action: nav.next)
                .buttonStyle(SunButtonStyle())
        }
    }
}

private struct DemoPlayer: View {
    let device: DemoDevice

    @State private var run = 0
    @State private var beat = 0
    @State private var holding = false
    @State private var replays = 0

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 18) {
                let tracks = DemoTimeline.tracks(device)
                KeyframeAnimator(initialValue: DemoFrame(), trigger: run) { [device] frame in
                    DemoStage(frame: frame, device: device)
                } keyframes: { now in
                    KeyframeTrack(\.fingerX) { Self.play(\.fingerX, tracks, from: now) }
                    KeyframeTrack(\.fingerY) { Self.play(\.fingerY, tracks, from: now) }
                    KeyframeTrack(\.finger) { Self.play(\.finger, tracks, from: now) }
                    KeyframeTrack(\.press) { Self.play(\.press, tracks, from: now) }
                    KeyframeTrack(\.ripple) { Self.play(\.ripple, tracks, from: now) }
                    KeyframeTrack(\.shield) { Self.play(\.shield, tracks, from: now) }
                    KeyframeTrack(\.banner) { Self.play(\.banner, tracks, from: now) }
                    KeyframeTrack(\.ownApp) { Self.play(\.ownApp, tracks, from: now) }
                    KeyframeTrack(\.prompt) { Self.play(\.prompt, tracks, from: now) }
                    KeyframeTrack(\.rec) { Self.play(\.rec, tracks, from: now) }
                    KeyframeTrack(\.swipe) { Self.play(\.swipe, tracks, from: now) }
                    KeyframeTrack(\.lock) { Self.play(\.lock, tracks, from: now) }
                    KeyframeTrack(\.home) { Self.play(\.home, tracks, from: now) }
                    KeyframeTrack(\.off) { Self.play(\.off, tracks, from: now) }
                    KeyframeTrack(\.chip) { Self.play(\.chip, tracks, from: now) }
                }
                DemoCaption(beat: beat)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DemoTimeline.summary)

            Button {
                replays += 1
            } label: {
                Label("Replay", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
            .opacity(holding ? 1 : 0)
            .disabled(!holding)
            .accessibilityHidden(!holding)
        }
        .task(id: replays) { await playTwice() }
    }

    /// Restarts the keyframes each loop and steps the caption against absolute
    /// deadlines from the loop's start, so the caption keeps time with them.
    private func playTwice() async {
        holding = false
        let clock = ContinuousClock()
        for _ in 0..<2 {
            let start = clock.now
            run += 1
            for (index, beat) in DemoTimeline.beats.enumerated() {
                do { try await clock.sleep(until: start + .seconds(beat.start)) } catch { return }
                withAnimation(.smooth) { self.beat = index }
            }
            do { try await clock.sleep(until: start + .seconds(DemoTimeline.loopSeconds)) } catch { return }
        }
        withAnimation(.smooth) { holding = true }
    }

    /// Springs, or jumps, through the track's steps (see `DemoTimeline.steps`).
    @KeyframeTrackContentBuilder<Double>
    nonisolated private static func play(
        _ path: WritableKeyPath<DemoFrame, Double>,
        _ tracks: [WritableKeyPath<DemoFrame, Double>: DemoTimeline.Track],
        from now: DemoFrame
    ) -> some KeyframeTrackContent<Double> {
        // ponytail: force unwrap; the harness asserts every DemoFrame field has a track on each device.
        let track = tracks[path]!
        let spring = Self.spring(for: track.feel)
        for step in DemoTimeline.steps(track, from: now[keyPath: path]) {
            if let seconds = step.seconds {
                SpringKeyframe(step.to, duration: seconds, spring: spring)
            } else {
                MoveKeyframe(step.to)
            }
        }
    }

    /// The pre-v1.4.1 springs, slowed by the timeline's pace.
    nonisolated private static func spring(for feel: DemoTimeline.Feel) -> Spring {
        let pace = DemoTimeline.pace
        switch feel {
        case .snappy: return .snappy(duration: 0.4 * pace)
        case .smooth: return .smooth(duration: 0.35 * pace)
        case .tap: return .snappy(duration: 0.16 * pace)
        case .ripple: return .smooth(duration: 0.5 * pace)
        }
    }
}

/// Reduce Motion: one still per beat. A tap crossfades to the next.
private struct DemoStills: View {
    let device: DemoDevice

    @State private var page = 0

    var body: some View {
        let count = DemoTimeline.beats.count
        Button {
            withAnimation(.smooth) { page = (page + 1) % count }
        } label: {
            VStack(spacing: 18) {
                ZStack {
                    DemoStage(frame: DemoTimeline.still(page, on: device), device: device)
                        .id(page)
                        .transition(.opacity)
                }
                DemoCaption(beat: page)
                HStack(spacing: 6) {
                    ForEach(0..<count, id: \.self) { index in
                        Circle()
                            .fill(index == page ? Theme.accent : Color.primary.opacity(0.15))
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DemoTimeline.beats[page].caption)
        .accessibilityValue("\(page + 1) of \(count)")
        .accessibilityHint("Shows the next step")
    }
}

private struct DemoCaption: View {
    let beat: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Text(DemoTimeline.beats[beat].caption)
                .font(.headline)
                .multilineTextAlignment(.center)
                .id(beat)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
        }
        .frame(maxWidth: .infinity)
    }
}
