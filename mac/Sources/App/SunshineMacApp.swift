import AppKit
import SwiftUI
import UserNotifications

enum MacWindow {
    static let main = "main"
}

@main
struct SunshineMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        Window("Sunshine", id: MacWindow.main) {
            RootView()
                .environment(model)
                .environment(model.auth)
                .environment(model.syncQueue)
                .environment(model.manager)
                .frame(minWidth: 480, minHeight: 560)
        }
        .defaultSize(width: 560, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            // A menu bar app: one window, no File → New.
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarMenu()
                .environment(model)
                .environment(model.auth)
                .environment(model.manager)
        } label: {
            // The small Shield (Dec 18, the owner: the Shield everywhere), filled while monitoring runs.
            Image(nsImage: MenuBarShield.image(active: model.manager.isCapturing))
                .accessibilityLabel("Sunshine")
        }
    }
}

/// Launch, quit and shutdown. Quit while signed in is a deliberate "off": confirm, tell partners, then quit.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        UNUserNotificationCenter.current().delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.poweringOff = true
                CaptureLog.line("mac-power-off")
            }
        }
        model.launch()
        Updater.shared.start()
        // Nothing to watch yet: show the window so sign-in or setup can carry on.
        if !(model.auth.isSignedIn && model.auth.onboardingComplete) {
            Self.showMainWindow()
        }
    }

    /// The content warning shows, with its sound, even while Sunshine's window is in front (as iOS).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let warning = notification.request.content.threadIdentifier == ContentWarning.thread
        completionHandler(warning ? [.banner, .list, .sound] : [.banner, .list])
    }

    /// A tapped notification opens the window.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { Self.showMainWindow() }
        completionHandler()
    }

    /// The Safari check page's Return to Sunshine (`sunshine://safari-check`).
    func application(_ application: NSApplication, open urls: [URL]) {
        Self.showMainWindow()
    }

    /// The window closing leaves the menu bar app running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        // An automatic update (Updater.swift): Sparkle replaces the app and relaunches it at once, so this isn't a
        // choice to stop either. The queue stays on disk for the new version to send.
        if Updater.shared.installing {
            model.manager.requestStop()
            return .terminateNow
        }
        // Shutdown and logout aren't a choice to stop (Windows sends nothing then, either); the gap shows up on
        // the server if the Mac doesn't come back.
        guard model.auth.isSignedIn, !model.poweringOff else { return .terminateNow }
        if !model.quitConfirmed {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Quit Sunshine?"
            alert.informativeText = "Monitoring stops and your partners are emailed."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            model.quitConfirmed = true
        }
        Task { @MainActor in
            await model.reportQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Brings the main window forward (the menu bar's "Open Sunshine" and launch while not set up).
    @MainActor
    static func showMainWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == MacWindow.main }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            OpenWindowBridge.shared.open?(MacWindow.main)
        }
    }
}

/// SwiftUI's `openWindow` is only reachable from a view: the menu bar menu hands it here when it appears.
@MainActor
final class OpenWindowBridge {
    static let shared = OpenWindowBridge()
    var open: ((String) -> Void)?
}
