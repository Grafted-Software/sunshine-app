import SwiftUI
import UIKit

/// Page 4: Safari setup. Continue once the check page proves it; Not now
/// before that (1.7.14), since Home's Safari card finishes setup later.
struct SafariSetupPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav

    var body: some View {
        // The halo turns sage with a ✓ once setup is proven, in place of the
        // checklist's banner, so nothing shifts down.
        OnboardingPage(nav: nav, title: "Safari monitoring", width: 680, icon: "safari", iconDone: flow.checks.safariDone) {
            SafariChecklist(showsBanner: false)
        } footer: {
            let done = flow.checks.safariDone
            Button(done ? "Continue" : "Not now", action: nav.next)
                .buttonStyle(SunButtonStyle(prominent: done))
        }
    }
}

/// One card of four numbered steps, each with a line of how-to. Steps 1–3
/// can't be detected, so nothing ticks one by one: once the extension has run
/// in a regular and a Private tab, every step turns done together. Re-reads
/// every second while on screen (and on foreground, via `OnboardingPage`/the
/// sheet's scene). Onboarding and Settings' "Check setup" sheet (`restart`)
/// share it. Sized to fit an iPhone page without scrolling.
struct SafariChecklist: View {
    @Environment(OnboardingFlow.self) private var flow
    @Environment(AuthSession.self) private var auth
    /// Settings: prove setup again from when the sheet opened.
    var restart = false
    /// The "Safari is set up" banner; onboarding shows it in its halo instead.
    var showsBanner = true

    /// The server's static setup page, which says to open a Private tab next.
    /// Loading it (like any page) proves the regular tab; it never talks to the
    /// app. iOS has no way to open a Private tab from an app.
    static func setupPage(_ config: ServerConfig?) -> URL {
        guard let base = config?.baseURL,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased() else {
            return URL(string: "x-safari-https://www.apple.com")!
        }
        parts.path = "/safari-check"
        parts.query = nil
        // x-safari-https forces Safari over the default browser; iOS has no x-safari-http.
        if scheme == "https" { parts.scheme = "x-safari-https" }
        return parts.url ?? URL(string: "x-safari-https://www.apple.com")!
    }

    private static let steps: [(title: String, detail: String)] = [
        ("Find the Sunshine extension",
         "Tap Open Settings, go back to Apps, then tap Safari → Extensions → Sunshine."),
        ("Turn it on everywhere",
         "Turn on Allow Extension, then turn on Allow in Private Browsing."),
        ("Allow it on every website",
         "Under Permissions, tap All Websites and choose Allow."),
        ("Confirm in Safari",
         "Tap Open Safari to load the setup page. Then tap the Tabs button, switch to Private, and open any page."),
    ]

    var body: some View {
        let done = flow.checks.safariDone
        VStack(alignment: .leading, spacing: 12) {
            if done && showsBanner {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.sage)
                        .accessibilityHidden(true)
                    Text("Safari is set up")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Theme.sage.opacity(0.25), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    let last = index == Self.steps.count - 1
                    HStack(alignment: .top, spacing: 14) {
                        // A thin rail joins the numbers into one sequence.
                        VStack(spacing: 4) {
                            StepBadge(number: index + 1, done: done)
                            if !last {
                                Capsule()
                                    .fill(Theme.accent.opacity(0.3))
                                    .frame(width: 2)
                                    .frame(maxHeight: .infinity)
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title)
                                .font(.headline)
                                .accessibilityValue(done ? "Done" : "Not done")
                            Text(step.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            action(index)
                        }
                        .padding(.top, 5)
                        .padding(.bottom, last ? 0 : 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // The row's own height, so the rail can stretch to it.
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .sunCard()
            .opacity(done ? 0.55 : 1)
        }
        .animation(.smooth, value: done)
        .sensoryFeedback(.success, trigger: done) { _, isDone in isDone }
        .task {
            flow.safariChecklistAppeared(restart: restart)
            while !Task.isCancelled {
                flow.reload()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func action(_ index: Int) -> some View {
        switch index {
        case 0:
            Button("Open Settings", action: openAppSettings)
                .buttonStyle(SunButtonStyle(compact: true))
                .padding(.top, 4)
        case 3:
            Button("Open Safari") {
                UIApplication.shared.open(Self.setupPage(auth.config))
            }
            .buttonStyle(SunButtonStyle(compact: true))
            .padding(.top, 4)
        default:
            EmptyView()
        }
    }
}
