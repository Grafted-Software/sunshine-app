import SwiftUI
import UIKit
import UserNotifications

@main
struct ScreenCaptureApp: App {
    @UIApplicationDelegateAdaptor(QuickActionAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var manager: ScreenCaptureManager
    @State private var auth: AuthSession
    @State private var syncQueue: SyncQueue
    /// Set on entering the background; the next `.active` is a new app open.
    @State private var wasInBackground = false

    init() {
        CaptureLog.start()
        LegacyLiveActivityCleanup.runOnce()
        ResumeActivity.endLeftovers()
        EnergyMetrics.start()
        VerseText.advance()
        Keychain.migrateToSharedGroup() // before AuthSession reads the token
        #if DEBUG
        ScreenshotMode.seed() // before AuthSession reads the server and token
        #endif
        let manager = ScreenCaptureManager()
        let auth = AuthSession()
        let syncQueue = SyncQueue(api: { auth.api })
        auth.syncQueue = syncQueue
        manager.eventSink = syncQueue
        Stage2ModelStore.shared.onInstalled = { manager.stage2ModelInstalled() }
        manager.onMonitoringChange = { state in
            auth.reportMonitoring(source: "screen", state: state)
        }
        // A refused token: ContentView goes back to Sign in, and a notification says so (Dec 16).
        auth.onSignInLost = { SignInNotice.post() }
        AppBlocker.shared.onReport = { state, count, previous in
            auth.reportMonitoring(source: "apps", state: state, count: count, previous: previous)
        }
        // Before the first scene: a notification tap or a quick action that
        // cold-launches the app is delivered to this.
        NotificationRouter.shared.onURL = { url in Self.handleOpenURL(url, manager: manager, auth: auth) }
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        // Before the first screen too, so a cold launch from the block screen doesn't show Home first.
        Self.takeShieldStart(auth: auth)
        _manager = State(initialValue: manager)
        _auth = State(initialValue: auth)
        _syncQueue = State(initialValue: syncQueue)
        // ponytail: the launch flush is the first scenePhase .active below.
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let scene = ScreenshotMode.scene {
                ScreenshotRoot(scene: scene)
                    .environment(manager)
                    .environment(auth)
                    .environment(syncQueue)
            } else {
                app
            }
            #else
            app
            #endif
        }
    }

    private var app: some View {
        ContentView()
            .environment(manager)
            .environment(auth)
            .environment(syncQueue)
            .onOpenURL { url in
                Self.handleOpenURL(url, manager: manager, auth: auth)
            }
            .onChange(of: auth.isSignedIn) { _, signedIn in
                // A first install signs in on onboarding's second page: fetch the
                // tuning and the stage 2 model now, in the background, so
                // monitoring has its model by the time onboarding ends.
                if signedIn {
                    Self.syncDetection(auth: auth, manager: manager)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Back from the background is an app open; returning from a
                // system sheet or Control Center (inactive only) isn't.
                if phase == .background {
                    wasInBackground = true
                } else if phase == .active && wasInBackground {
                    wasInBackground = false
                    VerseText.advance()
                }
                if phase != .background {
                    Self.takeShieldStart(auth: auth)
                }
                if phase == .active {
                    DispatchQueue.main.async {
                        // The share prompt first (1.7.7): a launch that asked for it
                        // (Start Sharing, Share Screen, the block screen) shows it sooner.
                        Self.applyLaunchActions(manager: manager, auth: auth)
                        auth.migrateSafariAlwaysOn()
                        syncQueue.flush(reason: "foreground")
                        Self.syncDetection(auth: auth, manager: manager)
                        manager.preloadStage2()
                        AppBlocker.shared.apply(sharingActive: manager.isCapturing)
                        AppBlocker.shared.checkAccess()
                    }
                } else if phase == .background {
                    CoveredApps.leftSunshine()
                    // The swipe-back hint has done its job once the user is away.
                    manager.showSwipeBackHint = false
                    manager.appDidEnterBackground()
                    CaptureLaunch.backToPreviousApp = false
                }
            }
    }

    /// The server's tuning, then the stage 2 model it picks, once per launch
    /// (each guards itself): on every app open, and right after sign-in.
    private static func syncDetection(auth: AuthSession, manager: ScreenCaptureManager) {
        guard let api = auth.api else { return }
        // Tuning first: it can choose the stage 2 model the check fetches.
        Task { @MainActor in
            await TuningSync.syncOnLaunch(using: api, manager: manager)
            Stage2ModelStore.shared.checkOnLaunch(using: api)
        }
    }

    /// The block screen's Start opened Sunshine (`ShieldStart`): asks for the share,
    /// and once it's on Sunshine stays in front, so a swipe returns to that app. The
    /// `.active` pass shows the prompt.
    private static func takeShieldStart(auth: AuthSession) {
        // As the share link: before onboarding is done there's nothing to start.
        guard auth.isSignedIn && auth.onboardingComplete, let press = ShieldStart.takePress() else { return }
        CaptureLog.line("shield-start opened ms=\(press.ms)")
        if let app = press.app { CoveredApps.pressed(app: app) }
        CaptureLaunch.backToPreviousApp = true
        CaptureLaunch.pendingShareConsent = true
    }

    private static func handleOpenURL(_ url: URL, manager: ScreenCaptureManager, auth: AuthSession) {
        guard url.scheme == CaptureLaunch.urlScheme else { return }
        if url.host == CaptureLaunch.reportsHost {
            // "Sunshine saw something concerning" was tapped: Home pushes Reports.
            if auth.isSignedIn && auth.onboardingComplete {
                ReportsLaunch.shared.open = true
            }
            return
        }
        guard url.host == CaptureLaunch.shareHost else { return }
        // Before onboarding is done there's nothing to start; don't leave flags behind.
        guard auth.isSignedIn && auth.onboardingComplete else { return }
        CaptureLaunch.backToPreviousApp = false
        CaptureLaunch.pendingShareConsent = true
        // A cold-launch notification tap can land before the scene is active; the
        // scenePhase .active pass presents the picker then.
        if UIApplication.shared.applicationState == .active {
            applyLaunchActions(manager: manager, auth: auth)
        }
    }

    private static func applyLaunchActions(manager: ScreenCaptureManager, auth: AuthSession) {
        guard auth.isSignedIn && auth.onboardingComplete else { return }
        manager.applyStickyOnIfNeeded()
    }
}

/// Routes a tapped notification (`AlertNotice` opens Reports) through the same path
/// as the `sunshine://` URLs. Held statically: the center keeps its delegate weakly.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    var onURL: ((URL) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let string = userInfo["url"] as? String, let url = URL(string: string) {
            DispatchQueue.main.async { self.onURL?(url) }
        }
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The content warning sounds even while Sunshine is in front.
        let warning = notification.request.content.threadIdentifier == ContentWarning.thread
        completionHandler(warning ? [.banner, .list, .sound] : [.banner, .list])
    }
}
