import AVFoundation
import SwiftUI
import UIKit

/// The guide in a setup step: a short film of what to tap, again and again, with each part's words under it. With Reduce
/// Motion, or with videos set not to play by themselves, a list of the steps. What floats over Settings or Shortcuts lies
/// behind it, and shows in its stead from the step's button on.
struct SetupGuide: View {
    struct Film {
        /// Its file, with "Dark" after the name for the dark one.
        let name: String
        /// The second each part starts at, and its step.
        let parts: [(start: Double, step: StepsList.Step)]
        /// For VoiceOver.
        let words: LocalizedStringKey

        static let safari = Film(name: "SafariGuide", parts: [
            (0, .init(icon: "sun.max.fill", words: "Tap **Sunshine**")),
            (1.85, .init(icon: "switch.2", words: "Turn on **Allow Extension**")),
            (4.25, .init(icon: "switch.2", words: "Turn on **Allow in Private Browsing**")),
            (6.65, .init(icon: "globe", words: "Tap **All Websites**, then **Allow**"))
        ], words: "In Safari's settings, tap Sunshine. Turn on Allow Extension and Allow in Private Browsing. Tap All Websites, then Allow.")

        static let shortcut = Film(name: "ShortcutGuide", parts: [
            (0, .init(icon: "plus", words: "Tap **Add Shortcut**")),
            (2.35, .init(icon: "arrow.uturn.backward", words: "Return to **Sunshine**"))
        ], words: "In Shortcuts, tap Add Shortcut. Then return to Sunshine.")

        static let automation = Film(name: "AutomationGuide", parts: [
            (0, .init(icon: "switch.2", words: "Turn on **Start Sunshine**")),
            (2.35, .init(icon: "arrow.uturn.backward", words: "Return to **Sunshine**"))
        ], words: "In Shortcuts, turn on the switch next to Start Sunshine. Then return to Sunshine.")
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    let film: Film
    let floating: FloatingSteps
    @State private var part = 0

    var body: some View {
        let dark = colorScheme == .dark
        let plays = !reduceMotion && UIAccessibility.isVideoAutoplayEnabled
        VStack(spacing: 10) {
            Group {
                if plays {
                    FilmLoop(film: film, dark: dark, plays: scenePhase == .active && !floating.isUp, part: $part)
                        .id(dark)
                        .aspectRatio(1.5, contentMode: .fit)
                } else {
                    StepsList(steps: film.parts.map(\.step))
                        .font(.subheadline)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.background)
                }
            }
            .opacity(floating.isUp ? 0 : 1)
            .background {
                StepsLayer(view: floating.view)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if plays {
                // All of them, one showing, so the page keeps its height.
                ZStack {
                    ForEach(film.parts.indices, id: \.self) { index in
                        let shows = index == part && !floating.isUp
                        Text(film.parts[index].step.words)
                            .multilineTextAlignment(.center)
                            .opacity(shows ? 1 : 0)
                            // One is gone before the next comes: over each other they can't be read.
                            .animation(shows ? .easeIn(duration: 0.2).delay(0.15) : .easeOut(duration: 0.15), value: shows)
                    }
                }
                .font(.subheadline)
            }
        }
        .animation(.easeOut(duration: 0.2), value: floating.isUp)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(film.words)
        .task(id: dark) {
            await floating.prepare(dark: dark)
        }
        .onDisappear {
            floating.close()
        }
    }
}

/// What floats over Settings and Shortcuts: two steps at a time, in few words, and the way back. iOS opens the window
/// 3/4 as wide as an iPhone's screen and at least 96 points high, in the corner where a floating video was last left. So
/// the cards are flat, to lie on as little as they can, and all of one shape, or the window would change its own.
struct StepsCard: View {
    static let size = CGSize(width: 300, height: 112)

    let card: FloatingSteps.Card

    var body: some View {
        StepsList(steps: steps)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                wayBack
                    .foregroundStyle(Theme.accent)
                    .padding(.trailing, -7)
            }
            .font(.system(size: 17, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 18)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Theme.card)
    }

    /// The window has a button back to the app of its own, at the top right, which shows after a tap on the window. So an
    /// arrow leads there from "Return to Sunshine", to a drawing of it in the same place.
    @ViewBuilder
    private var wayBack: some View {
        let button = StepIcon(name: "pip.exit")
        switch card {
        case .turnOn, .rest, .byHand:
            EmptyView()
        case .back:
            HStack(spacing: 8) {
                Image(systemName: "arrow.right")
                    .fontWeight(.bold)
                button
            }
        case .add, .automation:
            VStack(alignment: .trailing, spacing: 6) {
                button
                ArrowUp()
                    .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 56, height: 21) // up from the middle of the second row
                    .padding(.trailing, 17 - ArrowUp.head) // to the middle of the button
            }
        }
    }

    private var steps: [StepsList.Step] {
        let back = StepsList.Step(icon: "arrow.uturn.backward", words: "Return to **Sunshine**")
        switch card {
        case .turnOn:
            return [
                .init(icon: "sun.max.fill", words: "Tap **Sunshine**"),
                .init(icon: "switch.2", words: "Turn on **Allow Extension**")
            ]
        case .rest:
            return [
                .init(icon: "switch.2", words: "Turn on **Private Browsing**"),
                .init(icon: "globe", words: "**All Websites** → **Allow**")
            ]
        case .back:
            return [back, .init(icon: "switch.2", words: "once all **three** are on")]
        case .byHand:
            return [
                .init(icon: "safari.fill", words: "Back → Safari → **Extensions**"),
                .init(icon: "sun.max.fill", words: "**Sunshine** → **Allow Extension**")
            ]
        case .add:
            return [.init(icon: "plus", words: "Tap **Add Shortcut**"), back]
        case .automation:
            return [.init(icon: "switch.2", words: "Turn on **Start Sunshine**"), back]
        }
    }
}

/// To the right, and around a corner up.
private struct ArrowUp: Shape {
    /// How far its point reaches down, and to each side.
    static let head: CGFloat = 5.5

    func path(in rect: CGRect) -> Path {
        let point = CGPoint(x: rect.maxX - Self.head, y: rect.minY)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: point.x, y: rect.maxY), tangent2End: point, radius: 9)
        path.addLine(to: point)
        path.move(to: CGPoint(x: point.x - Self.head, y: point.y + Self.head))
        path.addLine(to: point)
        path.addLine(to: CGPoint(x: point.x + Self.head, y: point.y + Self.head))
        return path
    }
}

/// The floating steps' own player, in the page.
private struct StepsLayer: UIViewRepresentable {
    let view: PlayerView

    func makeUIView(context: Context) -> PlayerView {
        view.backgroundColor = UIColor(Theme.card)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {}
}

/// The film, looping, without a sound. `part` follows it.
private struct FilmLoop: UIViewRepresentable {
    let film: SetupGuide.Film
    let dark: Bool
    let plays: Bool
    @Binding var part: Int

    final class Loop {
        var looper: AVPlayerLooper?
        var observer: Any?
    }

    func makeCoordinator() -> Loop {
        Loop()
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.backgroundColor = .systemGroupedBackground // the film's own, until its first picture
        view.playerLayer.videoGravity = .resizeAspectFill
        guard let url = Bundle.main.url(forResource: dark ? "\(film.name)Dark" : film.name, withExtension: "mp4") else {
            return view
        }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        let part = $part
        let starts = film.parts.map(\.start)
        context.coordinator.observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { time in
            MainActor.assumeIsolated {
                let now = starts.lastIndex { $0 <= time.seconds } ?? 0
                if part.wrappedValue != now {
                    part.wrappedValue = now
                }
            }
        }
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if plays {
            view.playerLayer.player?.play()
        } else {
            view.playerLayer.player?.pause()
        }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: Loop) {
        if let observer = coordinator.observer {
            view.playerLayer.player?.removeTimeObserver(observer)
        }
        view.playerLayer.player = nil
    }
}
