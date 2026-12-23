import SwiftUI

/// Settings → Share automation (iOS 1.7.10, idea S2 = SB2): the shortcut that asks to share when a monitored app opens,
/// ready made since Dec 23. The steps are onboarding's too (`ShareAutomationSteps`). Every line says how to use it
/// (CLAUDE.md: no static prose).
struct ShareAutomationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var askedAt = ShareAutomationSteps.lastAsked
    /// `CaptureDefaults.shortcutApps`, which grows while other apps are in front.
    @State private var apps = CaptureDefaults.shortcutApps
    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ShareAutomationSteps(askedAt: $askedAt, choosesApps: true)
                if !apps.isEmpty {
                    switches
                }
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Share automation")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                apps = CaptureDefaults.shortcutApps
            }
        }
    }

    /// The apps the shortcut has run for. It brings the popular ones, chosen or not.
    private var switches: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ask when these open")
                    .font(.headline)
                Text("Turn off an app you don't monitor.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(apps.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { app in
                Toggle(app, isOn: Binding(
                    get: { apps[app] ?? true },
                    set: { asks in
                        apps[app] = asks
                        CaptureDefaults.shortcutApps = apps
                    }
                ))
                .tint(Theme.sage)
            }
        }
        .sunCard()
    }
}
