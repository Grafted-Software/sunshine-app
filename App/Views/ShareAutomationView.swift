import SwiftUI

/// Settings → Share automation (iOS 1.7.10, idea S2 = SB2): the shortcut that asks to share when a monitored app opens,
/// ready made since Dec 23. The steps are onboarding's too (`ShareAutomationSteps`). Every line says how to use it
/// (CLAUDE.md: no static prose).
struct ShareAutomationView: View {
    @State private var shown = ShareAutomationSteps.Shown()
    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            ShareAutomationSteps(shown: $shown, choosesApps: true)
                .padding(large.isOn ? 40 : 24)
                .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Share automation")
        .navigationBarTitleDisplayMode(.inline)
    }
}
