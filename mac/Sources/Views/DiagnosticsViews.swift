import SwiftUI

/// Settings → Diagnostics (0.3.2), as iOS's `DiagnosticsView`: what the Mac is doing and the console log.
struct DiagnosticsView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(SyncQueue.self) private var syncQueue
    @Environment(ScreenCaptureManager.self) private var manager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    row("Screen monitoring", manager.isCapturing ? "On" : "Off")
                    row("Last heartbeat", CaptureDefaults.lastHeartbeatAt?.formatted(date: .omitted, time: .standard) ?? "None yet")
                    row("Last sync", lastSync)
                    row("Last sync result", syncQueue.lastSyncResult ?? "None yet")
                    row("Waiting to send", "\(syncQueue.pendingCount) events")
                    row("Detection", CaptureDefaults.modelStatus ?? "Loads when monitoring starts.")
                    row("Server", server)
                    row("App version", appVersion)
                }
                .sunCard()

                NavigationLink {
                    ConsoleLogView()
                } label: {
                    HStack {
                        Label("Console log", systemImage: "doc.text").font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .sunCard()
                }
                .buttonStyle(.plain)
            }
            .padding(28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .sunScreen()
        .navigationTitle("Diagnostics")
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(value)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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
        return "\(mode) · \(config.displayAddress)"
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// The console log, as iOS's `ConsoleLogView`.
struct ConsoleLogView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Log is empty." : text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Console log")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    text = CaptureLog.contents()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh")
                ShareLink(item: CaptureLog.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share log")
                Button("Clear") {
                    CaptureLog.clear()
                    text = CaptureLog.contents()
                }
            }
        }
        .onAppear { text = CaptureLog.contents() }
    }
}

/// Settings → Developer (0.3.2; debug builds and accounts the server marks `developer`, as iOS): the last scored
/// snapshot, the server's tuning, the cut-off override and a few tools. The parts of iOS's page that apply to a Mac;
/// screen share, Safari pipeline and Screen Time settings are iOS's. Local only, except Send report now.
struct DeveloperView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var tuningID = 0
    @State private var syncing = false
    @State private var syncState: String?
    @State private var showsJSON = false
    @State private var confirmTuningReset = false
    @State private var reportSending = false
    @State private var reportResult: String?
    @State private var uploadFlagged = CaptureDefaults.developerUploadFlagged
    @State private var headVeto = CaptureDefaults.developerHeadVeto
    @State private var headUnderFloor = CaptureDefaults.developerHeadUnderFloor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SunSection("Now") {
                    TimelineView(.periodic(from: .now, by: 2)) { _ in
                        readout("Last scored", CaptureDefaults.lastScoreLine ?? "Nothing scored yet.")
                    }
                }
                tuningCard
                CutOffsSection().id(tuningID)
                toolsCard
            }
            .padding(28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .sunScreen()
        .navigationTitle("Developer")
    }

    private var tuningCard: some View {
        SunSection("Server tuning") {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    valueRow("Version", CaptureDefaults.remoteTuning.version ?? (CaptureDefaults.remoteTuningJSON == nil ? "none" : "unnamed"))
                    valueRow("Last asked", CaptureDefaults.remoteTuningSyncedAt.map { $0.formatted(date: .omitted, time: .standard) } ?? "never")
                }
            }
            note(syncState ?? "The server's tuning sets this Mac's defaults for detection, the levels' cut-offs and the keyword lists. A setting changed here wins over it until Reset tuning. Asked each time Sunshine starts.")
            Button(syncing ? "Asking…" : "Sync now", action: syncNow)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(syncing || auth.api == nil)
            if let json = CaptureDefaults.remoteTuningJSON {
                DisclosureGroup("Show the JSON", isExpanded: $showsJSON) {
                    Text(json)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 6)
                }
                .font(.footnote)
            }
        }
    }

    private var toolsCard: some View {
        SunSection("Tools") {
            Toggle("Upload flagged captures", isOn: $uploadFlagged).tint(Theme.sage)
                .onChange(of: uploadFlagged) { _, value in
                    CaptureDefaults.developerUploadFlagged = value
                }
            note("Sends each capture that reaches Concerning, from the screen or Safari, with its scores to your server's private store, for checking false alarms. At most one every 10 seconds. Only developer accounts.")
            Toggle("Head can drop flags", isOn: $headVeto).tint(Theme.sage)
                .onChange(of: headVeto) { _, value in
                    if value != CaptureDefaults.developerHeadVeto {
                        CaptureDefaults.developerHeadVeto = value
                    }
                }
            note("The head reads what Freepik saw and says whether it agrees with a flag. Off, it only writes its verdict in the log and the uploads; on, a flag it disagrees with isn't reported, from the screen or Safari (Medium and High). Head: \(CaptureDefaults.headStatus(safari: false)). Default: off.")
            Toggle("Head under Marqo's floor", isOn: $headUnderFloor).tint(Theme.sage)
                .onChange(of: headUnderFloor) { _, value in
                    if value != CaptureDefaults.developerHeadUnderFloor {
                        CaptureDefaults.developerHeadUnderFloor = value
                    }
                }
            note("Where Marqo is under its floor and the closer look is skipped, Freepik and the head look anyway from Marqo 0.15, only for the log and the uploads. Reports don't change. More battery. Default: off.")
            note("Puts Sunshine Shield up now as a test: it covers every screen and mutes the sound, and nothing goes on your report. Test mode's dog raises it the same way when Sunshine Shield is on.")
            Button("Raise Sunshine Shield now") {
                CaptureLog.line("developer-shield-test")
                SunshineShield.shared.raiseTest()
            }
            .buttonStyle(SunButtonStyle(prominent: false, compact: true))
            note(reportResult ?? "Sends your partners the report now instead of at its time. Once every 10 minutes.")
            Button(reportSending ? "Sending…" : "Send report now", action: sendReportNow)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(reportSending || auth.api == nil)
            note("The cut-off override and the settings above go back to the server's tuning, or the built-in default where it sets nothing.")
            Button("Reset tuning") { confirmTuningReset = true }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .confirmationDialog("Reset tuning?", isPresented: $confirmTuningReset) {
                    Button("Reset tuning", role: .destructive) {
                        CaptureDefaults.resetDeveloperTuning()
                        tuningID += 1
                    }
                    Button("Cancel", role: .cancel) {}
                }
        }
    }

    private func syncNow() {
        guard let api = auth.api else { return }
        syncing = true
        Task {
            syncState = await TuningSync.sync(using: api, manager: manager)
            syncing = false
            tuningID += 1
        }
    }

    private func sendReportNow() {
        guard let api = auth.api else { return }
        reportSending = true
        reportResult = nil
        Task {
            do {
                try await api.sendReportNow()
                reportResult = "Report sent"
            } catch APIError.http(409, _) {
                reportResult = "No confirmed partner yet"
            } catch APIError.http(429, _) {
                reportResult = "Wait 10 minutes after the last report"
            } catch {
                reportResult = "Couldn't send. Try again."
            }
            reportSending = false
        }
    }
}

/// The cut-off override, the episode window and "a listed word needs support", as iOS's Reporting card.
private struct CutOffsSection: View {
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var override: Thresholds? = CaptureDefaults.developerThresholds
    @State private var windowOverridden = CaptureDefaults.developerEpisodeWindowSeconds != nil
    @State private var window: TimeInterval = CaptureDefaults.episodeWindowSeconds
    @State private var episodesReset = false
    @State private var wordsNeedSupport = CaptureDefaults.keywordsNeedSupport

    var body: some View {
        SunSection("Reporting") {
            Toggle("A listed word needs support", isOn: $wordsNeedSupport).tint(Theme.sage)
            note("A listed word is reported only in a site's address or typed in a search (explicit words). Read elsewhere on screen, only a pair of words (\"free porn\") is, beside an image scoring 0.30 or more. Off: an explicit word is reported on its own. Default: on.")
            Toggle("Override cut-offs", isOn: overrideOn).tint(Theme.sage)
            if let current = override {
                Stepper(value: digest, in: 0...1, step: 0.05) {
                    valueRow("Concerning from", DetectionSignals.format(current.digest))
                }
                Stepper(value: urgent, in: 0...1, step: 0.05) {
                    valueRow("Urgent from", DetectionSignals.format(current.urgent))
                }
            }
            note("Uses these instead of the server's sensitivity. At or above Concerning a snapshot goes in the next report; at or above Urgent it warns you and emails your partners right away. Default: off.")
            Toggle("Override episode window", isOn: windowOn).tint(Theme.sage)
            if windowOverridden {
                Stepper(value: $window, in: 0...600, step: 30) {
                    valueRow("Episode window", window == 0 ? "Every flag" : "\(Int(window)) s")
                }
            }
            note("Flags closer together than this share one event for your partners; the warning on this Mac doesn't wait for it. 0 sends an event for every flag. Default: off (\(Int(EpisodeTracker.defaultWindowSeconds)) s).")
            Button(episodesReset ? "Episodes reset" : "Reset episodes", action: resetEpisodes)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(episodesReset)
        }
        .onChange(of: override) { _, value in CaptureDefaults.developerThresholds = value }
        .onChange(of: window) { _, value in
            if windowOverridden { CaptureDefaults.developerEpisodeWindowSeconds = value }
        }
        .onChange(of: wordsNeedSupport) { _, value in CaptureDefaults.keywordsNeedSupport = value }
    }

    private var overrideOn: Binding<Bool> {
        Binding(get: { override != nil }, set: { on in override = on ? CaptureDefaults.effectiveThresholds : nil })
    }

    private var windowOn: Binding<Bool> {
        Binding(
            get: { windowOverridden },
            set: { on in
                windowOverridden = on
                CaptureDefaults.developerEpisodeWindowSeconds = on ? window : nil
            }
        )
    }

    /// Steps of 0.05 kept to two decimals; urgent never drops under concerning.
    private var digest: Binding<Double> {
        Binding(
            get: { override?.digest ?? 0 },
            set: { value in
                guard var current = override else { return }
                current.digest = (value * 100).rounded() / 100
                current.urgent = max(current.urgent, current.digest)
                override = current
            }
        )
    }

    private var urgent: Binding<Double> {
        Binding(
            get: { override?.urgent ?? 0 },
            set: { value in
                guard var current = override else { return }
                current.urgent = (value * 100).rounded() / 100
                current.digest = min(current.digest, current.urgent)
                override = current
            }
        )
    }

    private func resetEpisodes() {
        manager.resetEpisodes()
        CaptureLog.line("episodes-reset")
        episodesReset = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            episodesReset = false
        }
    }
}

private func note(_ text: String) -> some View {
    Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
}

private func valueRow(_ label: String, _ value: String) -> some View {
    HStack {
        Text(label)
        Spacer()
        Text(value).foregroundStyle(.secondary).monospacedDigit()
    }
}

private func readout(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.subheadline.weight(.semibold))
        Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
