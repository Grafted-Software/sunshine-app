import Foundation
import UserNotifications

/// "Sunshine is signed out": a notification when the sign-in is lost without the user choosing it, a refused token
/// or (Mac) a keychain reset, so they can sign straight back in (Dec 16). Signing in clears it. A tap opens the app on
/// Sign in.
enum SignInNotice {
    static let id = "sign-in-lost"

    static func post() {
        let content = UNMutableNotificationContent()
        content.title = "Sunshine is signed out"
        content.body = "Sign in again to keep monitoring on."
        content.threadIdentifier = id
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            CaptureLog.line(error == nil ? "sign-in-notice-posted" : "sign-in-notice-failed \(error!.localizedDescription)")
        }
    }

    static func clear() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}
