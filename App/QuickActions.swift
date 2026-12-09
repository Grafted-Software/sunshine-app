import UIKit

/// The Home Screen quick action (1.7.4): long-press Sunshine's icon → Share Screen
/// opens the share prompt at once (`UIApplicationShortcutItems` in project.yml).
/// It goes through the same path as `sunshine://share`
/// (`ShieldNotificationRouter.onURL`): the share prompt, and,
/// started from the Home Screen, goes back there once the share is on.
///
/// SwiftUI has no quick-action hook, so the app delegate hands every scene a
/// delegate that only handles quick actions; SwiftUI still owns the window.
final class QuickActionAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // A cold launch from the quick action brings it here, not to the scene delegate.
        if let item = options.shortcutItem {
            QuickActionSceneDelegate.handle(item, launch: "cold")
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// A quick action while Sunshine is already running (in the background).
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(Self.handle(shortcutItem, launch: "warm"))
    }

    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem, launch: String) -> Bool {
        guard item.type == CaptureLaunch.shareQuickActionType else { return false }
        CaptureLog.line("quick-action share launch=\(launch)")
        // onURL is set in the App's init, before any scene connects.
        DispatchQueue.main.async {
            ShieldNotificationRouter.shared.onURL?(CaptureLaunch.shareURL)
        }
        return true
    }
}
