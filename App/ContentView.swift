import SwiftUI

struct ContentView: View {
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager

    /// Nil until the user moves; the start route then comes from the auth state.
    @State private var route: AppRoute?
    /// Server set on Connect to a server, for Sign in (Sunshine until then).
    @State private var server: ServerConfig?
    @State private var flow = OnboardingFlow()
    /// How the next root swap animates; set a beat before the route changes.
    @State private var motion = RouteMotion.fade
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            // Not old enough, whatever page this would be.
            if auth.age == .child {
                AgeView(server: signInServer)
            } else {
                rootView
            }
        }
        // A new route is a new stack, so nothing pushed (Settings) survives a sign-out.
        .id(currentRoute)
        .transition(transition)
        // Both pages are opaque cream; this fills any gap under a crossfade so
        // nothing white shows through mid-transition.
        .background(Theme.background.ignoresSafeArea())
        .fontDesign(.rounded)
        // Amber text on cream is too faint, so system chrome (back buttons, toolbar
        // text) uses the primary color; amber stays on fills, icons and sliders.
        .tint(Color.primary)
        .largeScreenType()
        .environment(flow)
        .overlay {
            // Over the whole stack, so a screen left pushed (Reports, Settings) doesn't
            // show around the share prompt either. Home, as the root swap below, and
            // the page where the shortcut is set up, which can ask from then on.
            if (currentRoute == .home || currentRoute == .quickStart) && showShareOnly {
                ShareConsentBackdrop(quiet: manager.shortcutCover)
            } else if manager.showSwipeBackHint {
                SwipeBackHint()
                    .onTapGesture { manager.showSwipeBackHint = false }
            }
        }
        .task { await auth.checkStoreAge() }
        .onChange(of: auth.age) { _, age in
            if age == .child { manager.requestStop() }
        }
        .onChange(of: flow.showsAgain) { _, again in
            if again {
                flow.showsAgain = false
                go(AppRoute.guided[0])
            }
        }
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if !signedIn {
                // Covers a 401 too; requestStop is idempotent.
                manager.requestStop()
                // No server after Settings → Developer reset: start over on Sign in to Sunshine.
                if auth.config == nil {
                    server = nil
                }
                go(.signIn)
            }
        }
    }

    private var signInServer: ServerConfig {
        server ?? auth.config ?? ServerConfig(mode: .managed, baseURL: ServerConfig.managedURL)
    }

    private var currentRoute: AppRoute {
        if let route { return route }
        // No intro since Dec 14 (0.3.1 round): a new install opens on Sign in.
        guard auth.isSignedIn else { return .signIn }
        return auth.onboardingComplete ? .home : AppRoute.guided[0]
    }

    @ViewBuilder
    private var rootView: some View {
        switch currentRoute {
        case .server:
            ServerConnectView(
                current: server ?? auth.config,
                onConnect: { chosen in
                    server = chosen
                    go(.signIn)
                },
                onBack: { go(.signIn) }
            )
        case .signIn:
            if auth.age == nil {
                AgeView(server: signInServer)
            } else {
                SignInView(
                    server: signInServer,
                    onSignedIn: { go(AppRoute.guided[0]) },
                    onChangeServer: { go(.server) }
                )
            }
        case .partner:
            PartnerSetupView(nav: nav)
        case .howItWorks:
            HowItWorksPage(nav: nav)
        case .permissions:
            PermissionsPage(nav: nav)
        case .safari:
            SafariSetupPage(nav: nav)
        case .blockedApps:
            BlockedAppsPage(nav: nav)
        case .quickStart:
            // All that monitoring needs is set up by now, so the shortcut can already ask.
            QuickStartPage(nav: nav)
                .onAppear { auth.completeOnboarding() }
        case .demo:
            DemoPage(nav: nav)
        case .change:
            // Begin goes Home; sharing starts from there.
            ChangePage(nav: nav) {
                auth.completeOnboarding()
                go(.home)
            }
        case .home:
            if showShareOnly {
                ShareConsentBackdrop()
            } else {
                HomeView()
            }
        }
    }

    /// Back and Continue for the guided page on screen. The last page has no
    /// Continue (Begin), so `next` stops there.
    private var nav: OnboardingNav {
        let pages = AppRoute.guided.filter { $0 != .quickStart || $0 == currentRoute || AppBlocker.shared.hasApps }
        let index = pages.firstIndex(of: currentRoute) ?? 0
        return OnboardingNav(
            step: AppRoute.guided.firstIndex(of: currentRoute) ?? 0,
            canGoBack: index > 0,
            back: { go(pages[max(index - 1, 0)]) },
            next: { go(pages[min(index + 1, pages.count - 1)]) }
        )
    }

    /// Onboarding pages slide like a push, edge to edge with no opacity mix
    /// (a half-faded opaque page would show what's behind it). The intro, Home
    /// and Reduce Motion crossfade.
    private var transition: AnyTransition {
        switch reduceMotion ? .fade : motion {
        case .fade:
            return .opacity
        case .forward:
            return .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
        case .back:
            return .asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
        }
    }

    private func go(_ next: AppRoute) {
        // The outgoing page keeps the transition from its last render, so the
        // direction lands one update before the route does.
        motion = RouteMotion.between(currentRoute, next)
        DispatchQueue.main.async {
            withAnimation(.smooth(duration: 0.35)) {
                route = next
            }
        }
    }

    /// Read the share's state first, every time: with `||` a pending launch
    /// skipped it, so the view didn't observe it and a cancelled prompt left
    /// this backdrop up with no way out (1.7.4 field test, Nov 21).
    /// `pendingShareConsent` is a UserDefaults flag, not observed.
    /// 1.7.7: and while Start Sharing's shortcut waits or is about to leave
    /// (`shortcutCover`, observable too).
    private var showShareOnly: Bool {
        let starting = manager.broadcastState == .starting
        let cover = manager.shortcutCover
        return starting || cover || CaptureLaunch.pendingShareConsent
    }
}

/// Hides Home while the system picker is up (Control Center share), so the
/// picker is all you see. `quiet` (1.7.7, Start Sharing's shortcut): the sun
/// alone, since the shortcut takes the user back as soon as the share is on.
private struct ShareConsentBackdrop: View {
    @Environment(ScreenCaptureManager.self) private var manager
    var quiet = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "sun.max.fill")
                .font(.largeTitle)
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            if !quiet {
                Text("Choose what to share")
                    .font(.title3.weight(.semibold))
                Text("Tap Share Entire Screen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                // A way out when the prompt is gone or was dismissed without a cancel (Dec 11).
                Button("Not now") {
                    manager.declineShareConsent()
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                .padding(.top, 8)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sunScreen()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
    }
}
