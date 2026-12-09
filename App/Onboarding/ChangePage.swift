import SwiftUI

/// Page 6: the closing words in one card under the sun halo, then Begin.
/// Copy is verbatim from the spec.
struct ChangePage: View {
    let nav: OnboardingNav
    let onBegin: () -> Void

    var body: some View {
        OnboardingPage(nav: nav, title: "It's time for a change", width: 680, icon: "sun.max.fill") {
            // One card, so the words read as a single message. Left-aligned:
            // a long centered paragraph is hard to read.
            VStack(alignment: .leading, spacing: 16) {
                Text("Sunshine is not designed to replace real accountability.")
                    .font(.title3.weight(.semibold))
                Text("Victory will come from building your relationships and being open and honest with your accountability partners. Talk to them often! Spend time in the Bible every day. Share what you're learning. And live the life God meant for you to live: free from sin through His power.")
                    .font(.body)
                    .lineSpacing(6)
            }
            .fixedSize(horizontal: false, vertical: true)
            .sunCard()
        } footer: {
            Button("Begin", action: onBegin)
                .buttonStyle(SunButtonStyle())
        }
    }
}
