import SwiftUI

/// The window's pages, as the iOS app's `ContentView` routes them: the intro, sign-in (or another server), setup,
/// then Home. Setup on the Mac is partners, permissions and Safari; the iOS pages about shields and Screen Time don't
/// apply.
enum MacRoute: Hashable {
    case welcome, server, signIn, partners, permissions, safari, home
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AuthSession.self) private var auth

    @State private var route: MacRoute?
    @State private var server: ServerConfig?

    var body: some View {
        NavigationStack {
            page
        }
        .id(currentRoute)
        .background(Theme.background.ignoresSafeArea())
        .fontDesign(.rounded)
        .tint(Color.primary)
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if !signedIn {
                model.manager.requestStop()
                route = auth.config == nil ? .welcome : .signIn
            }
        }
    }

    private var currentRoute: MacRoute {
        if let route { return route }
        guard auth.isSignedIn else { return .welcome }
        return auth.onboardingComplete ? .home : .partners
    }

    @ViewBuilder
    private var page: some View {
        switch currentRoute {
        case .welcome:
            WelcomeView {
                go(auth.isSignedIn ? .partners : .signIn)
            }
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
            SignInView(
                server: server ?? auth.config ?? ServerConfig(mode: .managed, baseURL: ServerConfig.managedURL),
                onSignedIn: {
                    model.syncDetection()
                    go(auth.onboardingComplete ? .home : .partners)
                },
                onChangeServer: { go(.server) }
            )
        case .partners:
            PartnersPage(onContinue: { go(.permissions) })
        case .permissions:
            PermissionsPage(onContinue: { go(.safari) })
        case .safari:
            SafariSetupPage(onContinue: {
                model.onboardingFinished()
                go(.home)
            })
        case .home:
            HomeView()
        }
    }

    private func go(_ next: MacRoute) {
        withAnimation(.easeInOut(duration: 0.25)) {
            route = next
        }
    }
}

/// A setup page: an icon, a title, the content and a Continue button at the bottom.
struct SetupPage<Content: View>: View {
    let title: String
    let icon: String
    var continueTitle = "Continue"
    var canContinue = true
    let onContinue: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: icon)
                        .font(.system(size: 34))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    content()
                }
                .padding(32)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Button(continueTitle, action: onContinue)
                .buttonStyle(SunButtonStyle())
                .disabled(!canContinue)
                .frame(maxWidth: 360)
                .padding(24)
        }
        .sunScreen()
    }
}
