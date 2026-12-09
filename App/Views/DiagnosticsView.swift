import SwiftUI

struct DiagnosticsView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(SyncQueue.self) private var syncQueue
    @Environment(ScreenCaptureManager.self) private var manager

    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    row("Sharing state", manager.broadcastState.rawValue)
                    row("Last heartbeat", manager.lastHeartbeatAt?.formatted(date: .omitted, time: .standard) ?? "None yet")
                    row("Last sync", lastSync)
                    row("Last sync result", syncQueue.lastSyncResult ?? "None yet")
                    row("Waiting to send", "\(syncQueue.pendingCount) events")
                    row("Detection", CaptureDefaults.modelStatus ?? "Loads when sharing starts.")
                    row("Energy", EnergyMetrics.summary)
                    row("Server", server, truncates: true)
                    row("App version", appVersion)
                }
                .sunCard()

                NavigationLink {
                    ConsoleLogView()
                } label: {
                    HStack {
                        Label("Console log", systemImage: "doc.text")
                            .font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.primary)
                    .sunCard()
                    .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .buttonStyle(PressableStyle())
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// `truncates` is for user-provided text (the server URL): one line, cut in the middle.
    /// It stays selectable, and VoiceOver reads it in full.
    private func row(_ title: String, _ value: String, truncates: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(value)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(truncates ? 1 : nil)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: !truncates)
        }
        .accessibilityElement(children: .combine)
    }

    private var lastSync: String {
        guard let at = syncQueue.lastSyncAt else { return "Not since the app opened" }
        return at.formatted(date: .abbreviated, time: .standard)
    }

    private var server: String {
        guard let config = auth.config else { return "Not chosen" }
        let mode = config.mode == .managed ? "Sunshine (managed)" : "Self-hosted"
        return "\(mode) · \(config.baseURL.absoluteString)"
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
