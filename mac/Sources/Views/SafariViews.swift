import AppKit
import SafariServices
import SwiftUI

/// The Safari extension from the Mac app's side: whether Safari has it on, Safari's Extensions settings, and the
/// server's setup page opened in Safari (not the default browser). The proof that setup is done is the iOS one: the
/// extension ran in a regular and a private window since the checklist appeared (`CaptureDefaults`, App Group).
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

    /// The server's `/safari-check` page, with the Mac's steps (`on=mac`).
    static func openSetupPage(_ config: ServerConfig?) {
        let base = config?.baseURL ?? ServerConfig.managedURL
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.path = "/safari-check"
        parts?.query = "on=mac"
        guard let url = parts?.url else { return }
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Both window types seen after `since`. Nil never proves anything.
    static func proven(since start: Date?) -> Bool {
        guard let start, let regular = CaptureDefaults.safariRegularCheckAt,
              let inPrivate = CaptureDefaults.safariPrivateCheckAt else { return false }
        return regular > start && inPrivate > start
    }

    /// The extension's latest page ping or setup message.
    static var lastSeen: Date? {
        let active = CaptureDefaults.safariActiveUntil?.addingTimeInterval(-CaptureSampling.safariActiveSeconds)
        return [active, CaptureDefaults.safariExtensionSeenAt].compactMap { $0 }.max()
    }
}

/// Four numbered steps, as iOS's `SafariChecklist`, in the Mac's words. Step 1 ticks on its own (Safari says
/// whether the extension is on); the rest tick together once the extension has run in a regular and a private
/// window. Re-reads every second while on screen. Setup and Home's "Check setup" sheet (`restart`) share it.
struct MacSafariChecklist: View {
    @Environment(AuthSession.self) private var auth
    /// Home: prove setup again from when the sheet opened.
    var restart = false
    @Binding var proven: Bool
    @State private var enabled: Bool?

    private static let steps: [(title: String, detail: String)] = [
        ("Turn on Sunshine in Safari",
         "Click Open Safari Settings, then tick Sunshine in the list of extensions."),
        ("Allow it in private windows",
         "With Sunshine selected, tick Allow in Private Browsing."),
        ("Allow it on every website",
         "Click Edit Websites, then set Other Websites to Allow."),
        ("Confirm in Safari",
         "Click Open Safari to load the setup page. Then press Shift-Command-N and open any page in the private window."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                let done = proven || (index == 0 && enabled == true)
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(done ? Theme.sage : Theme.accent.opacity(0.2))
                            .frame(width: 28, height: 28)
                        if done {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                        } else {
                            Text("\(index + 1)")
                                .font(.callout.weight(.bold))
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.title)
                            .font(.headline)
                            .accessibilityValue(done ? "Done" : "Not done")
                        Text(step.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        action(index)
                    }
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, index == Self.steps.count - 1 ? 0 : 16)
            }
        }
        .sunCard()
        .task {
            if restart || CaptureDefaults.safariSetupStartedAt == nil {
                CaptureDefaults.safariSetupStartedAt = Date()
            }
            while !Task.isCancelled {
                proven = MacSafari.proven(since: CaptureDefaults.safariSetupStartedAt)
                enabled = await MacSafari.isEnabled()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func action(_ index: Int) -> some View {
        switch index {
        case 0:
            Button("Open Safari Settings", action: MacSafari.openSettings)
                .buttonStyle(SunButtonStyle(compact: true))
                .padding(.top, 4)
        case 3:
            Button("Open Safari") { MacSafari.openSetupPage(auth.config) }
                .buttonStyle(SunButtonStyle(compact: true))
                .padding(.top, 4)
        default:
            EmptyView()
        }
    }
}

/// Setup: Safari monitoring. Continue waits for the proof, as on iOS.
struct SafariSetupPage: View {
    let onContinue: () -> Void
    @State private var proven = false

    var body: some View {
        SetupPage(title: "Safari monitoring", icon: "safari", canContinue: proven, onContinue: onContinue) {
            MacSafariChecklist(proven: $proven)
        }
    }
}

/// Home and Settings: Safari monitoring's state, as iOS's `SafariMonitoringCard`. The extension counts as
/// monitoring while it has run in the last day.
struct MacSafariCard: View {
    @Environment(AuthSession.self) private var auth
    var alwaysShowsSetup = false
    @State private var showsChecklist = false
    @State private var proven = false

    private static let monitoringWindow: TimeInterval = 24 * 60 * 60

    var body: some View {
        TimelineView(.everyMinute) { context in
            let seen = MacSafari.lastSeen
            let active = seen.map { context.date.timeIntervalSince($0) < Self.monitoringWindow } ?? false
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
        .sheet(isPresented: $showsChecklist) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Safari monitoring")
                    .font(.title2.bold())
                ScrollView {
                    MacSafariChecklist(restart: true, proven: $proven)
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
