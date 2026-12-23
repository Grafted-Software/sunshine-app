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

    /// Settings, on the extension's own page, with its three switches (iOS 26.2). On an iPhone it has stopped one page
    /// short, on Safari's list of extensions (Dec 23), as others found (FB21458882).
    static func openSettings() async throws {
        try await SFSafariSettings.openExtensionsSettings(forIdentifiers: [id])
    }

    /// `/safari-check` on the signed-in server, which shows what the extension answers there. Any page proves setup;
    /// this one also says so. In Safari itself: extensions don't run in an app's own Safari view.
    static func checkPage(_ config: ServerConfig?) -> URL {
        guard let base = config?.pagesURL,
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

/// Page 4: Safari setup. Not now until it's done (1.7.14), since Home's Safari card finishes it later.
struct SafariSetupPage: View {
    @Environment(OnboardingFlow.self) private var flow
    let nav: OnboardingNav

    var body: some View {
        OnboardingPage(nav: nav, title: "Safari monitoring", width: 680) {
            SafariSteps()
        } footer: {
            if flow.safari.next == .done {
                Button("Continue", action: nav.next)
                    .buttonStyle(SunButtonStyle())
            } else {
                Button("Not now", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
        }
    }
}

/// Safari setup's two steps, each with its button (Dec 23, the owner's): the extension's switches in Settings, with a
/// film of them here and the steps floating there, then one page in Safari, which waits for the first. Re-reads every
/// second while on screen. Onboarding and Settings' "Check setup" sheet (`restart`) share it.
struct SafariSteps: View {
    @Environment(OnboardingFlow.self) private var flow
    @Environment(AuthSession.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    /// Settings: prove setup again from when the sheet opened.
    var restart = false
    @State private var floating = FloatingSteps()
    /// From the tap on Open Settings until Settings opens.
    @State private var isLeaving = false
    /// False for the first second, when what is already on isn't news: no animation, no haptic.
    @State private var isSettled = false

    var body: some View {
        let setup = flow.safari
        let isOn = setup.next != .turnOn
        let done = setup.next == .done
        VStack(spacing: 16) {
            step(1, "Set up the extension", done: isOn) {
                if !isOn {
                    if setup.allWebsites == .off {
                        ErrorText("Sunshine can't see web pages yet. Set All Websites to Allow.")
                    } else if setup.allowInPrivate == .off {
                        ErrorText("Private tabs aren't monitored yet. Turn on Allow in Private Browsing.")
                    }
                    if flow.safariByHand {
                        Text("If Settings opens on Sunshine's page, go back to Apps, then tap Safari → Extensions.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    SafariGuide(floating: floating)
                    Button("Open Settings", action: openSettings)
                        .buttonStyle(SunButtonStyle())
                } else if !done {
                    Button("Open Settings", action: openSettings)
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
            }
            step(2, done ? "Safari is monitored" : "Confirm monitoring", done: done, waits: !isOn) {
                if !done {
                    Button("Check in Safari") {
                        flow.openSafariCheck(auth.config)
                    }
                    .buttonStyle(SunButtonStyle())
                    .disabled(!isOn)
                }
            }
        }
        .animation(isSettled ? .smooth : nil, value: setup)
        .sensoryFeedback(.success, trigger: setup.next) { _, next in isSettled && next != .turnOn }
        .task {
            flow.safariStepAppeared(restart: restart)
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(1))
                isSettled = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await reload() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            flow.leftForSafari()
        }
    }

    /// The steps go up to float over Settings, then Settings opens: on Safari's extensions, or if iOS won't, on
    /// Sunshine's own page there, with the steps from that page.
    private func openSettings() {
        guard !isLeaving else { return }
        isLeaving = true
        Task {
            await floating.start()
            isLeaving = false
            if await !flow.openSafariSettings() {
                floating.show(1)
                openAppSettings()
            }
        }
    }

    private func reload() async {
        guard !isLeaving, !flow.isAwayInSafari else { return }
        await floating.stop()
        await flow.reloadSafari()
    }

    private func step<Content: View>(
        _ number: Int, _ title: String, done: Bool, waits: Bool = false, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                StepBadge(number: number, done: done)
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
}
