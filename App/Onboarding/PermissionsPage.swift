import SwiftUI
import UserNotifications

/// Page 3: Screen Time, notifications and Sensitive Content Warning (turned
/// on in Settings → Apps → Sunshine). All optional since 1.7.14 (App Review
/// 5.1.1(iv) and 4.5.4): each row's button says Continue, not Allow, and the
/// page's Continue works whatever the user chose. One card of
/// three rows (1.6.0): an icon, the reason, and the action at the right end; a
/// granted row's icon turns into a green ✓ and its action goes away. The
/// Settings screenshot sits small under its own row until it's on.
struct PermissionsPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav
    /// `AppBlocker.authorize()` is in flight.
    @State private var authorizing = false

    var body: some View {
        let checks = flow.checks
        OnboardingPage(nav: nav, title: "Permissions", width: 680, icon: "lock.fill") {
            VStack(alignment: .leading, spacing: 16) {
                PermissionRow(
                    icon: "hourglass",
                    title: "Screen Time",
                    detail: "Sunshine needs Screen Time access in order to block iOS Apps unless monitoring is active.",
                    state: checks.screenTime
                ) {
                    PendingButton(title: "Continue", pending: authorizing, action: allowScreenTime)
                }
                Divider()
                PermissionRow(
                    icon: "bell",
                    title: "Notifications",
                    detail: "Warns you when something concerning is on your screen.",
                    state: checks.notifications,
                    settingsHint: "In Settings, tap Notifications, then turn on Allow Notifications."
                ) {
                    Button("Continue", action: allowNotifications)
                        .buttonStyle(SunButtonStyle(compact: true))
                }
                Divider()
                // Opens Settings, so it says so; the quiet button.
                PermissionRow(
                    icon: "eye.slash",
                    title: "Sensitive Content Warning",
                    detail: "Stronger detection, using Apple's on-device check.",
                    state: checks.sensitiveContent
                ) {
                    Button("Open Settings", action: openAppSettings)
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
                if checks.sensitiveContent != .done {
                    screenshot
                        .padding(.leading, 50)
                }
            }
            .sunCard()
            .animation(.smooth, value: checks)
        } footer: {
            Button("Continue", action: nav.next)
                .buttonStyle(SunButtonStyle())
        }
    }

    /// Where the switch is, small: a hint, not a figure.
    private var screenshot: some View {
        // Light and dark variants in the asset catalog follow the theme.
        Image("SensitiveContentSetting")
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 260, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
            .accessibilityHidden(true)
    }

    private func allowScreenTime() {
        guard !authorizing else { return }
        authorizing = true
        Task {
            await AppBlocker.shared.authorize()
            await flow.refresh()
            authorizing = false
        }
    }

    private func allowNotifications() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await flow.refresh()
        }
    }
}

/// One permission: an icon (a green ✓ once granted), the title and reason,
/// and the action at the right end. Denied: the how-to and Open Settings sit
/// under the reason instead.
private struct PermissionRow<Action: View>: View {
    let icon: String
    let title: String
    let detail: String
    let state: StepState
    var settingsHint: String?
    @ViewBuilder let action: Action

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

            if state == .missing {
                action
                    .fixedSize()
            }
        }
        .sensoryFeedback(.success, trigger: state) { _, new in new == .done }
    }
}
