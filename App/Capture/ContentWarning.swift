import UserNotifications

/// The warning the user sees the moment screen sharing flags something that
/// emails partners right away (an urgent event, which includes anything
/// Sensitive Content Warning catches). Time-sensitive, so it breaks through
/// Focus and lights the screen. Generic text only: it can show on the lock
/// screen. One for every urgent capture on screen share, to deter; partners'
/// emails follow the episode window instead. Tapping it opens Sunshine (no `url`, so the shield router ignores it).
enum ContentWarning {
    static let thread = "content-warning"

    static func post(test: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Get this content off your screen"
        content.body = test ? "Test mode" : "Your partners have been alerted."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.relevanceScore = 1
        content.threadIdentifier = thread
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            CaptureLog.line(error == nil ? "content-warning-posted test=\(test)" : "content-warning-failed \(error!.localizedDescription)")
        }
    }
}
