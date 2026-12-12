import SwiftUI
import UserNotifications

/// The intro: iOS's sunrise (`SunriseScene`, `IntroTimeline`, shared), "sunshine" / "let the light in", Begin.
struct WelcomeView: View {
    let onStart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var skippedAt: Double?

    var body: some View {
        Group {
            if reduceMotion {
                scene(IntroTimeline.final)
            } else {
                TimelineView(.animation) { context in
                    scene(IntroTimeline.frame(at: context.date.timeIntervalSince(start), skippedAt: skippedAt))
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: skip)
                .onAppear { start = .now }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func scene(_ f: IntroFrame) -> some View {
        ZStack {
            SunriseScene(frame: f)
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let taglineY: CGFloat = h * IntroTimeline.titleY + IntroTimeline.taglineGap(width: w, height: h)
                Text("sunshine")
                    .font(.system(size: IntroTimeline.titleSize(width: w, height: h), weight: .semibold, design: .rounded))
                    .kerning(1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(Color.white)
                    .opacity(f.titleFade)
                    .position(x: w / 2, y: h * IntroTimeline.titleY + f.bob - IntroTimeline.titleDrop * (1 - f.title))
                    .accessibilityAddTraits(.isHeader)
                Text("let the light in")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Color.white)
                    .opacity(f.tagline)
                    .position(x: w / 2, y: taglineY + 10 * (1 - f.tagline))
            }
            .ignoresSafeArea()
            VStack {
                Spacer()
                Button("Begin", action: onStart)
                    .buttonStyle(SunButtonStyle())
                    .frame(maxWidth: 360)
                    .opacity(f.button)
                    .offset(y: 8 * (1 - f.button))
                    .allowsHitTesting(f.button > 0.5)
                    .accessibilityHidden(f.button < 0.5)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(28)
        }
    }

    private func skip() {
        let t = Date.now.timeIntervalSince(start)
        guard skippedAt == nil, t < IntroTimeline.skipUntil else { return }
        skippedAt = t
    }
}

/// Sign in to Sunshine (managed, on a web page) or to a self-hosted server with a username and password. The
/// copy is iOS's (`App/Views/SignInView.swift`).
struct SignInView: View {
    @Environment(AuthSession.self) private var auth

    let server: ServerConfig
    let onSignedIn: () -> Void
    let onChangeServer: () -> Void

    @State private var creating = false
    @State private var username = ""
    @State private var password = ""
    @State private var name = ""
    @State private var email = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    if server.mode == .managed {
                        managedHero
                    } else {
                        VStack(spacing: 6) {
                            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            Text(server.baseURL.absoluteString)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        localForm
                    }
                    if let error {
                        ErrorText(error)
                    }
                }
                .padding(32)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 10) {
                Button(action: submit) {
                    if busy { ProgressView().controlSize(.small) } else { Text(buttonTitle) }
                }
                .buttonStyle(SunButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(busy || !canSubmit)
                Button("Use a different server", action: onChangeServer)
                    .buttonStyle(SunButtonStyle(prominent: false))
                    .disabled(busy)
            }
            .frame(maxWidth: 360)
            .padding(24)
        }
        .sunScreen()
    }

    private var managedHero: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12))
                Circle().fill(Theme.accent.opacity(0.18)).padding(22)
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 140, height: 140)
            .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("You'll sign in on a secure web page, then come right back here.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").foregroundStyle(Theme.sage).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sunshine").font(.subheadline.weight(.semibold))
                    Text(server.baseURL.host() ?? server.baseURL.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: 360)
        }
    }

    private var localForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Username", text: $username)
                .textContentType(.username)
                .autocorrectionDisabled()
                .sunField()
            SecureField("Password", text: $password)
                .textContentType(creating ? .newPassword : .password)
                .sunField()
            if creating {
                TextField("Your name", text: $name)
                    .textContentType(.name)
                    .sunField()
                TextField("Email (optional)", text: $email)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .sunField()
                Text("Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores. Passwords need at least 10 characters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(creating ? "Have an account? Sign in" : "New here? Create an account") {
                creating.toggle()
                error = nil
            }
            .buttonStyle(.link)
            .disabled(busy)
            .frame(maxWidth: .infinity)
        }
    }

    private var title: String {
        if server.mode == .managed { return "Sign in to Sunshine" }
        return creating ? "Create your account" : "Sign in"
    }

    private var buttonTitle: String {
        if server.mode == .managed { return "Continue" }
        return creating ? "Create account" : "Sign in"
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var canSubmit: Bool {
        if server.mode == .managed { return true }
        if trimmedUsername.isEmpty || password.isEmpty { return false }
        return !creating || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        error = nil
        if server.mode == .selfHosted && creating {
            guard trimmedUsername.range(of: "^[a-z0-9._-]{3,32}$", options: .regularExpression) != nil else {
                error = "Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores."
                return
            }
            guard password.count >= 10 else {
                error = "Passwords need at least 10 characters."
                return
            }
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                switch (server.mode, creating) {
                case (.managed, _):
                    try await auth.signInManaged()
                case (.selfHosted, false):
                    try await auth.signInLocal(baseURL: server.baseURL, username: trimmedUsername, password: password)
                case (.selfHosted, true):
                    let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
                    try await auth.register(
                        baseURL: server.baseURL,
                        username: trimmedUsername,
                        password: password,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        email: trimmedEmail.isEmpty ? nil : trimmedEmail
                    )
                }
                password = ""
                onSignedIn()
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }
}

/// "Use a different server": a self-hosted server's address (iOS's `ServerConnectView`, same copy and checks).
struct ServerConnectView: View {
    let current: ServerConfig?
    let onConnect: (ServerConfig) -> Void
    let onBack: () -> Void

    @State private var urlText: String
    @State private var checking = false
    @State private var error: String?

    init(current: ServerConfig?, onConnect: @escaping (ServerConfig) -> Void, onBack: @escaping () -> Void) {
        self.current = current
        self.onConnect = onConnect
        self.onBack = onBack
        _urlText = State(initialValue: current?.mode == .selfHosted ? current?.baseURL.absoluteString ?? "" : "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text("Self-hosted server").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("Enter the IP address or domain name for a Sunshine server")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    TextField("sunshine.example.com or 192.168.1.50", text: $urlText)
                        .autocorrectionDisabled()
                        .textContentType(.URL)
                        .onSubmit(connect)
                        .sunField()
                        .accessibilityLabel("Server address")
                    if let error {
                        ErrorText(error)
                    }
                }
                .padding(32)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 10) {
                Button(action: connect) {
                    if checking { ProgressView().controlSize(.small) } else { Text("Connect") }
                }
                .buttonStyle(SunButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(checking || urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Back", action: onBack)
                    .buttonStyle(SunButtonStyle(prominent: false))
                    .disabled(checking)
            }
            .frame(maxWidth: 360)
            .padding(24)
        }
        .sunScreen()
    }

    private func connect() {
        error = nil
        guard !checking, !urlText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let url = Self.serverURL(from: urlText) else {
            error = "That doesn't look like a web address. Try something like https://sunshine.example.com."
            return
        }
        checking = true
        Task {
            defer { checking = false }
            do {
                let info = try await SunshineAPI(baseURL: url).info()
                guard info.auth == "local" else {
                    error = "This server signs in on the web. Go back and continue with Sunshine instead."
                    return
                }
                onConnect(ServerConfig(mode: .selfHosted, baseURL: url))
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }

    /// As iOS: no scheme typed, a domain gets `https://` and an IPv4 address `http://`.
    private static func serverURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let isIPv4 = trimmed.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        let withScheme = trimmed.contains("://") ? trimmed : (isIPv4 ? "http://" : "https://") + trimmed
        guard let url = URL(string: withScheme),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

/// Setup: accountability partners (iOS's page title and lead line).
struct PartnersPage: View {
    let onContinue: () -> Void
    @State private var partners: [Partner] = []

    var body: some View {
        SetupPage(title: "Accountability partners", icon: "person.2", onContinue: onContinue) {
            Text("We'll email them an invite. Reports start once they confirm.")
                .foregroundStyle(.secondary)
            PartnersEditor(partners: $partners, allowsRemove: false)
                .sunCard()
        }
    }
}

/// Setup: the permissions Sunshine needs on a Mac. Screen Recording lets it watch the screen (it asks for
/// `CGRequestScreenCaptureAccess`'s prompt, then System Settings; macOS may ask the user to quit and reopen
/// Sunshine, and the page checks again each second). Notifications carry the content warning.
struct PermissionsPage: View {
    let onContinue: () -> Void
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var screen = ScreenCaptureManager.hasPermission
    @Environment(ScreenCaptureManager.self) private var manager

    var body: some View {
        // Both optional (App Review 5.1.1(iv), carried from iOS 1.7.14): Not now until Screen Recording is on.
        SetupPage(title: "Permissions", icon: "checkmark.shield", continueTitle: screen ? "Continue" : "Not now", onContinue: onContinue) {
            VStack(alignment: .leading, spacing: 12) {
                ChipRow(chip: screen
                    ? StatusChip(text: "On", color: Theme.sage)
                    : StatusChip(text: "Off", color: Theme.coral)) {
                    Label("Screen Recording", systemImage: "rectangle.dashed.badge.record")
                        .font(.headline)
                }
                if !screen {
                    Button("Continue") {
                        manager.requestPermission()
                    }
                    .buttonStyle(SunButtonStyle(compact: true))
                }
            }
            .sunCard()
            .task {
                // System Settings is where it's turned on: notice it without a button.
                while !Task.isCancelled && !screen {
                    try? await Task.sleep(for: .seconds(1))
                    screen = ScreenCaptureManager.hasPermission
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ChipRow(chip: notifications == .authorized
                    ? StatusChip(text: "On", color: Theme.sage)
                    : StatusChip(text: "Off", color: Theme.coral)) {
                    Label("Notifications", systemImage: "bell.badge")
                        .font(.headline)
                }
                if notifications == .notDetermined {
                    Button("Continue") {
                        Task {
                            _ = try? await UNUserNotificationCenter.current()
                                .requestAuthorization(options: [.alert, .sound, .badge])
                            await refresh()
                        }
                    }
                    .buttonStyle(SunButtonStyle(compact: true))
                } else if notifications == .denied {
                    Button("Open System Settings") {
                        MacSettingsLink.open(.notifications)
                    }
                    .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                }
            }
            .sunCard()
        }
        .task { await refresh() }
    }

    private func refresh() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
