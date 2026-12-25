import AppKit
import SwiftUI

/// Home, laid out like the iOS app's: monitoring, Sunshine Shield (as Windows, Dec 18), partners, the last sync, and a
/// Bible verse.
struct HomeView: View {
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(AuthSession.self) private var auth
    @Environment(SyncQueue.self) private var syncQueue

    @State private var partners: [Partner] = []
    @State private var shieldOn = SunshineShield.isOn

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                monitoringCard
                shieldCard
                MacSafariCard()
                partnersCard
                TimelineView(.everyMinute) { _ in
                    Text(syncLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                VerseText()
                    .frame(maxWidth: 520)
            }
            .padding(28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .sunScreen()
        .navigationTitle("Sunshine")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .task { await refresh() }
    }

    private var monitoringCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipRow(chip: manager.isCapturing
                ? StatusChip(text: "Active", color: Theme.sage)
                : StatusChip(text: "Not Active", color: Theme.coral)) {
                Label("Screen monitoring", systemImage: "display")
                    .font(.headline)
            }
            if let reason = manager.stoppedReason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if manager.needsPermission {
                Button("Turn On Screen Recording") {
                    manager.requestPermission()
                }
                .buttonStyle(SunButtonStyle(compact: true))
            }
        }
        .sunCard()
    }

    /// Sunshine Shield's own card, so its switch doesn't read as turning Sunshine off (the owner, Dec 18).
    private var shieldCard: some View {
        HStack(spacing: 14) {
            ShieldMark(off: !shieldOn)
                .frame(width: 48, height: 57)
            VStack(alignment: .leading, spacing: 4) {
                // The switch at the card's right edge, in line with Screen monitoring's chip (as Windows).
                HStack {
                    Text("Sunshine Shield").font(.headline)
                    Spacer()
                    Toggle("Sunshine Shield", isOn: $shieldOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.sage)
                        .onChange(of: shieldOn) { _, on in SunshineShield.isOn = on }
                }
                Text("Automatically block the screen when content is detected.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .sunCard()
        .onAppear { shieldOn = SunshineShield.isOn }
    }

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

    private var syncLine: String {
        let retrying = syncQueue.lastSyncResult?.hasPrefix("failed") == true ? " · retrying soon" : ""
        guard let at = syncQueue.lastSyncAt else { return "Not synced yet\(retrying)" }
        let when = Date().timeIntervalSince(at) < 60 ? "just now" : at.formatted(.relative(presentation: .named))
        return "Last synced \(when)\(retrying)"
    }

    private func refresh() async {
        guard let api = auth.api else { return }
        if let list = try? await api.partners() {
            partners = list
        }
    }
}

/// One partner: the address and its badge.
struct PartnerRow: View {
    let partner: Partner

    var body: some View {
        ChipRow(chip: partner.chip) {
            Text(partner.email).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Partner list, invite field and (in Settings) remove with confirmation, as iOS's `PartnersEditor`.
struct PartnersEditor: View {
    @Environment(AuthSession.self) private var auth

    @Binding var partners: [Partner]
    let allowsRemove: Bool

    @State private var draft = ""
    @State private var busy = false
    @State private var error: String?
    @State private var toRemove: Partner?
    /// `ServerSettings.guardian`: a teen's reports are held.
    @State private var guardian: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GuardianNote(guardian: guardian)
            HStack(spacing: 8) {
                TextField("name@example.com", text: $draft)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .onSubmit(invite)
                    .sunField()
                    .accessibilityLabel("Partner's email")
                Button("Invite", action: invite)
                    .buttonStyle(SunButtonStyle(compact: true))
                    .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error {
                ErrorText(error)
            }
            if !partners.isEmpty {
                Divider()
            }
            ForEach(partners) { partner in
                HStack(spacing: 8) {
                    PartnerRow(partner: partner)
                    if allowsRemove {
                        Button {
                            toRemove = partner
                        } label: {
                            Image(systemName: "trash").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                        .accessibilityLabel("Remove \(partner.email)")
                    }
                }
            }
        }
        .task { await reload() }
        .confirmationDialog(
            "Remove \(toRemove?.email ?? "this partner")?",
            isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }),
            titleVisibility: .visible,
            presenting: toRemove
        ) { partner in
            Button("Remove", role: .destructive) { remove(partner) }
            Button("Cancel", role: .cancel) {}
        } message: { partner in
            Text(partner.status == "active"
                ? "We'll email them to let them know they won't get your reports anymore."
                : "Their invite will be canceled.")
        }
    }

    private func reload() async {
        guard let api = auth.api else { return }
        do {
            partners = try await api.partners()
            guardian = try await api.settings().guardian
        } catch {
            self.error = ErrorCopy.message(for: error)
        }
    }

    private func invite() {
        let address = draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard address.range(of: "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", options: .regularExpression) != nil else {
            error = "That email doesn't look quite right. Please check it."
            return
        }
        guard let api = auth.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                let added = try await api.addPartner(email: address)
                partners.removeAll { $0.id == added.id }
                partners.append(added)
                partners.sort { $0.email < $1.email }
                draft = ""
            } catch {
                self.error = ErrorCopy.message(for: error)
                await reload()
            }
        }
    }

    private func remove(_ partner: Partner) {
        guard let api = auth.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.removePartner(id: partner.id)
            } catch APIError.http(404, _) {
                // Already gone; the reload shows it.
            } catch APIError.http(502, _) {
                error = "We couldn't email them, so they're still on your list. Please try again later."
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
            await reload()
        }
    }
}

/// Opens a pane of System Settings.
enum MacSettingsLink {
    case notifications, screenRecording, loginItems

    static func open(_ pane: MacSettingsLink) {
        let address: String
        switch pane {
        case .notifications:
            address = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case .screenRecording:
            address = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .loginItems:
            address = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
        if let url = URL(string: address) {
            NSWorkspace.shared.open(url)
        }
    }
}
