import Foundation
import UserNotifications

/// "Sunshine saw something concerning": a notification on this device for each
/// new alert at review level (Nov 3), so the user hears of it before their
/// partners read it in the report. Urgent alerts have the content warning
/// instead. Posted by the app (screen share, and Safari holds it settles) and
/// by the Safari handler; a tap opens Reports (`sunshine://reports`).
enum AlertNotice {
    static let thread = "alert-notice"
    static let reportsURL = "sunshine://reports"

    /// Posts one notice when `events` hold a new review-level alert (test-mode
    /// events don't count).
    static func post(for events: [OutgoingEvent]) {
        guard events.contains(where: { $0.category == "sexual" && $0.tier == "digest" }) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Sunshine saw something concerning"
        content.body = "It will be in your next report."
        content.threadIdentifier = thread
        content.userInfo = ["url": reportsURL]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            CaptureLog.line(error == nil ? "alert-notice-posted" : "alert-notice-failed \(error!.localizedDescription)")
        }
    }
}
