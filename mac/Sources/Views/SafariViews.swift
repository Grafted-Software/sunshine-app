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
        let base = config?.pagesURL ?? ServerConfig.managedPagesURL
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

/// Safari setup's two steps, as iOS's `SafariSteps`, in the Mac's words: the switches in Safari's Extensions settings,
/// then one page in Safari, which waits for the first. No film or floating steps here: this window stays beside Safari's.
/// Re-reads every second while on screen. Setup and Home's "Check setup" sheet (`restart`) share it.
struct MacSafariSteps: View {
    @Environment(AuthSession.self) private var auth
    /// Home: prove setup again from when the sheet opened.
    var restart = false
    @Binding var setup: SafariSetup

    var body: some View {
        let isOn = setup.next != .turnOn
        let done = setup.next == .done
        VStack(spacing: 16) {
            step(1, "Set up the extension", done: isOn) {
                if !isOn {
                    row("Tick **Sunshine** in the list", setup.allowExtension)
                    row("Tick **Allow in Private Browsing**", setup.allowInPrivate, off: "Private windows aren't monitored yet.")
                    row("Click **Edit Websites**, then set **Other Websites** to **Allow**", setup.allWebsites, off: "Sunshine can't see web pages yet.")
                }
                if !done {
                    Button("Open Safari Settings") {
                        setup.trip = SafariSetup.Trip(step: .turnOn, at: Date())
                        MacSafari.openSettings()
                    }
                    .buttonStyle(SunButtonStyle(prominent: !isOn, compact: true))
                }
            }
            step(2, done ? "Safari is monitored" : "Confirm monitoring", done: done, waits: !isOn) {
                if !done {
                    Button("Check in Safari") {
                        setup.trip = SafariSetup.Trip(step: .check, at: Date())
                        MacSafari.openCheckPage(auth.config)
                    }
                    .buttonStyle(SunButtonStyle(compact: true))
                    .disabled(!isOn)
                }
            }
        }
        .animation(.smooth, value: setup)
        .task {
            if restart || CaptureDefaults.safariSetupStartedAt == nil {
                CaptureDefaults.safariSetupStartedAt = Date()
                setup = SafariSetup()
            }
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            setup.trip?.hasLeft = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    /// What Safari and the extension say. While the user is off in Safari, the steps stay as they left them.
    private func reload() async {
        let isOn = await MacSafari.isEnabled()
        guard !setup.isAway(inFront: NSApplication.shared.isActive) else { return }
        var next = setup
        next.comeBack()
        next.isOn = isOn
        next.seenAt = CaptureDefaults.safariPageSeenAt
        next.inPrivate = CaptureDefaults.safariPrivateAllowed
        next.startedAt = CaptureDefaults.safariSetupStartedAt
        if next != setup {
            setup = next
        }
    }

    private func step<Content: View>(
        _ number: Int, _ title: String, done: Bool, waits: Bool = false, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(done ? Theme.sage : Theme.accent.opacity(0.2))
                        .frame(width: 28, height: 28)
                    if done {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(number)")
                            .font(.callout.weight(.bold))
                    }
                }
                .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .accessibilityValue(done ? "Done" : "Not done")
            }
            .opacity(waits ? 0.5 : 1)
            content()
        }
        .saturation(waits ? 0 : 1)
        .sunCard()
    }

    /// One switch, with a ✓ once it's known to be on.
    private func row(_ text: LocalizedStringKey, _ mark: SafariSetup.Mark, off: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: mark == .on ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(mark == .on ? Theme.sage : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityValue(mark == .on ? "Done" : "Not done")
                if mark == .off, let off {
                    ErrorText(off)
                }
            }
        }
    }
}

/// Setup: Safari monitoring. Continue waits for the check.
struct SafariSetupPage: View {
    let onContinue: () -> Void
    @State private var setup = SafariSetup()

    var body: some View {
        SetupPage(title: "Safari monitoring", icon: "safari", canContinue: setup.next == .done, onContinue: onContinue) {
            MacSafariSteps(setup: $setup)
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
                    MacSafariSteps(restart: true, setup: $setup)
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
