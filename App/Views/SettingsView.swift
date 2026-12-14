import SwiftUI

struct SettingsView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(SyncQueue.self) private var syncQueue

    @State private var partners: [Partner] = []

    @State private var settings: ServerSettings?
    @State private var reportsError: String?
    @State private var sensitivityError: String?
    @State private var presetSave: Task<Void, Never>?
    @State private var scaEnabled = true
    @State private var showsSensitivityInfo = false
    /// A lower level the user picked, waiting on the "Lower sensitivity?" alert.
    @State private var pendingLower: Preset?

    @State private var devices: [ServerDevice] = []
    @State private var deviceError: String?
    @State private var deviceToRemove: ServerDevice?

    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var accountBusy = false
    @State private var accountError: String?

    /// Settings → Developer cut-offs in force instead of the server preset.
    @State private var developerThresholds: Thresholds? = CaptureDefaults.developerThresholds

    private var large = LargeScreen()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                card("Partners") {
                    PartnersEditor(partners: $partners, allowsRemove: true)
                }
                reportsCard
                flaggedEventsCard
                sensitivityCard
                ScreenShareCard()
                pageLink("Share automation", systemImage: "bolt.fill") {
                    ShareAutomationView()
                }
                SafariMonitoringCard(alwaysShowsSetup: true)
                AppBlockingCard()
                if !scaEnabled {
                    SensitiveContentCard()
                }
                TestModeCard(serverUntil: settings?.testUntil)
                    .sunCard()
                devicesCard
                accountCard
                policyLinks
                pageLink("Diagnostics", systemImage: "stethoscope") {
                    DiagnosticsView()
                }
                if Self.showsDeveloper(settings) {
                    pageLink("Developer", systemImage: "hammer") {
                        DeveloperView()
                    }
                }
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .tracksSensitiveAnalysis($scaEnabled)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Back from Developer, where the override may have changed.
            developerThresholds = CaptureDefaults.developerThresholds
        }
        .task {
            await load()
        }
    }

    /// A card-sized row that opens another page.
    private func pageLink<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            HStack {
                Label(title, systemImage: systemImage)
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

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            content()
        }
        .sunCard()
    }

    // MARK: - Reports

    private var reportsCard: some View {
        card("Reports") {
            if let settings {
                Picker("How often", selection: digestFreq) {
                    Text("Daily").tag("daily")
                    Text("Weekly").tag("weekly")
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("Send at")
                    Spacer()
                    Picker("Send at", selection: digestHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(Self.hourLabel(hour)).tag(hour)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Color.primary)
                }

                Text(settings.digestFreq == "weekly"
                    ? "Your partners get one summary a week."
                    : "Your partners get one summary a day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if reportsError == nil {
                ProgressView()
            }
            if let reportsError {
                ErrorText(reportsError)
            }
        }
    }

    /// Its own place in Settings for the Reports list, where alerts can be
    /// marked as false alarms (Home's list button opens the same).
    private var flaggedEventsCard: some View {
        card("Flagged events") {
            Text("See what will be in your next report, and mark a false alarm so your partners know.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            NavigationLink {
                ReportsView()
            } label: {
                Label("Open flagged events", systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(SunButtonStyle(prominent: true, compact: true))
        }
    }

    private var digestFreq: Binding<String> {
        Binding(
            get: { settings?.digestFreq ?? "daily" },
            set: { value in
                settings?.digestFreq = value
                save(SettingsUpdate(digestFreq: value))
            }
        )
    }

    private var digestHour: Binding<Int> {
        Binding(
            get: { settings?.digestHour ?? 20 },
            set: { value in
                settings?.digestHour = value
                save(SettingsUpdate(digestHour: value))
            }
        )
    }

    private static func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: - Sensitivity

    private enum Preset: CaseIterable, Hashable {
        case low, medium, high

        var title: String {
            switch self {
            case .low: return "Low"
            case .medium: return "Medium"
            case .high: return "High"
            }
        }

        var detail: String {
            switch self {
            case .low: return "Report explicit content only"
            case .medium: return "Also report swimwear or scant clothing"
            case .high: return "Report anything suggestive"
            }
        }

        var thresholds: Thresholds {
            switch self {
            case .low: return SensitivityLevel.low.thresholds
            case .medium: return SensitivityLevel.medium.thresholds
            case .high: return SensitivityLevel.high.thresholds
            }
        }

        /// Nil for any other server pair ("Custom").
        static func matching(_ thresholds: Thresholds) -> Preset? {
            allCases.first {
                abs($0.thresholds.digest - thresholds.digest) < 0.001
                    && abs($0.thresholds.urgent - thresholds.urgent) < 0.001
            }
        }
    }

    private var sensitivityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Sensitivity")
                    .font(.headline)
                Spacer(minLength: 8)
                Button {
                    showsSensitivityInfo = true
                } label: {
                    Label("What is this?", systemImage: "info.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .alert("Reporting sensitivity", isPresented: $showsSensitivityInfo) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Reporting sensitivity options are here for you to adjust how aggressive the monitoring is. We start everyone on High so that you get used to fleeing sin before it turns into relapse. You'll find yourself start to dodge even the most mild content, and that is exactly what victory looks like. If you find that there are too many false positives, try lowering to Medium.")
                }
            }
            if let settings {
                let preset = Preset.matching(settings.thresholds)
                Picker("Sensitivity", selection: presetSelection) {
                    ForEach(Preset.allCases, id: \.self) { option in
                        Text(option.title).tag(Optional(option))
                    }
                }
                .pickerStyle(.segmented)
                // Every level's meaning, the chosen one in full color.
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Preset.allCases, id: \.self) { option in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(option.title)
                                .fontWeight(.semibold)
                                .frame(minWidth: 62, alignment: .leading)
                            Text(option.detail)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.footnote)
                        .foregroundStyle(option == preset ? Color.primary : Color.secondary)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(option == preset ? .isSelected : [])
                    }
                    if preset == nil {
                        Text("Custom. Set on the server.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Only lower the sensitivity if you've had a conversation with your accountability partners first.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if sensitivityError == nil {
                Text("Sensitivity loads from your server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let developerThresholds {
                Text("Overridden in Developer: concerning from \(DetectionSignals.format(developerThresholds.digest)), urgent from \(DetectionSignals.format(developerThresholds.urgent)).")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sensitivityError {
                ErrorText(sensitivityError)
            }
        }
        .sunCard()
        .alert(
            "Lower sensitivity?",
            isPresented: Binding(
                get: { pendingLower != nil },
                set: { if !$0 { pendingLower = nil } }
            ),
            presenting: pendingLower
        ) { preset in
            Button("Lower to \(preset.title)", role: .destructive) {
                applyPreset(preset)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Lowering the reporting sensitivity will alert your accountability partners. We recommend you talk to them first, before making this change.")
        }
    }

    /// Nil (no segment selected) while the server pair is custom. A lower
    /// level waits for the alert; the control stays on the current one.
    private var presetSelection: Binding<Preset?> {
        Binding(
            get: { settings.flatMap { Preset.matching($0.thresholds) } },
            set: { value in
                guard let value, let current = settings?.thresholds else { return }
                // Lower sensitivity means a higher alert threshold.
                if value.thresholds.digest > current.digest + 0.001 {
                    pendingLower = value
                } else {
                    applyPreset(value)
                }
            }
        )
    }

    private func applyPreset(_ value: Preset) {
        guard settings != nil else { return }
        // The last tap wins: drop an earlier save so its reply can't undo this one.
        presetSave?.cancel()
        settings?.thresholds = value.thresholds
        presetSave = save(SettingsUpdate(thresholds: value.thresholds), sensitivity: true)
    }

    /// Sends one change; on failure shows why (in Reports or Sensitivity) and
    /// reloads the server's values.
    @discardableResult
    private func save(_ update: SettingsUpdate, sensitivity: Bool = false) -> Task<Void, Never>? {
        guard let api = auth.api else { return nil }
        if sensitivity { sensitivityError = nil } else { reportsError = nil }
        return Task {
            do {
                let fresh = try await api.updateSettings(update)
                guard !Task.isCancelled else { return }
                settings = fresh
            } catch {
                guard !Task.isCancelled else { return }
                let message = ErrorCopy.message(for: error)
                if sensitivity { sensitivityError = message } else { reportsError = message }
                if let fresh = try? await api.settings() {
                    settings = fresh
                }
            }
        }
    }

    // MARK: - Devices

    private var devicesCard: some View {
        card("Devices") {
            if devices.isEmpty && deviceError == nil {
                Text("Loading your devices…")
                    .foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(Self.deviceDetail(device))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button {
                        deviceToRemove = device
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .contentShape(.hoverEffect, Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Remove \(device.name)")
                }
            }
            if let deviceError {
                ErrorText(deviceError)
            }
        }
        .confirmationDialog(
            "Remove \(deviceToRemove?.name ?? "this device")?",
            isPresented: Binding(
                get: { deviceToRemove != nil },
                set: { if !$0 { deviceToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: deviceToRemove
        ) { device in
            Button("Remove", role: .destructive) {
                removeDevice(device)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("That device will be signed out. If it's this one, you'll need to sign in again.")
        }
    }

    private static func deviceDetail(_ device: ServerDevice) -> String {
        guard let at = device.lastSyncAt else { return "Hasn't synced yet" }
        return "Last synced \(at.formatted(.relative(presentation: .named)))"
    }

    private func removeDevice(_ device: ServerDevice) {
        guard let api = auth.api else { return }
        deviceError = nil
        Task {
            do {
                try await api.removeDevice(id: device.id)
            } catch APIError.http(404, _) {
                // Already gone; the reload below shows that.
            } catch {
                deviceError = ErrorCopy.message(for: error)
            }
            if let list = try? await api.devices() {
                devices = list
            }
        }
    }

    // MARK: - Account

    private var accountCard: some View {
        card("Account") {
            if let config = auth.config {
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.mode == .managed ? "Sunshine" : "Your own server")
                    Text(config.baseURL.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            Button("Sign out") {
                confirmSignOut = true
            }
            .buttonStyle(SunButtonStyle(prominent: false))
            .disabled(accountBusy)
            .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { signOut() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Sharing turns off on this device, and your partners will see it stop. You can sign back in anytime.")
            }

            Button {
                confirmDelete = true
            } label: {
                if accountBusy {
                    ProgressView()
                } else {
                    Label("Delete account", systemImage: "trash")
                }
            }
            .buttonStyle(SunButtonStyle(prominent: false))
            .accessibilityLabel("Delete account")
            .disabled(accountBusy)
            .confirmationDialog("Delete your account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive, action: deleteAccount)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your partners will be emailed that your account was deleted. Your reports and settings are erased, and this can't be undone.")
            }

            if let accountError {
                ErrorText(accountError)
            }
        }
    }

    private func signOut() {
        accountError = nil
        accountBusy = true
        Task {
            await SignOutFlow.run(manager: manager, auth: auth, syncQueue: syncQueue, reset: false)
            accountBusy = false
        }
    }

    private func deleteAccount() {
        guard let api = auth.api else { return }
        accountError = nil
        accountBusy = true
        Task {
            defer { accountBusy = false }
            do {
                try await api.deleteAccount()
                manager.requestStop()
                auth.signOut()
            } catch {
                accountError = ErrorCopy.message(for: error)
            }
        }
    }

    // MARK: - Developer

    /// Debug builds, and accounts the server marks `developer` (1.7.13). Until
    /// then every TestFlight build showed it, but App Review runs in the same
    /// sandbox environment, so reviewers would have seen it too.
    private static func showsDeveloper(_ settings: ServerSettings?) -> Bool {
        #if DEBUG
        return true
        #else
        return settings?.developer == true
        #endif
    }

    // MARK: - Privacy and support

    /// The privacy policy and support open in Safari, outside the app; Licenses is a page here.
    private var policyLinks: some View {
        HStack(spacing: 20) {
            Link("Privacy policy", destination: ServerConfig.privacyPolicyURL)
            Link("Support", destination: ServerConfig.supportURL)
            NavigationLink("Licenses") { LicensesView() }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Loading

    private func load() async {
        guard let api = auth.api else { return }
        do {
            settings = try await api.settings()
        } catch {
            reportsError = ErrorCopy.message(for: error)
        }
        do {
            devices = try await api.devices()
        } catch {
            deviceError = ErrorCopy.message(for: error)
        }
    }
}

/// Sign out (Settings → Account) and Reset onboarding (Developer): stops
/// capture, tells the server (partners get a "turned off monitoring" email),
/// waits for one last sync so it records sharing=false, then signs out (even
/// if either call fails). `reset` then wipes the rest of the local state, and
/// the app returns to Welcome.
enum SignOutFlow {
    @MainActor
    static func run(manager: ScreenCaptureManager, auth: AuthSession, syncQueue: SyncQueue, reset: Bool) async {
        manager.requestStop()
        let report = auth.reportMonitoring(source: "account", state: "off")
        await syncQueue.finalFlush()
        // The report sends with the token, so it must finish before signOut clears it.
        await report?.value
        auth.signOut()
        if reset {
            auth.resetForDeveloper()
        }
    }
}

/// "App Monitoring". Apple's picker chooses the apps (Sunshine only sees opaque
/// tokens). There's no off switch: chosen apps are always blocked until sharing
/// is on, and removing apps tells partners (AppBlocker reports it).
private struct AppBlockingCard: View {
    @State private var picking = false
    @State private var confirmClear = false
    private var blocker: AppBlocker { AppBlocker.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("App Monitoring", systemImage: "lock.app.dashed")
                .font(.headline)
            Text("The apps you choose only open while screen sharing is on.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ChipRow(chip: chip) {
                if blocker.approved {
                    Text(status)
                } else {
                    Button("Screen Time access is off — tap to allow") {
                        Task { await blocker.authorize() }
                    }
                }
            }
            .font(.footnote)
            HStack(spacing: 12) {
                Button("Choose apps") {
                    picking = true
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                // 1.7.16: an uninstalled app stays chosen (and its website blocked), but
                // Apple's picker no longer shows it to untick. Removing all clears it.
                if blocker.count > 0 {
                    Button("Remove all") {
                        confirmClear = true
                    }
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
            }
            .confirmationDialog("Remove all apps?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Remove all", role: .destructive) { blocker.removeAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Includes apps you've deleted, which Apple's list no longer shows. Your partners will see the change.")
            }
        }
        .sunCard()
        .appsPicker(isPresented: $picking)
        .onAppear(perform: ensureOn)
        .onChange(of: picking) { _, open in
            if !open { ensureOn() }
        }
    }

    /// Chosen apps are always monitored. Turns blocking back on for anyone who
    /// switched it off with the old toggle (reported as "on", digest only).
    private func ensureOn() {
        if blocker.approved && blocker.count > 0 && !blocker.enabled {
            blocker.setEnabled(true)
        }
    }

    private var status: String {
        let count = blocker.count
        if count == 0 { return "No apps chosen" }
        return "\(count) app\(count == 1 ? "" : "s") monitored"
    }

    private var chip: StatusChip {
        if !blocker.approved { return StatusChip(text: "No access", color: Theme.coral) }
        return blocker.count > 0
            ? StatusChip(text: "Active", color: Theme.sage)
            : StatusChip(text: "Not Active", color: Theme.coral)
    }
}
