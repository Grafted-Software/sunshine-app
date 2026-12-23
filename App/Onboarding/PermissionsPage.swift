import SwiftUI
import UserNotifications

/// Page 3: Screen Time and notifications. One Continue asks for both, one after the other, and goes on (Dec 23; each
/// had a button of its own, and a third row sent people to Settings for Apple's check, which hasn't counted since
/// 1.7.13). Both are optional since 1.7.14 (App Review 5.1.1(iv) and 4.5.4): the button says Continue, not Allow,
/// and goes on whatever was chosen. One card of rows (1.6.0): an icon and the reason; a granted row's icon turns
/// into a green ✓.
struct PermissionsPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav
    @State private var asking = false

    var body: some View {
        let checks = flow.checks
        OnboardingPage(nav: nav, title: "Permissions", width: 680, icon: "lock.fill") {
            VStack(alignment: .leading, spacing: 16) {
                PermissionRow(
                    icon: "hourglass",
                    title: "Screen Time",
                    detail: "Sunshine needs Screen Time access in order to block iOS Apps unless monitoring is active.",
                    state: checks.screenTime
                )
                Divider()
                PermissionRow(
                    icon: "bell",
                    title: "Notifications",
                    detail: "Warns you when something concerning is on your screen.",
                    state: checks.notifications,
                    settingsHint: "In Settings, tap Notifications, then turn on Allow Notifications."
                )
            }
            .sunCard()
            .animation(.smooth, value: checks)
        } footer: {
            PendingButton(title: "Continue", pending: asking, action: ask)
        }
    }

    /// iOS's prompts for what hasn't been answered yet, then the next page.
    private func ask() {
        guard !asking else { return }
        asking = true
        Task {
            if flow.checks.screenTime != .done {
                await AppBlocker.shared.authorize()
            }
            if flow.checks.notifications == .missing {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            }
            await flow.refresh()
            asking = false
            nav.next()
        }
    }
}

/// One permission: an icon (a green ✓ once granted), the title and reason.
/// Denied: the how-to and Open Settings sit under the reason.
private struct PermissionRow: View {
    let icon: String
    let title: String
    let detail: String
    let state: StepState
    var settingsHint: String?

    var body: some View {
        let done = state == .done
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(done ? Theme.sage : Theme.accent.opacity(0.18))
                Image(systemName: done ? "checkmark" : icon)
                    .font(.system(size: 15, weight: done ? .bold : .regular))
                    .foregroundStyle(done ? Theme.ink : Theme.accent)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 36, height: 36)
            .animation(.spring(duration: 0.45, bounce: 0.5), value: done)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .accessibilityValue(done ? "Done" : "Not done")
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state == .needsSettings {
                    if let settingsHint {
                        Text(settingsHint)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open Settings", action: openAppSettings)
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sensoryFeedback(.success, trigger: state) { _, new in new == .done }
    }
}
