import AVFoundation
import SwiftUI
import UIKit

/// The guide in Safari setup's first step: a 12-second film of the switches being turned on, again and again, with each
/// part's words under it. With Reduce Motion, or with videos set not to play by themselves, a list of the steps. What
/// floats over Settings lies behind it, and shows in its stead from Open Settings on.
struct SafariGuide: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    let floating: FloatingSteps
    @State private var part = 0

    /// The film's parts: the second each starts at, and its step.
    fileprivate static let parts: [(start: Double, step: StepsList.Step)] = [
        (0, .init(icon: "sun.max.fill", words: "Tap **Sunshine**")),
        (1.85, .init(icon: "switch.2", words: "Turn on **Allow Extension**")),
        (4.25, .init(icon: "switch.2", words: "Turn on **Allow in Private Browsing**")),
        (6.65, .init(icon: "globe", words: "Tap **All Websites**, then **Allow**"))
    ]

    var body: some View {
        let dark = colorScheme == .dark
        let plays = !reduceMotion && UIAccessibility.isVideoAutoplayEnabled
        VStack(spacing: 10) {
            Group {
                if plays {
                    SafariFilm(dark: dark, plays: scenePhase == .active && !floating.isUp, part: $part)
                        .id(dark)
                        .aspectRatio(1.5, contentMode: .fit)
                } else {
                    StepsList(steps: Self.parts.map(\.step))
                        .font(.subheadline)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card)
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
                    ForEach(Self.parts.indices, id: \.self) { index in
                        let shows = index == part && !floating.isUp
                        Text(Self.parts[index].step.words)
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
        .accessibilityLabel("In Safari's settings, tap Sunshine. Turn on Allow Extension and Allow in Private Browsing. Tap All Websites, then Allow.")
        .task(id: dark) {
            await floating.prepare(dark: dark)
        }
        .onDisappear {
            floating.close()
        }
    }
}

/// What floats over Settings: two steps at a time, in few words, and then the way back. iOS opens the window 3/4 as wide
/// as an iPhone's screen and at least 96 points high, in the corner where a floating video was last left. So the cards
/// are flat, to lie on as little of Settings as they can, and all of one shape, or the window would change its own.
struct StepsCard: View {
    static let size = CGSize(width: 300, height: 112)

    let card: FloatingSteps.Card

    var body: some View {
        Group {
            switch card {
            case .turnOn:
                StepsList(steps: [
                    .init(icon: "sun.max.fill", words: "Tap **Sunshine**"),
                    .init(icon: "switch.2", words: "Turn on **Allow Extension**")
                ])
            case .rest:
                StepsList(steps: [
                    .init(icon: "switch.2", words: "Turn on **Private Browsing**"),
                    .init(icon: "globe", words: "**All Websites** → **Allow**")
                ])
            case .byHand:
                StepsList(steps: [
                    .init(icon: "safari.fill", words: "Back → Safari → **Extensions**"),
                    .init(icon: "sun.max.fill", words: "**Sunshine** → **Allow Extension**")
                ])
            case .back:
                wayBack
            }
        }
        .font(.system(size: 17, design: .rounded))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 18)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        .background(card == .back ? Theme.accent : Theme.card)
    }

    /// The window has a button back to the app of its own, at the top right, which shows after a tap on the window. So the
    /// arrow leads there, to a drawing of it in the same place: its middle is 26 points in on the screen, about 28 here.
    private var wayBack: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Return to **Sunshine**")
                    .font(.system(size: 20, design: .rounded))
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .fontWeight(.bold)
                Image(systemName: "pip.exit")
                    .frame(width: 34, height: 34)
                    .background(Theme.ink.opacity(0.14), in: Circle())
            }
            .frame(height: 34)
            .padding(.trailing, -7)
            Text("once **Private Browsing** and **All Websites** are on")
                .font(.system(size: 14, design: .rounded))
                .lineLimit(2)
        }
        .padding(.top, 11)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Theme.ink)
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
private struct SafariFilm: UIViewRepresentable {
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
        guard let film = Bundle.main.url(forResource: dark ? "SafariGuideDark" : "SafariGuide", withExtension: "mp4") else {
            return view
        }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: film))
        let part = $part
        context.coordinator.observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { time in
            MainActor.assumeIsolated {
                let now = SafariGuide.parts.lastIndex { $0.start <= time.seconds } ?? 0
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
