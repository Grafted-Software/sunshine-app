import AuthenticationServices
import Foundation
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum AuthError: Error {
    /// The user cancelled the web sign-in, or one was already open. Stay quiet.
    case cancelled
    /// The web sign-in or token exchange failed, or the token couldn't be stored. Show it.
    case failed
}

/// Signed-in state. Signed in means a token is in the Keychain and a server
/// is chosen. Observable properties change on the main thread only.
@Observable
final class AuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private(set) var isSignedIn = false
    private(set) var config: ServerConfig?
    /// App Group flag; onboarding is done when this and `isSignedIn` are true.
    private(set) var onboardingComplete = false
    /// The age question's answer (`AgeView`), or the App Store's. Nil on a device set up before the question.
    private(set) var age = AgeGroup.saved
    /// The App Store answered this launch, so Sign in doesn't offer to change it.
    private(set) var ageFromStore = false

    /// Cleared on sign-out and flushed after sign-in. Set by the app.
    @ObservationIgnored weak var syncQueue: SyncQueue?
    /// Set by the app: the sign-in was lost without the user choosing it (`signInLost`). Main thread.
    @ObservationIgnored var onSignInLost: (() -> Void)?
    /// At launch: set up before, but the token is gone (a Mac keychain reset, Dec 16).
    private(set) var signInLostAtLaunch = false
    @ObservationIgnored private var webSession: ASWebAuthenticationSession?

    override init() {
        super.init()
        config = CaptureDefaults.serverConfig
        isSignedIn = config != nil && Keychain.token() != nil
        onboardingComplete = CaptureDefaults.onboardingComplete
        signInLostAtLaunch = config != nil && !isSignedIn && onboardingComplete
        if signInLostAtLaunch {
            CaptureLog.line("auth-sign-in-lost reason=no-token")
            // After launch, once the app (and UIApplication's background tasks) is up.
            DispatchQueue.main.async { self.reportLostSignIn() }
        }
    }

    /// Tells the server, by install ID, that this device lost its sign-in: partners hear of it unless it's signed back
    /// in soon. Failures are only logged.
    private func reportLostSignIn() {
        guard let config else { return }
        let background = BackgroundTask(name: "lost-sign-in")
        Task {
            do {
                try await SunshineAPI(baseURL: config.baseURL).reportLostSignIn(installId: Keychain.installId())
                CaptureLog.line("lost-sign-in-reported")
            } catch {
                CaptureLog.line("lost-sign-in-report-failed \(error)")
            }
            background.end()
        }
    }

    /// 1.4.1: Safari monitoring is always on. A 1.4.0 "off" turns back on once,
    /// and partners hear of it. Runs on foreground (UIApplication is up by then).
    func migrateSafariAlwaysOn() {
        // A one-time flag, not the enabled value: that now defaults to true, so a
        // never-set 1.3/1.4.0 "off" would otherwise read as on and never be reported.
        let key = "safariAlwaysOnMigrated"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        CaptureDefaults.safariMonitoringEnabled = true
        reportMonitoring(source: "safari", state: "on")
    }

    /// Client for the signed-in server. Any 401 on it loses the sign-in (`signInLost`).
    var api: SunshineAPI? {
        guard let config = config, isSignedIn else { return nil }
        return SunshineAPI(
            baseURL: config.baseURL,
            token: { Keychain.token() },
            onUnauthorized: { [weak self] in
                DispatchQueue.main.async {
                    CaptureLog.line("auth-unauthorized")
                    self?.signInLost()
                }
            }
        )
    }

    /// Fire-and-forget `POST /v1/monitoring`. Skipped when signed out; failures are only logged.
    /// Sign-out awaits the returned task so the token is still there when it sends.
    @discardableResult
    func reportMonitoring(source: String, state: String, count: Int? = nil, previous: Int? = nil) -> Task<Void, Never>? {
        guard let api else { return nil }
        // Control Center stops often run with the app in the background.
        let background = BackgroundTask(name: "monitoring")
        return Task { @MainActor in
            do {
                let emailed = try await api.setMonitoring(source: source, state: state, count: count, previous: previous)
                CaptureLog.line("monitoring-\(source)-\(state) count=\(count.map(String.init) ?? "-") emailed=\(emailed)")
            } catch {
                CaptureLog.line("monitoring-failed \(source)-\(state) \(error)")
            }
            background.end()
        }
    }

    func completeOnboarding() {
        precondition(Thread.isMainThread, "AuthSession UI API must run on the main thread")
        CaptureDefaults.onboardingComplete = true
        onboardingComplete = true
    }

    func signOut() {
        precondition(Thread.isMainThread, "AuthSession UI API must run on the main thread")
        // The next person to sign in is asked again. Under 13 stays.
        if age != .child { setAge(nil) }
        Keychain.setToken(nil)
        CaptureDefaults.onboardingComplete = false
        onboardingComplete = false
        isSignedIn = false
        syncQueue?.clear()
        CaptureLog.line("auth-signed-out")
    }

    /// The token was refused (a 401). Unlike Settings → Sign out, setup stays done and the event queue stays for this
    /// account, so signing back in goes straight back to monitoring (Dec 16). The app prompts (`onSignInLost`).
    func signInLost() {
        precondition(Thread.isMainThread, "AuthSession UI API must run on the main thread")
        guard isSignedIn else { return }
        Keychain.setToken(nil)
        isSignedIn = false
        CaptureLog.line("auth-sign-in-lost reason=unauthorized")
        reportLostSignIn()
        onSignInLost?()
    }

    /// Settings → Developer reset, run right after the sign-out path (which
    /// told partners and cleared the token, onboardingComplete and both event
    /// queues). Wipes the rest so the app starts as new: the server choice and
    /// App Group state (`CaptureDefaults.resetForDeveloper()`), the Screen Time
    /// selection (`AppBlocker.reset()`) and a pending share prompt. The intro
    /// keeps no "seen" state, so there's nothing to clear for it.
    func resetForDeveloper() {
        precondition(Thread.isMainThread, "AuthSession UI API must run on the main thread")
        CaptureDefaults.resetForDeveloper()
        #if os(iOS)
        AppBlocker.shared.reset()
        #endif
        CaptureLaunch.pendingShareConsent = false
        setAge(nil)
        config = nil
        CaptureLog.line("developer-reset")
    }

    // MARK: - Age

    func setAge(_ group: AgeGroup?) {
        precondition(Thread.isMainThread, "AuthSession UI API must run on the main thread")
        AgeGroup.saved = group
        age = group
    }

    #if os(iOS)
    /// At launch: the App Store's age range, where a law requires apps to ask. It replaces the answer given here, and a
    /// teen's reaches the server too.
    @MainActor
    func checkStoreAge() async {
        guard let group = await StoreAge.check() else { return }
        ageFromStore = true
        setAge(group)
        guard group == .teen, let api else { return }
        do {
            try await api.setAge(.teen)
        } catch {
            CaptureLog.line("age-send-failed \(error)") // the next launch sends it again
        }
    }
    #endif

    // MARK: - Self-hosted

    /// `POST /v1/auth/login`. Wrong credentials throw `APIError.unauthorized`.
    func signInLocal(baseURL: URL, username: String, password: String) async throws {
        let device = await deviceInfo()
        let token = try await SunshineAPI(baseURL: baseURL).login(
            username: username,
            password: password,
            device: device
        )
        try await finishSignIn(token: token, config: ServerConfig(mode: .selfHosted, baseURL: baseURL))
    }

    /// `POST /v1/auth/register`. 403 `signup_closed`, 409 `username_taken`
    /// and 400 `invalid` arrive as `APIError.http`.
    func register(
        baseURL: URL,
        username: String,
        password: String,
        name: String,
        email: String?
    ) async throws {
        let device = await deviceInfo()
        let token = try await SunshineAPI(baseURL: baseURL).register(
            username: username,
            password: password,
            name: name,
            email: email,
            device: device
        )
        try await finishSignIn(token: token, config: ServerConfig(mode: .selfHosted, baseURL: baseURL))
    }

    // MARK: - Managed (WorkOS + PKCE)

    func signInManaged() async throws {
        let baseURL = ServerConfig.managedURL
        let api = SunshineAPI(baseURL: baseURL)
        let verifier = PKCE.verifier()
        let device = await deviceInfo()
        let startURL = api.workosStartURL(
            challenge: PKCE.challenge(for: verifier),
            device: device
        )
        let callback = try await webSignIn(startURL)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard !items.contains(where: { $0.name == "error" }),
              let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            CaptureLog.line("auth-workos-callback-failed")
            throw AuthError.failed
        }
        let token: String
        do {
            token = try await api.workosToken(code: code, verifier: verifier)
        } catch APIError.http(let status, let code) where status == 409 || status == 429 {
            // too_many_devices / rate_limited have their own copy; keep them visible.
            CaptureLog.line("auth-workos-token-failed status=\(status)")
            throw APIError.http(status: status, code: code)
        } catch {
            CaptureLog.line("auth-workos-token-failed \(error)")
            throw AuthError.failed
        }
        try await finishSignIn(token: token, config: ServerConfig(mode: .managed, baseURL: baseURL))
    }

    private func webSignIn(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            DispatchQueue.main.async {
                guard self.webSession == nil else {
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                var finished = false
                let finish: (URL?, Error?) -> Void = { callbackURL, error in
                    guard !finished else { return }
                    finished = true
                    self.webSession = nil
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        continuation.resume(throwing: AuthError.cancelled)
                    } else {
                        continuation.resume(throwing: AuthError.failed)
                    }
                }
                let session = ASWebAuthenticationSession(
                    url: url,
                    callbackURLScheme: CaptureLaunch.urlScheme
                ) { callbackURL, error in
                    DispatchQueue.main.async {
                        finish(callbackURL, error)
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = true
                self.webSession = session
                if !session.start() {
                    finish(nil, AuthError.failed)
                }
            }
        }
    }

    /// ASWebAuthenticationSession calls this on the main thread.
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(macOS)
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #else
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
                return window
            }
            if let scene = scenes.first {
                return UIWindow(windowScene: scene)
            }
            return ASPresentationAnchor()
            #endif
        }
    }

    // MARK: - Shared

    private func deviceInfo() async -> DeviceInfo {
        #if os(macOS)
        let (name, model) = (Host.current().localizedName ?? "", "Mac")
        #else
        let (name, model) = await MainActor.run { (UIDevice.current.name, UIDevice.current.model) }
        #endif
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The server requires 1-60 characters. Falls back to "iPhone", "iPad" or "Mac".
        return DeviceInfo(
            name: trimmed.isEmpty ? model : String(trimmed.prefix(60)),
            installId: Keychain.installId()
        )
    }

    /// Stores the token and server, then sends the time zone and a first sync.
    /// Throws `.failed` when the Keychain didn't keep the token.
    private func finishSignIn(token: String, config: ServerConfig) async throws {
        // Before anything is stored, so a teen can't end up signed in on an account that never heard their age.
        if let age, age != .child {
            try await SunshineAPI(baseURL: config.baseURL, token: { token }).setAge(age)
        }
        let stored = await MainActor.run { () -> Bool in
            Keychain.setToken(token)
            let stored = Keychain.token() != nil
            if stored {
                CaptureDefaults.serverConfig = config
                // A new onboarding run: Safari setup is proven again from its page.
                CaptureDefaults.safariSetupStartedAt = nil
                self.config = config
                CaptureLog.line("auth-signed-in mode=\(config.mode.rawValue)")
            } else {
                CaptureLog.line("keychain-write-failed")
            }
            self.isSignedIn = stored
            if stored {
                self.signInLostAtLaunch = false
                SignInNotice.clear()
            }
            return stored
        }
        guard stored else { throw AuthError.failed }
        // ponytail: no sign-out hook on this one call; the first sync catches a bad token.
        let api = SunshineAPI(baseURL: config.baseURL, token: { token })
        do {
            try await api.updateSettings(SettingsUpdate(tz: TimeZone.current.identifier))
        } catch {
            CaptureLog.line("auth-tz-failed \(error)")
        }
        await MainActor.run {
            // The server's Safari flag is per account, and Safari is always on.
            self.reportMonitoring(source: "safari", state: "on")
            self.syncQueue?.flush(reason: "sign-in")
        }
    }
}
