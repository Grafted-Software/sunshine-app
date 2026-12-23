import AppKit
import SafariServices
import SwiftUI

/// The Safari extension from the Mac app's side: whether Safari has it on, Safari's Extensions settings, and the
/// server's check page opened in Safari (not the default browser). What setup asks for next, and what proves it, is
/// iOS's (`SafariSetup`).
enum MacSafari {
    static let extensionID = "com.graftedsoftware.sunshine.safari"

    /// Safari's answer, or nil when it can't say (Safari never opened, or the extension not registered yet).
    static func isEnabled() async -> Bool? {
        await withCheckedContinuation { done in
            SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: extensionID) { state, error in
                done.resume(returning: error == nil ? state?.isEnabled : nil)
            }
        }
    }

    static func openSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: extensionID) { error in
            if let error {
                CaptureLog.line("mac-safari-settings-failed \(error.localizedDescription)")
            }
        }
    }

    /// The server's `/safari-check` page, which shows what the extension answers there.
    static func openCheckPage(_ config: ServerConfig?) {
        let base = config?.baseURL ?? ServerConfig.managedURL
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.path = "/safari-check"
        parts?.query = "on=mac&v=2" // an older self-hosted server shows the Mac's steps
        guard let url = parts?.url else { return }
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// The extension's latest page ping or setup message.
    static var lastSeen: Date? {
        let active = CaptureDefaults.safariActiveUntil?.addingTimeInterval(-CaptureSampling.safariActiveSeconds)
        return [active, CaptureDefaults.safariExtensionSeenAt].compactMap { $0 }.max()
    }
}

/// The three switches in Safari's Extensions settings, as iOS's `SafariChecklist`, in the Mac's words, and one button at
/// a time: Safari's settings, then the check page. Re-reads every second while on screen. Setup and Home's "Check
/// setup" sheet (`restart`) share it.
struct MacSafariChecklist: View {
    @Environment(AuthSession.self) private var auth
    /// Home: prove setup again from when the sheet opened.
    var restart = false
    @Binding var setup: SafariSetup

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if setup.next == .done {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.sage)
                        .accessibilityHidden(true)
                    Text("Safari is monitored")
                        .font(.headline)
                }
            } else {
                Text("In Safari's Extensions settings:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            row(1, "Tick **Sunshine** in the list", setup.allowExtension)
            row(2, "Tick **Allow in Private Browsing**", setup.allowInPrivate, off: "Private windows aren't monitored yet.")
            row(3, "Click **Edit Websites**, then set **Other Websites** to **Allow**", setup.allWebsites, off: "Sunshine can't see web pages yet.")
            if setup.next == .check {
                HStack(spacing: 10) {
                    Button("Check in Safari") {
                        setup.checkedAt = Date()
                        MacSafari.openCheckPage(auth.config)
                    }
                    .buttonStyle(SunButtonStyle(compact: true))
                    settingsButton(prominent: false)
                }
            } else if setup.next == .turnOn {
                settingsButton(prominent: true)
            }
        }
        .sunCard()
        .animation(.smooth, value: setup)
        .task {
            if restart || CaptureDefaults.safariSetupStartedAt == nil {
                CaptureDefaults.safariSetupStartedAt = Date()
                setup = SafariSetup()
            }
            while !Task.isCancelled {
                let isOn = await MacSafari.isEnabled()
                var next = setup
                next.isOn = isOn
                next.seenAt = CaptureDefaults.safariPageSeenAt
                next.inPrivate = CaptureDefaults.safariPrivateAllowed
                next.startedAt = CaptureDefaults.safariSetupStartedAt
                if next != setup {
                    setup = next
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func settingsButton(prominent: Bool) -> some View {
        Button("Open Safari Settings") {
            setup.settingsAt = Date()
            MacSafari.openSettings()
        }
        .buttonStyle(SunButtonStyle(prominent: prominent, compact: true))
    }

    private func row(_ number: Int, _ text: LocalizedStringKey, _ mark: SafariSetup.Mark, off: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(mark == .on ? Theme.sage : Theme.accent.opacity(0.2))
                    .frame(width: 28, height: 28)
                if mark == .on {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(number)")
                        .font(.callout.weight(.bold))
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityValue(mark == .on ? "Done" : "Not done")
                if mark == .off, let off {
                    ErrorText(off)
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Setup: Safari monitoring. Continue waits for the check.
struct SafariSetupPage: View {
    let onContinue: () -> Void
    @State private var setup = SafariSetup()

    var body: some View {
        SetupPage(title: "Safari monitoring", icon: "safari", canContinue: setup.next == .done, onContinue: onContinue) {
            MacSafariChecklist(setup: $setup)
        }
    }
}

/// Home and Settings: Safari monitoring's state, as iOS's `SafariMonitoringCard`. The extension counts as
/// monitoring while it's on and has run in the last day.
struct MacSafariCard: View {
    @Environment(AuthSession.self) private var auth
    var alwaysShowsSetup = false
    @State private var showsChecklist = false
    @State private var setup = SafariSetup()
    /// Safari's own answer; nil until it's in.
    @State private var isOn: Bool?

    private static let monitoringWindow: TimeInterval = 24 * 60 * 60

    var body: some View {
        TimelineView(.everyMinute) { context in
            let seen = MacSafari.lastSeen
            let recent = seen.map { context.date.timeIntervalSince($0) < Self.monitoringWindow } ?? false
            let active = recent && isOn != false
            VStack(alignment: .leading, spacing: 12) {
                ChipRow(chip: active
                    ? StatusChip(text: "Active", color: Theme.sage)
                    : StatusChip(text: "Not Active", color: Theme.coral)) {
                    Label("Safari monitoring", systemImage: "safari")
                        .font(.headline)
                }
                Text(Self.status(seen))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if alwaysShowsSetup || !active {
                    Button("Check setup") { showsChecklist = true }
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sunCard()
        .task {
            isOn = await MacSafari.isEnabled()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { isOn = await MacSafari.isEnabled() }
        }
        .sheet(isPresented: $showsChecklist) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Safari monitoring")
                    .font(.title2.bold())
                ScrollView {
                    MacSafariChecklist(restart: true, setup: $setup)
                        .environment(auth)
                }
                HStack {
                    Spacer()
                    Button("Done") { showsChecklist = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 520, height: 560)
            .sunScreen()
        }
    }

    private static func status(_ seen: Date?) -> String {
        guard let seen else { return "Not seen yet" }
        let today = Calendar.current.isDateInToday(seen)
        return "Last active " + seen.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
    }
}
