import SwiftUI
import UserNotifications

struct HomeView: View {
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(AuthSession.self) private var auth
    @Environment(SyncQueue.self) private var syncQueue

    @State private var partners: [Partner] = []
    @State private var testUntil: Date? = CaptureDefaults.testUntil

    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            Group {
                if large.isOn {
                    // A two-column dashboard where both fit: monitoring on the
                    // left, partners on the right. A narrow window stacks them.
                    // Sync status, then the verse, sit centered under both.
                    VStack(spacing: 24) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 40) {
                                VStack(spacing: 24) {
                                    monitoring
                                }
                                .frame(idealWidth: 400, maxWidth: .infinity)
                                VStack(spacing: 24) {
                                    partnersCard
                                }
                                .frame(idealWidth: 420, maxWidth: .infinity)
                            }
                            VStack(spacing: 24) {
                                monitoring
                                partnersCard
                            }
                            .frame(maxWidth: Theme.column)
                        }
                        syncStatus
                        VerseText()
                            .frame(maxWidth: 560)
                    }
                } else {
                    VStack(spacing: 20) {
                        monitoring
                        partnersCard
                        syncStatus
                        VerseText()
                    }
                }
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(1100)
        }
        .sunScreen()
        .navigationTitle("Sunshine")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { ReportsLaunch.shared.open },
            set: { ReportsLaunch.shared.open = $0 }
        )) {
            ReportsView()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ReportsView()
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Flagged events")
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Settings")
            }
        }
        .onAppear {
            manager.ensureDeviceId()
            testUntil = CaptureDefaults.testUntil
        }
        .task {
            await refresh()
        }
        .task {
            // The block screen's Start button needs notifications. Covers 1.3 upgrades,
            // which never saw the onboarding ask.
            let center = UNUserNotificationCenter.current()
            if AppBlocker.shared.enabled, await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
        }
    }

    // MARK: - Monitoring

    @ViewBuilder
    private var monitoring: some View {
        ScreenShareCard()
        SafariMonitoringCard()
    }

    /// Last synced, and while a test runs its chip; between the cards and the verse.
    private var syncStatus: some View {
        VStack(spacing: 8) {
            TimelineView(.everyMinute) { _ in
                Text(syncLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let until = testUntil {
                testChip(until)
            }
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }

    /// While a test runs, a chip that opens Settings, where test mode is.
    private func testChip(_ until: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let minutes = Int((until.timeIntervalSince(context.date) / 60).rounded(.up))
            if minutes > 0 {
                NavigationLink {
                    SettingsView()
                } label: {
                    StatusChip(text: "Test mode on: \(minutes)m left", color: Theme.accent)
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint("Opens Settings")
            }
        }
    }

    private var syncLine: String {
        guard let at = syncQueue.lastSyncAt else {
            return "Not synced yet"
        }
        let when = Date().timeIntervalSince(at) < 60
            ? "just now"
            : at.formatted(.relative(presentation: .named))
        let retrying = syncQueue.lastSyncResult?.hasPrefix("failed") == true ? " · retrying soon" : ""
        return "Last synced \(when)\(retrying)"
    }

    // MARK: - Partners

    private var partnersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Partners", systemImage: "person.2")
                .font(.headline)
            if partners.isEmpty {
                Text("No partners yet. Invite someone in Settings.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(partners) { partner in
                    PartnerRow(partner: partner)
                }
            }
        }
        .sunCard()
    }

    // MARK: - Actions

    private func refresh() async {
        guard let api = auth.api else { return }
        if let list = try? await api.partners() {
            partners = list
        }
        _ = try? await api.settings()
        testUntil = CaptureDefaults.testUntil
    }
}
