import SwiftUI

/// Page 5: the apps that need monitoring. Screen Time access is Permissions'
/// gate; if it was revoked since, Add apps asks again (`appsPicker`). The apps
/// panel is always there: grey with "0 apps chosen" and Add apps, then sage
/// with a ✓, the count, the settings hint and Change apps. Continue waits for it.
struct BlockedAppsPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav

    @State private var picking = false

    var body: some View {
        let checks = flow.checks
        let chosen = checks.blockedCount > 0
        OnboardingPage(nav: nav, title: "App Monitoring", width: 680, icon: "lock.app.dashed") {
            VStack(spacing: 14) {
                Text("Choose which apps you think should require monitoring to use. These will be blocked unless you start a screen share with the Sunshine app.")
                    .font(.title3.weight(.semibold))
                Text("We recommend that you select any apps that could lead to a relapse. Be honest with yourself and your accountability partner and remember that purity is worth the inconvenience.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("You should decide these with your accountability partner. They should know which apps are not being monitored.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)

            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(chosen ? Theme.sage : Color.primary.opacity(0.1))
                    Image(systemName: chosen ? "checkmark" : "square.grid.2x2")
                        .font(.system(size: 18, weight: chosen ? .bold : .regular))
                        .foregroundStyle(chosen ? Theme.ink : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                Text(Self.chosen(checks.blockedCount))
                    .font(.title3.weight(.semibold))
                if chosen {
                    Text("You can add apps to the monitoring list any time from the settings page.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(chosen ? "Change apps" : "Add apps") {
                    picking = true
                }
                .buttonStyle(SunButtonStyle(prominent: !chosen, compact: true))
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 20)
            .background(
                chosen ? Theme.sage.opacity(0.25) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .sensoryFeedback(.success, trigger: checks.blockedCount) { old, new in old == 0 && new > 0 }
        } footer: {
            // Not now until apps are chosen (1.7.14); Settings adds them later.
            let done = checks.blockedAppsDone
            Button(done ? "Continue" : "Not now", action: nav.next)
                .buttonStyle(SunButtonStyle(prominent: done))
        }
        .animation(.smooth, value: checks.blockedCount > 0)
        .appsPicker(isPresented: $picking)
        .onChange(of: picking) { _, open in
            // After the picker commits (or access is refused). Apps already chosen
            // with blocking off (a rerun) turn on here, so the step can pass.
            guard !open else { return }
            let blocker = AppBlocker.shared
            if blocker.approved && blocker.count > 0 && !blocker.enabled {
                blocker.setEnabled(true)
            }
            Task { await flow.refresh() }
        }
    }

    private static func chosen(_ count: Int) -> String {
        "\(count) app\(count == 1 ? "" : "s") chosen"
    }
}
