import ServiceManagement
import SwiftUI

/// Settings, in the iOS card order where a card applies on a Mac: Partners, Reports, Sensitivity, Start at login,
/// Devices, Sunshine Shield (Mac and Windows), Updates, Account. The copy is iOS's (`App/Views/SettingsView.swift`); keep the two in step (CLAUDE.md, parity).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AuthSession.self) private var auth

    @State private var partners: [Partner] = []
    @State private var settings: ServerSettings?
    @State private var reportsError: String?
    @State private var sensitivityError: String?
    @State private var presetSave: Task<Void, Never>?
    @State private var showsSensitivityInfo = false
    @State private var pendingLower: Preset?

    @State private var devices: [ServerDevice] = []
    @State private var deviceError: String?
    @State private var deviceToRemove: ServerDevice?

    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var accountBusy = false
    @State private var accountError: String?
    @State private var showLicenses = false
    @State private var autoUpdate = Updater.shared.automatic
    @State private var shieldOn = SunshineShield.isOn

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SunSection("Partners") {
                    PartnersEditor(partners: $partners, allowsRemove: true)
                }
                MacSafariCard(alwaysShowsSetup: true)
                reportsCard
                sensitivityCard
                TestModeCard(serverUntil: settings?.testUntil)
                    .sunCard()
                loginItemCard
                devicesCard
                shieldCard
                updatesCard
                accountCard
                pageLink("Diagnostics", systemImage: "stethoscope") { DiagnosticsView() }
                if Self.showsDeveloper(settings) {
                    pageLink("Developer", systemImage: "hammer") { DeveloperView() }
                }
                Button("Licenses") { showLicenses = true }
                    .buttonStyle(.link)
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
            }
            .padding(28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .sunScreen()
        .navigationTitle("Settings")
        .sheet(isPresented: $showLicenses) { LicensesView() }
        .task { await load() }
        .onAppear { model.refreshLoginItemStatus() }
    }

    /// A card-sized row that opens another page (iOS's `pageLink`).
    private func pageLink<Destination: View>(
        _ title: String, systemImage: String, @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            HStack {
                Label(title, systemImage: systemImage).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .sunCard()
        }
        .buttonStyle(.plain)
    }

    /// Debug builds, and accounts the server marks `developer`, as iOS (1.7.13).
    private static func showsDeveloper(_ settings: ServerSettings?) -> Bool {
        #if DEBUG
        return true
        #else
        return settings?.developer == true
        #endif
    }

    // MARK: - Reports

    private var reportsCard: some View {
        SunSection("Reports") {
            if let settings {
                Picker("How often", selection: digestFreq) {
                    Text("Daily").tag("daily")
                    Text("Weekly").tag("weekly")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Picker("Send at", selection: digestHour) {
                    ForEach(0..<24, id: \.self) { hour in
                        Text(Self.hourLabel(hour)).tag(hour)
                    }
                }
                Text(settings.digestFreq == "weekly"
                    ? "Your partners get one summary a week."
                    : "Your partners get one summary a day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if reportsError == nil {
                ProgressView().controlSize(.small)
            }
            if let reportsError {
                ErrorText(reportsError)
            }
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

        static func matching(_ thresholds: Thresholds) -> Preset? {
            allCases.first {
                abs($0.thresholds.digest - thresholds.digest) < 0.001
                    && abs($0.thresholds.urgent - thresholds.urgent) < 0.001
            }
        }
    }

    private var sensitivityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sensitivity").font(.headline)
                Spacer(minLength: 8)
                Button {
                    showsSensitivityInfo = true
                } label: {
                    Label("What is this?", systemImage: "info.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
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
                .labelsHidden()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Preset.allCases, id: \.self) { option in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(option.title)
                                .fontWeight(.semibold)
                                .frame(minWidth: 62, alignment: .leading)
                            Text(option.detail)
                        }
                        .font(.footnote)
                        .foregroundStyle(option == preset ? Color.primary : Color.secondary)
                        .accessibilityElement(children: .combine)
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
            } else if sensitivityError == nil {
                Text("Sensitivity loads from your server.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let sensitivityError {
                ErrorText(sensitivityError)
            }
        }
        .sunCard()
        .alert(
            "Lower sensitivity?",
            isPresented: Binding(get: { pendingLower != nil }, set: { if !$0 { pendingLower = nil } }),
            presenting: pendingLower
        ) { preset in
            Button("Lower to \(preset.title)", role: .destructive) { applyPreset(preset) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Lowering the reporting sensitivity will alert your accountability partners. We recommend you talk to them first, before making this change.")
        }
    }

    private var presetSelection: Binding<Preset?> {
        Binding(
            get: { settings.flatMap { Preset.matching($0.thresholds) } },
            set: { value in
                guard let value, let current = settings?.thresholds else { return }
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
        presetSave?.cancel()
        settings?.thresholds = value.thresholds
        presetSave = save(SettingsUpdate(thresholds: value.thresholds), sensitivity: true)
    }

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

    // MARK: - Start at login

    /// Sunshine starts at login while signed in; System Settings can turn that off, so the card says where.
    private var loginItemCard: some View {
        let on = model.loginItemStatus == .enabled
        return VStack(alignment: .leading, spacing: 10) {
            ChipRow(chip: on
                ? StatusChip(text: "On", color: Theme.sage)
                : StatusChip(text: "Off", color: Theme.coral)) {
                Label("Open at login", systemImage: "power")
                    .font(.headline)
            }
            if !on {
                Button("Open Login Items") {
                    MacSettingsLink.open(.loginItems)
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
            }
        }
        .sunCard()
    }

    // MARK: - Updates

    /// Automatic updates (Windows' Updates card): on by default.
    /// Sunshine Shield (Mac and Windows), off by default; the same switch as Home's card.
    private var shieldCard: some View {
        SunSection("Sunshine Shield") {
            HStack {
                Text("Sunshine Shield")
                Spacer()
                Toggle("Sunshine Shield", isOn: $shieldOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.sage)
                    .onChange(of: shieldOn) { _, on in SunshineShield.isOn = on }
            }
            Text("When Sunshine sees explicit content, it covers every screen and mutes the sound until the content has passed. From the cover you can quit an app or mark a false alarm. Your partners see the alert as concerning, with a note that Sunshine Shield blocked it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear { shieldOn = SunshineShield.isOn }
    }

    private var updatesCard: some View {
        SunSection("Updates") {
            Toggle("Automatic updates", isOn: $autoUpdate)
                .tint(Theme.sage)
                .onChange(of: autoUpdate) { _, on in Updater.shared.automatic = on }
            Text("Sunshine checks for a new version every 6 hours and installs it on its own.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Devices

    private var devicesCard: some View {
        SunSection("Devices") {
            if devices.isEmpty && deviceError == nil {
                Text("Loading your devices…").foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).lineLimit(1).truncationMode(.middle)
                        Text(Self.deviceDetail(device))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button {
                        deviceToRemove = device
                    } label: {
                        Image(systemName: "trash").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(device.name)")
                }
            }
            if let deviceError {
                ErrorText(deviceError)
            }
        }
        .confirmationDialog(
            "Remove \(deviceToRemove?.name ?? "this device")?",
            isPresented: Binding(get: { deviceToRemove != nil }, set: { if !$0 { deviceToRemove = nil } }),
            titleVisibility: .visible,
            presenting: deviceToRemove
        ) { device in
            Button("Remove", role: .destructive) { removeDevice(device) }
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
                // Already gone.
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
        SunSection("Account") {
            if let config = auth.config {
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.mode == .managed ? "Sunshine" : "Your own server")
                    Text(config.displayAddress)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Button("Sign out") { confirmSignOut = true }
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
                if accountBusy { ProgressView().controlSize(.small) } else { Label("Delete account", systemImage: "trash") }
            }
            .buttonStyle(SunButtonStyle(prominent: false))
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
            await model.signOut()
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
                model.manager.requestStop()
                auth.signOut()
            } catch {
                accountError = ErrorCopy.message(for: error)
            }
        }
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

/// Test mode (iOS's `TestModeCard`, in Settings from 1.7.13): for 60 minutes pictures of dogs and example.com
/// count as flags, on top of real monitoring.
struct TestModeCard: View {
    @Environment(AuthSession.self) private var auth
    let serverUntil: Date?

    @State private var testUntil: Date? = CaptureDefaults.testUntil
    @State private var testBusy = false
    @State private var testError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Test mode", systemImage: "pawprint")
                .font(.headline)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let until = testUntil, until > context.date {
                    running(remaining: until.timeIntervalSince(context.date))
                } else {
                    idle
                }
            }
            if let testError {
                ErrorText(testError)
            }
        }
        .onChange(of: serverUntil) { _, until in
            testUntil = until
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pictures of dogs count as flags for 60 minutes. Real monitoring keeps running.")
            Button(action: start) {
                if testBusy { ProgressView().controlSize(.small) } else { Text("Try a test") }
            }
            .buttonStyle(SunButtonStyle(compact: true))
            .disabled(testBusy)
        }
    }

    private func running(remaining: TimeInterval) -> some View {
        let seconds = max(0, Int(remaining.rounded(.up)))
        let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return VStack(alignment: .leading, spacing: 12) {
            ChipRow(chip: StatusChip(text: "Active", color: Theme.sage)) {
                Text("\(clock) left").font(.body.monospacedDigit())
            }
            Text("Open a picture of a dog. You get an email marked as a test; your partners don’t.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("End test", action: end)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .disabled(testBusy)
        }
    }

    private func start() {
        guard let api = auth.api, !testBusy else { return }
        testError = nil
        testBusy = true
        Task {
            defer { testBusy = false }
            do {
                testUntil = try await api.startTestMode()
            } catch {
                testError = ErrorCopy.message(for: error)
            }
        }
    }

    private func end() {
        guard let api = auth.api, !testBusy else { return }
        testError = nil
        testBusy = true
        Task {
            defer { testBusy = false }
            do {
                try await api.endTestMode()
                testUntil = nil
            } catch {
                testError = ErrorCopy.message(for: error)
            }
        }
    }
}
