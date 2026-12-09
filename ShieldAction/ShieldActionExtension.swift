import Foundation
import ManagedSettings
import os
import UserNotifications

/// Primary button: posts a "Start monitoring" notification (the extension can't
/// open the app itself) and keeps the shield up, so the banner drops over it at
/// once. Secondary: closes the blocked app.
final class ShieldActionExtension: ShieldActionDelegate {
    private let log = Logger(subsystem: "com.graftedsoftware.sunshine.shieldaction", category: "shield")

    override func handle(
        action: ShieldAction,
        for application: ApplicationToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, completionHandler)
    }

    override func handle(
        action: ShieldAction,
        for webDomain: WebDomainToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, completionHandler)
    }

    override func handle(
        action: ShieldAction,
        for category: ActivityCategoryToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, completionHandler)
    }

    private func respond(
        to action: ShieldAction,
        _ completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        guard case .primaryButtonPressed = action else {
            completionHandler(.close)
            return
        }
        let started = Date()
        log.log("handle start")
        ShieldStart.log("shield-start pressed")
        let content = UNMutableNotificationContent()
        content.title = "Start monitoring"
        content.body = "Tap to share your screen."
        content.threadIdentifier = "shield-start"
        content.userInfo = ["url": ShieldStart.url.absoluteString]
        // Same identifier each time. The last one, if still delivered, goes
        // first: a new banner rather than an update of an old one.
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [ShieldStart.notificationID])
        let request = UNNotificationRequest(identifier: ShieldStart.notificationID, content: content, trigger: nil)
        // Return whether or not it was added (permission denied): never hang the shield.
        center.add(request) { [log] error in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            log.log("add completed in \(ms) ms, failed \(error != nil)")
            ShieldStart.log("shield-start notification-added ms=\(ms)\(error == nil ? "" : " failed")")
            completionHandler(.none)
        }
    }
}
