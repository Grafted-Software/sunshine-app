import AppKit
import Foundation
import Observation
import ServiceManagement

/// Everything the app holds for its whole run: the sign-in, the sync queue and the monitor, wired as the iOS app
/// wires them (`App/ScreenCaptureApp.swift`). One per process.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let auth: AuthSession
    let syncQueue: SyncQueue
    let manager: ScreenCaptureManager

    /// Whether Sunshine starts at login (`SMAppService`); shown in Settings.
    private(set) var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status

    /// Set by Quit's confirmation, so the second `applicationShouldTerminate` goes through.
    @ObservationIgnored var quitConfirmed = false
    /// Set when macOS is shutting down or logging out: nothing is asked or reported (as Windows).
    @ObservationIgnored var poweringOff = false

    private init() {
        CaptureLog.start()
        let auth = AuthSession()
        let syncQueue = SyncQueue(api: { auth.api })
        let manager = ScreenCaptureManager()
        auth.syncQueue = syncQueue
        manager.eventSink = syncQueue
        let shield = SunshineShield.shared
        manager.shield = shield
        shield.api = { auth.api }
        shield.flush = { reason in syncQueue.flush(reason: reason) }
        // A closed cover starts a new episode, so what's still on screen is a normal alert (as Windows).
        shield.onLowered = { manager.resetEpisodes() }
        Stage2ModelStore.shared.onInstalled = { manager.stage2ModelInstalled() }
        manager.onMonitoringChange = { state in
            auth.reportMonitoring(source: "screen", state: state)
        }
        // A refused token: the window's back on Sign in (RootView), and a notification says so.
        auth.onSignInLost = {
            MainActor.assumeIsolated {
                manager.requestStop()
                SignInNotice.post()
                AppDelegate.showMainWindow()
            }
        }
        self.auth = auth
        self.syncQueue = syncQueue
        self.manager = manager
    }

    /// At launch and after onboarding: start monitoring, at login from now on, and say hello to the server.
    func launch() {
        CaptureLog.line("mac-launch version=\(Self.appVersion)")
        SunshineShield.shared.restoreAfterRestart()
        _ = Keychain.installId() // keeps its copy outside the keychain current
        guard auth.isSignedIn else {
            // Set up before, but the token is gone (a keychain reset): the window opens on Sign in, and this says why.
            if auth.signInLostAtLaunch { SignInNotice.post() }
            return
        }
        reportOnAfterQuit()
        syncQueue.flush(reason: "launch")
        syncDetection()
        if auth.onboardingComplete {
            startMonitoring()
        }
    }

    /// Signed in from the window. Set up already (a lost sign-in, Dec 16): monitoring starts again now, not at the next
    /// launch.
    func signedIn() {
        syncDetection()
        if auth.onboardingComplete {
            startMonitoring()
        }
    }

    /// Onboarding finished: from here Sunshine runs at login and watches the screen.
    func onboardingFinished() {
        auth.completeOnboarding()
        startMonitoring()
    }

    private func startMonitoring() {
        registerLoginItem()
        manager.start()
    }

    /// The server's tuning once per launch and after sign-in (`TuningSync` guards itself).
    func syncDetection() {
        guard let api = auth.api else { return }
        Task { @MainActor in
            // Tuning first: it can choose the stage 2 model the check fetches.
            await TuningSync.syncOnLaunch(using: api, manager: manager)
            Stage2ModelStore.shared.checkOnLaunch(using: api)
        }
    }

    // MARK: - Login item

    func registerLoginItem() {
        let service = SMAppService.mainApp
        if service.status != .enabled {
            do {
                try service.register()
                CaptureLog.line("login-item registered")
            } catch {
                CaptureLog.line("login-item register-failed \(error)")
            }
        }
        loginItemStatus = service.status
    }

    func refreshLoginItemStatus() {
        loginItemStatus = SMAppService.mainApp.status
    }

    /// Sign-out (Settings) leaves nothing running at the next login.
    private func unregisterLoginItem() {
        try? SMAppService.mainApp.unregister()
        loginItemStatus = SMAppService.mainApp.status
    }

    // MARK: - Deliberate off

    private static let reportedOffKey = "macReportedOff"

    /// Quit: partners are told (`screen` off, as Windows' Quit), then the last heartbeat says not sharing. At most
    /// `deadline` seconds, so a dead network never holds the Mac's shutdown or the user's quit.
    func reportQuit(deadline: TimeInterval = 5) async {
        guard auth.isSignedIn else { return }
        manager.requestStop()
        CaptureDefaults.broadcastState = "idle"
        let work = Task { @MainActor in
            if let report = auth.reportMonitoring(source: "screen", state: "off") {
                await report.value
                UserDefaults.standard.set(true, forKey: Self.reportedOffKey)
            }
            await syncQueue.finalFlush()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(deadline))
            work.cancel()
        }
        await work.value
        timeout.cancel()
        CaptureLog.line("mac-quit reported")
    }

    /// Back after a deliberate quit: partners heard it went off, so they hear it's on again (as Windows).
    private func reportOnAfterQuit() {
        guard UserDefaults.standard.bool(forKey: Self.reportedOffKey) else { return }
        UserDefaults.standard.set(false, forKey: Self.reportedOffKey)
        auth.reportMonitoring(source: "screen", state: "on")
    }

    /// Settings → Sign out: as iOS's `SignOutFlow`, then nothing starts at login.
    func signOut() async {
        manager.requestStop()
        let report = auth.reportMonitoring(source: "account", state: "off")
        await syncQueue.finalFlush()
        await report?.value
        auth.signOut()
        unregisterLoginItem()
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
