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
        ShieldNotificationRouter.shared.onURL = { url in Self.handleOpenURL(url, manager: manager, auth: auth) }
        UNUserNotificationCenter.current().delegate = ShieldNotificationRouter.shared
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
                        Task {
                            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                            ShieldStart.notificationsAllowed = status != .denied
                        }
                    }
                } else if phase == .background {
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
        CaptureLaunch.backToPreviousApp = ShieldStart.isFromShield(url)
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

/// Routes a tapped "Start monitoring" notification through the same path as the
/// `sunshine://share` URL. Held statically: the center keeps its delegate weakly.
final class ShieldNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ShieldNotificationRouter()
    var onURL: ((URL) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if response.notification.request.identifier == ShieldStart.notificationID {
            // `date` is when the system delivered it, about when the banner showed.
            let delivered = CaptureDateCoding.string(from: response.notification.date)
            CaptureLog.line("shield-start tapped delivered=\(delivered)")
        }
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
