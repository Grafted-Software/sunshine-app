import AVFoundation
import SwiftUI
import UIKit

/// The guide in Safari setup's first step: a 12-second film of the switches being turned on, again and again, with each
/// part's words under it. The steps that float over Settings lie behind it, in the same place. They show in its stead
/// from Open Settings on, and always with Reduce Motion or with videos set not to play by themselves.
struct SafariGuide: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    let floating: FloatingSteps
    @State private var part = 0

    /// The film's parts: the second each starts at, and its words.
    fileprivate static let parts: [(start: Double, words: LocalizedStringKey)] = [
        (0, "Tap **Sunshine**"),
        (1.85, "Turn on **Allow Extension**"),
        (4.25, "Turn on **Allow in Private Browsing**"),
        (6.65, "Tap **All Websites**, then **Allow**")
    ]

    var body: some View {
        let dark = colorScheme == .dark
        let plays = !reduceMotion && UIAccessibility.isVideoAutoplayEnabled
        VStack(spacing: 10) {
            ZStack {
                StepsLayer(view: floating.view)
                if plays {
                    SafariFilm(dark: dark, plays: scenePhase == .active && !floating.isUp, part: $part)
                        .id(dark)
                        .opacity(floating.isUp ? 0 : 1)
                }
            }
            .aspectRatio(1.5, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if plays {
                // All of them, one showing, so the page keeps its height.
                ZStack {
                    ForEach(Self.parts.indices, id: \.self) { index in
                        let shows = index == part && !floating.isUp
                        Text(Self.parts[index].words)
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
            await floating.prepare([.safari, .safariByHand], dark: dark)
        }
        .onDisappear {
            floating.close()
        }
    }
}

extension StepsCard {
    /// From Safari's list of extensions, where Open Settings leads.
    static let safari = StepsCard(steps: [
        Step(icon: "sun.max.fill", words: "Tap **Sunshine**"),
        Step(icon: "switch.2", words: "Turn on **Allow Extension**"),
        Step(icon: "switch.2", words: "Turn on **Private Browsing**"),
        Step(icon: "globe", words: "**All Websites** → **Allow**"),
        Step(icon: "arrow.uturn.backward", words: "Reopen **Sunshine**")
    ])

    /// From Sunshine's own page in Settings, when iOS won't open that list.
    static let safariByHand = StepsCard(steps: [
        Step(icon: "safari.fill", words: "Back → Safari → **Extensions**")
    ] + safari.steps)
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
