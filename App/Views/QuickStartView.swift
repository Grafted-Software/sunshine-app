import SwiftUI

/// Settings → Quick-Start Sunshine (iOS 1.7.10, idea S2 = SB2): the shortcut that asks to share when a monitored app opens,
/// ready made since Dec 23. The steps are onboarding's too (`QuickStartSteps`). Every line says how to use it
/// (CLAUDE.md: no static prose).
struct QuickStartView: View {
    @State private var shown = QuickStartSteps.Shown()
    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            QuickStartSteps(shown: $shown, choosesApps: true)
                .padding(large.isOn ? 40 : 24)
                .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Quick-Start Sunshine")
        .navigationBarTitleDisplayMode(.inline)
    }
}
