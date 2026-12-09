import ActivityKit
import Foundation
import UserNotifications

// ponytail: 1.3 cleanup, delete in 1.5
/// Same shape as 1.3's attributes: ActivityKit needs the type to find the old activity.
struct CaptureActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: String
        var alertTick: Int
    }
}

// ponytail: 1.3 cleanup, delete in 1.5
/// 1.4 has no Live Activity or reminders. Ends a 1.3 activity and drops its
/// leftover nudge notifications, once per install.
enum LegacyLiveActivityCleanup {
    private static let doneKey = "legacyLiveActivityCleanupDone"

    static func runOnce() {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        UserDefaults.standard.set(true, forKey: doneKey)
        Task {
            for activity in Activity<CaptureActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            // Only 1.3's nudges. 1.4's own notifications (shield-start) must survive this.
            let legacyPrefix = "techsupport.not-sharing."
            let center = UNUserNotificationCenter.current()
            center.getPendingNotificationRequests { requests in
                center.removePendingNotificationRequests(
                    withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix(legacyPrefix) }
                )
            }
            center.getDeliveredNotifications { delivered in
                center.removeDeliveredNotifications(
                    withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(legacyPrefix) }
                )
            }
            CaptureLog.line("legacy-live-activity-cleaned")
        }
    }
}
