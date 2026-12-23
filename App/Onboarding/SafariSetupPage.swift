import SafariServices
import SwiftUI
import UIKit

/// The Safari extension from the app's side: whether Safari has it on, its page in Settings, and the check page.
enum SafariExtension {
    static let id = "com.graftedsoftware.sunshine.safari"

    /// Safari's answer, or nil when it can't say.
    static func isOn() async -> Bool? {
        try? await SFSafariExtensionManager.stateOfExtension(withIdentifier: id).isEnabled
    }

    /// Settings, on the extension's own page, with its three switches (iOS 26.2).
    static func openSettings() async throws {
        try await SFSafariSettings.openExtensionsSettings(forIdentifiers: [id])
    }

    /// `/safari-check` on the signed-in server, which shows what the extension answers there. Any page proves setup;
    /// this one also says so. In Safari itself: extensions don't run in an app's own Safari view.
    static func checkPage(_ config: ServerConfig?) -> URL {
        guard let base = config?.baseURL,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else {
            return URL(string: "x-safari-https://www.apple.com")!
        }
        parts.path = "/safari-check"
        parts.query = "v=2" // without it, the page that older apps need
        // x-safari-https forces Safari over the default browser; iOS has no x-safari-http.
        if scheme == "https" { parts.scheme = "x-safari-https" }
        return parts.url ?? URL(string: "x-safari-https://www.apple.com")!
    }
}

/// Page 4: Safari setup. One button at a time (Dec 23, after the owner's test: it wasn't clear what was happening):
/// Settings, then one page in Safari, then Continue. Not now before that (1.7.14), since Home's Safari card
/// finishes setup later.
struct SafariSetupPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav

    var body: some View {
        let done = flow.safari.next == .done
        // The halo turns sage with a ✓ once setup is proven.
        OnboardingPage(nav: nav, title: "Safari monitoring", width: 680, icon: "safari", iconDone: done) {
            SafariChecklist()
        } footer: {
            if done {
                Button("Continue", action: nav.next)
                    .buttonStyle(SunButtonStyle())
            } else {
                SafariSetupButton()
                Button("Not now", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
        }
    }
}

/// What to do next: the switches in Settings, then the check page.
private struct SafariSetupButton: View {
    @Environment(OnboardingFlow.self) private var flow
    @Environment(AuthSession.self) private var auth

    var body: some View {
        if flow.safari.next == .check {
            Button("Check in Safari") {
                flow.openSafariCheck(auth.config)
            }
            .buttonStyle(SunButtonStyle())
        } else {
            Button("Open Settings") {
                Task { await flow.openSafariSettings() }
            }
            .buttonStyle(SunButtonStyle())
        }
    }
}

/// The three switches on Sunshine's page in Safari's settings, in its order and words. Each ticks once it's known to
/// be on; one the check found off says what that means. Re-reads every second while on screen. Onboarding and
/// Settings' "Check setup" sheet (`restart`), which has the button here, share it.
struct SafariChecklist: View {
    @Environment(OnboardingFlow.self) private var flow
    /// Settings: prove setup again from when the sheet opened.
    var restart = false

    var body: some View {
        let setup = flow.safari
        let done = setup.next == .done
        VStack(alignment: .leading, spacing: 16) {
            if done && restart {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.sage)
                        .accessibilityHidden(true)
                    Text("Safari is monitored")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Theme.sage.opacity(0.25), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            VStack(alignment: .leading, spacing: 16) {
                if !done {
                    Text(flow.safariByHand
                        ? "Tap Open Settings, go back to Apps, then tap Safari → Extensions → Sunshine:"
                        : "On Sunshine's page in Safari's settings:")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                row(1, "Turn on **Allow Extension**", setup.allowExtension)
                row(2, "Turn on **Allow in Private Browsing**", setup.allowInPrivate, off: "Private tabs aren't monitored yet.")
                row(3, "Set **All Websites** to **Allow**", setup.allWebsites, off: "Sunshine can't see web pages yet.")
                if setup.next == .check {
                    Button("Open Settings") {
                        Task { await flow.openSafariSettings() }
                    }
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sunCard()
            if restart && !done {
                SafariSetupButton()
            }
        }
        .animation(.smooth, value: setup)
        .sensoryFeedback(.success, trigger: done) { _, isDone in isDone }
        .task {
            flow.safariStepAppeared(restart: restart)
            while !Task.isCancelled {
                await flow.reloadSafari()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(_ number: Int, _ text: LocalizedStringKey, _ mark: SafariSetup.Mark, off: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 14) {
            StepBadge(number: number, done: mark == .on)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityValue(mark == .on ? "Done" : "Not done")
                if mark == .off, let off {
                    ErrorText(off)
                }
            }
            .padding(.top, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
