#if DEBUG
import SwiftUI

/// App Store screenshots (Debug builds only; Codemagic `ios-screenshots`).
/// Launched with `-screenshot <scene> -screenshotServer <url>`, the app signs
/// in to a local mock server (`scripts/screenshot-server.py`) with made-up
/// partners, alerts and devices, and shows one real screen with sharing on.
/// `-screenshotAnchor <0…1>` sets where a long page starts scrolled.
enum ScreenshotMode {
    static let scene: String? = value(after: "-screenshot")

    static var anchor: UnitPoint {
        value(after: "-screenshotAnchor").flatMap(Double.init).map { UnitPoint(x: 0.5, y: $0) } ?? .top
    }

    /// Before `AuthSession` reads the server and the token.
    static func seed() {
        guard scene != nil, let server = value(after: "-screenshotServer").flatMap(URL.init(string:)) else { return }
        CaptureDefaults.serverConfig = ServerConfig(mode: .managed, baseURL: server)
        Keychain.screenshotToken = "screenshots"
        CaptureDefaults.onboardingComplete = true
        CaptureDefaults.safariExtensionSeenAt = Date().addingTimeInterval(-3 * 60)
    }

    private static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
}

/// One screen, dressed as `ContentView` dresses its pages.
struct ScreenshotRoot: View {
    let scene: String

    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(SyncQueue.self) private var syncQueue
    @Environment(\.horizontalSizeClass) private var width
    @State private var flow = OnboardingFlow()

    var body: some View {
        NavigationStack {
            content
        }
        .background(Theme.background.ignoresSafeArea())
        .fontDesign(.rounded)
        .tint(Color.primary)
        .largeScreenType()
        .environment(flow)
        .defaultScrollAnchor(ScreenshotMode.anchor)
        .onAppear {
            manager.showSharingForScreenshots()
            // Home asks for notifications when blocking is on; only the pages that show it.
            if scene == "settings" || scene == "apps" || scene == "automation" {
                AppBlocker.shared.showForScreenshots(count: 6)
                flow.reload()
            }
            syncQueue.flush(reason: "screenshot")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch scene {
        case "reports":
            ReportsView()
        case "settings":
            SettingsView()
        case "how":
            HowItWorksPage(nav: Self.nav(0))
        case "partner":
            PartnerSetupView(nav: Self.nav(1))
        case "permissions":
            PermissionsPage(nav: Self.nav(2))
        case "safari":
            SafariSetupPage(nav: Self.nav(3))
        case "apps":
            BlockedAppsPage(nav: Self.nav(4))
        case "automation":
            ShareAutomationPage(nav: Self.nav(5))
        case "question":
            ShortcutQuestion(app: "YouTube") { _ in }
        case "change":
            ChangePage(nav: Self.nav(6)) {}
        case "shield":
            ShieldPreview(scale: 1, contentWidth: width == .regular ? 380 : nil)
                .ignoresSafeArea()
                .toolbar(.hidden, for: .navigationBar)
        case "welcome":
            WelcomeView {}
        default:
            HomeView()
        }
    }

    private static func nav(_ step: Int) -> OnboardingNav {
        OnboardingNav(step: step, back: {}, next: {})
    }
}
#endif
