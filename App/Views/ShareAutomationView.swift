import SwiftUI

/// Settings → Share automation (iOS 1.7.10, idea S2 = SB2): how to build the
/// Shortcuts automation that brings screen share back when a monitored app
/// opens. It is the production route back after a lock (ROADMAP 1.7.5), and
/// Start Sharing returns to the app since 1.7.8 (field testing). Sunshine can't
/// make the automation itself, and Screen Time's app tokens can't be handed to
/// Shortcuts (LEARNINGS), so these steps say how to make it by hand.
/// Every line says how to use it (CLAUDE.md: no static prose).
struct ShareAutomationView: View {
    @Environment(\.openURL) private var openURL

    private var large = LargeScreen()

    private static let steps: [String] = [
        "In Shortcuts, open Automation and tap +.",
        "Choose App, pick one app you monitor, then Is Opened and Run Immediately. Tap Next, then New Blank Automation.",
        "Add Sunshine's Is Screen Shared.",
        "Add If, set to Is Screen Shared is false. Inside it, add Sunshine's Start Sharing.",
        "Below Start Sharing, add If, set to Start Sharing is true. Inside it, add Open App with the same app.",
        "Make one automation for each app you monitor.",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 14) {
                        StepBadge(number: index + 1, done: false)
                        Text(step)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .sunCard()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Step \(index + 1). \(step)")
                }
                Button {
                    if let url = URL(string: "shortcuts://") {
                        openURL(url)
                    }
                } label: {
                    Label("Open Shortcuts", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(SunButtonStyle(prominent: true))
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Share automation")
        .navigationBarTitleDisplayMode(.inline)
    }
}
