import SwiftUI

/// Page 1: the first-launch intro. The sun rises over golden hills, beams fan
/// out, birds lift off, and a flat white "sunshine" floats down to hover over
/// the sun. A tap before Begin appears settles it; Reduce Motion starts settled
/// and still.
struct WelcomeView: View {
    let onStart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var skippedAt: Double?
    /// Once everything has landed only the beams and the bob move, slowly, so the
    /// timeline drops to 30 fps.
    @State private var settled = false

    var body: some View {
        Group {
            if reduceMotion {
                scene(IntroTimeline.final)
            } else {
                TimelineView(.animation(minimumInterval: settled ? 1.0 / 30 : nil)) { context in
                    scene(IntroTimeline.frame(at: context.date.timeIntervalSince(start), skippedAt: skippedAt))
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: skip)
                .task(id: skippedAt) { await settle() }
                // The sunrise starts on first frame, not when a slow launch built the view.
                .onAppear { start = .now }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        // Immersive intro. The scene owns its palette: dark tokens here only, never
        // the window's scheme (that flashes the next screen during the route fade).
        .statusBarHidden()
        .environment(\.colorScheme, .dark)
    }

    private func scene(_ f: IntroFrame) -> some View {
        ZStack {
            SunriseScene(frame: f)
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let scale = IntroTimeline.textScale(width: w, height: h)
                let taglineY: CGFloat = h * IntroTimeline.titleY + IntroTimeline.taglineGap(width: w, height: h)
                Text("sunshine")
                    .font(.system(size: IntroTimeline.titleSize(width: w, height: h), weight: .semibold, design: .rounded))
                    .kerning(1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(Color.white)
                    .opacity(f.titleFade)
                    .position(x: w / 2, y: h * IntroTimeline.titleY + f.bob - IntroTimeline.titleDrop * (1 - f.title))
                    .accessibilityAddTraits(.isHeader)
                Text("let the light in")
                    .font(scale > 1 ? .title.weight(.medium) : .title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 24)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .opacity(f.tagline)
                    .position(x: w / 2, y: taglineY + 10 * (1 - f.tagline))
            }
            .ignoresSafeArea()
            VStack {
                Spacer()
                Button("Begin", action: onStart)
                    .buttonStyle(SunButtonStyle())
                    .readableColumn(Theme.buttonColumn)
                    .opacity(f.button)
                    .offset(y: 8 * (1 - f.button))
                    // Until it shows, a tap there skips like anywhere else.
                    .allowsHitTesting(f.button > 0.5)
                    .accessibilityHidden(f.button < 0.5)
            }
            .padding(24)
        }
    }

    private func skip() {
        let t = Date.now.timeIntervalSince(start)
        guard skippedAt == nil, t < IntroTimeline.skipUntil else { return }
        skippedAt = t
    }

    /// Waits for the last beat (or the skip) to land, then lowers the frame rate.
    private func settle() async {
        let done = skippedAt.map { $0 + IntroTimeline.skipSeconds } ?? IntroTimeline.length
        let wait = done - Date.now.timeIntervalSince(start)
        if wait > 0 {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
        settled = true
    }
}
