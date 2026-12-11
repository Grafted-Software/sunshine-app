import FamilyControls
import SwiftUI

/// Developer → Lock and background audio (1.7.1): the lock grace's switches
/// (`LockGrace`), its live state, and the tools to end or reset it. For the
/// on-device tests in the on-device test checklist. Every change and event is logged
/// as a `lock-` line (`scripts/lock-log-summary.py`).
struct LockTestsCard: View {
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var mode = LockGrace.mode
    @State private var holdSeconds = LockGrace.holdSeconds
    @State private var backstop = LockGrace.backstopOn
    @State private var backstopSeconds = LockGrace.backstopSeconds
    @State private var reshieldOnWake = LockGrace.reshieldOnWake
    @State private var shortcutResume = LockGrace.shortcutResume
    @State private var pickedCount = LockGrace.pickedApps.applicationTokens.count
    @State private var draft = FamilyActivitySelection()
    @State private var picking = false
    @State private var confirmReset = false

    /// Whether the backstop extension is in the app (it's in every build since 1.7.1).
    private static var monitorInstalled: Bool {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(
            atPath: plugins.appendingPathComponent("SunshineActivityMonitor.appex").path
        )
    }

    var body: some View {
        DevCard(title: "Lock and background audio", systemImage: "lock.iphone") {
            statusSection
            Divider()
            onLockSection
            if mode == .all || mode == .picked {
                Divider()
                backstopSection
            }
            Divider()
            unlockSection
            Divider()
            toolsSection
        }
        .familyActivityPicker(isPresented: $picking, selection: $draft)
        .onChange(of: picking) { _, open in
            guard !open else { return }
            LockGrace.pickedApps = draft
            pickedCount = draft.applicationTokens.count
        }
        .onChange(of: mode) { _, value in
            LockGrace.mode = value
            if value == .off {
                manager.endLockGrace(reason: "mode-off")
            }
        }
        .onChange(of: holdSeconds) { _, value in
            LockGrace.holdSeconds = value
        }
        .onChange(of: backstop) { _, value in
            LockGrace.backstopOn = value
        }
        .onChange(of: backstopSeconds) { _, value in
            LockGrace.backstopSeconds = value
        }
        .onChange(of: reshieldOnWake) { _, value in
            LockGrace.reshieldOnWake = value
        }
        .onChange(of: shortcutResume) { _, value in
            LockGrace.shortcutResume = value
        }
    }

    // MARK: - Sections

    private var statusSection: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            VStack(alignment: .leading, spacing: 10) {
                DevReadout(title: "Share", text: manager.broadcastState.rawValue)
                DevReadout(title: "Grace", text: Self.graceText(at: context.date))
                DevReadout(
                    title: "Backstop",
                    text: (Self.monitorInstalled ? "in this build" : "not in this build")
                        + (LockGrace.backstopArmed ? ", armed" : ", not armed")
                )
                DevReadout(title: "Last grace end", text: LockGrace.lastEnd ?? "none yet")
                DevReadout(title: "Last backstop", text: LockGrace.backstopFiredLine ?? "none yet")
            }
        }
    }

    @ViewBuilder private var onLockSection: some View {
        DevHeading("On lock")
        DevSetting(note: Self.modeNote(mode)) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Monitored apps")
                Picker("Monitored apps", selection: $mode) {
                    Text("Shield").tag(LockGraceMode.off)
                    Text("Hold").tag(LockGraceMode.hold)
                    Text("All open").tag(LockGraceMode.all)
                    Text("Picked").tag(LockGraceMode.picked)
                }
                .pickerStyle(.segmented)
            }
        }
        if mode == .hold {
            DevSetting(note: "How long the shields wait after the lock. The app can run for about 30 s once the share has stopped, so up to 25 s. Default: 20 s.") {
                Stepper(value: $holdSeconds, in: LockGrace.holdChoices, step: 5) {
                    DevValueRow(label: "Shield after", value: "\(holdSeconds) s")
                }
            }
        }
        if mode == .picked {
            DevSetting(note: "The apps that stay open while the phone is locked. Only apps count, not categories or websites. Pick ones that are monitored.") {
                HStack {
                    Button("Choose apps") {
                        Task {
                            guard await AppBlocker.shared.authorize() else { return }
                            draft = LockGrace.pickedApps
                            picking = true
                        }
                    }
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                    Spacer(minLength: 8)
                    Text(pickedCount == 1 ? "1 app" : "\(pickedCount) apps")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var backstopSection: some View {
        DevHeading("Backstop")
        DevSetting(note: Self.monitorInstalled
            ? "Screen Time puts the shields back after this much use of the open apps, even when Sunshine isn't running, and at midnight. Default: on."
            : "Needs the Screen Time monitor extension, which isn't in this install. Without it, an open app stays open until Sunshine runs again or the shortcut runs.") {
            Toggle("Backstop", isOn: $backstop)
                .tint(Theme.sage)
        }
        if backstop {
            DevSetting(note: "Use of the open apps before the backstop shields. Whether audio playing while locked counts as use is one of the tests. Default: 1 min.") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Shield after use of")
                    Picker("Shield after use of", selection: $backstopSeconds) {
                        ForEach(LockGrace.backstopChoices, id: \.self) { seconds in
                            Text(Self.duration(seconds)).tag(seconds)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }

    @ViewBuilder private var unlockSection: some View {
        DevHeading("Unlock")
        DevSetting(note: "When Sunshine runs again while apps are open (unlocked while it's still running, or opened), it restarts the share with your last choice if it can and the shields go up if that fails within 5 s. Otherwise they go up at once. Off, they stay open until the share is back, the backstop or the shortcut. Default: on.") {
            Toggle("Shield again when Sunshine wakes", isOn: $reshieldOnWake)
                .tint(Theme.sage)
        }
        DevSetting(note: "The Check Monitoring shortcut first tries to restart the paused share with your last choice, for up to 6 s, before it shields. To use it: Shortcuts → Automation → New → App → the app → Is Opened → Run Immediately, then Check Monitoring, If false, Share Screen. Default: on.") {
            Toggle("Shortcut tries the saved share", isOn: $shortcutResume)
                .tint(Theme.sage)
        }
    }

    @ViewBuilder private var toolsSection: some View {
        DevSetting(note: "Ends an open grace now and puts the shields back unless the share is on.") {
            HStack(spacing: 10) {
                Button("End grace now") {
                    manager.endLockGrace(reason: "developer")
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                Button("Reset") {
                    confirmReset = true
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .confirmationDialog("Reset lock tests?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive, action: reset)
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
    }

    // MARK: - Helpers

    private func reset() {
        manager.endLockGrace(reason: "developer-reset")
        LockGrace.resetSettings()
        mode = LockGrace.mode
        holdSeconds = LockGrace.holdSeconds
        backstop = LockGrace.backstopOn
        backstopSeconds = LockGrace.backstopSeconds
        reshieldOnWake = LockGrace.reshieldOnWake
        shortcutResume = LockGrace.shortcutResume
        pickedCount = 0
    }

    private static func graceText(at now: Date) -> String {
        guard let since = LockGrace.since else { return "none" }
        let seconds = Int(now.timeIntervalSince(since))
        return "apps open for \(duration(seconds)), locked=\(LockGrace.lockedState)"
    }

    private static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        if seconds % 60 == 0 { return "\(seconds / 60) min" }
        return "\(seconds / 60) min \(seconds % 60) s"
    }

    private static func modeNote(_ mode: LockGraceMode) -> String {
        switch mode {
        case .off:
            return "Shield: the shields go up as soon as a lock stops the share."
        case .hold:
            return "Hold: every monitored app stays open for a set time after the lock, then the shields go up. If audio stops at that moment, the shield is what stops it."
        case .all:
            return "All open: every monitored app stays open while the phone is locked. The shields go back up when Sunshine runs again, the shortcut runs or the backstop fires. Default, unless the server's tuning says otherwise."
        case .picked:
            return "Picked: only the apps chosen below stay open while the phone is locked; the rest are shielded at once. The shields go back up as with All open."
        }
    }
}
