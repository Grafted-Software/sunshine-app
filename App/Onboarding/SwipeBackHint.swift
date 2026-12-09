import SwiftUI

/// Full-screen hint after a block-screen start: sharing is on, and a swipe along
/// the bottom bar returns to the app that was blocked. Shown by ContentView while
/// `ScreenCaptureManager.showSwipeBackHint` is set; it ends when the app backgrounds.
struct SwipeBackHint: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sweepSeconds = 2.2
    private static let arrowSize: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Text("Swipe right on the bottom bar to go back")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            arrow
                .frame(height: Self.arrowSize)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sunScreen()
        .accessibilityElement(children: .combine)
    }

    /// Sweeps left to right along the bottom edge. Reduce Motion: a static arrow.
    @ViewBuilder
    private var arrow: some View {
        if reduceMotion {
            glyph
        } else {
            GeometryReader { proxy in
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let linear = t.truncatingRemainder(dividingBy: Self.sweepSeconds) / Self.sweepSeconds
                    let eased = linear * linear * (3 - 2 * linear)
                    glyph
                        .offset(x: (proxy.size.width - Self.arrowSize) * eased)
                        // Fades in at the left edge and out at the right, so the loop has no seam.
                        .opacity(sin(linear * .pi))
                }
            }
        }
    }

    private var glyph: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: Self.arrowSize, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .frame(width: Self.arrowSize, height: Self.arrowSize)
            .accessibilityHidden(true)
    }
}
