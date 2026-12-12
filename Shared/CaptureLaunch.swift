import Foundation

enum CaptureLaunch {
    static let urlScheme = "sunshine"
    static let shareHost = "share"
    static let shareURL = URL(string: "sunshine://share")!
    /// Opens Reports (`AlertNotice`'s tap).
    static let reportsHost = "reports"
    static let pendingShareConsentKey = "pendingShareConsent"
    /// This share was asked for from another app (the block screen's notification,
    /// the Share Screen control or a Shortcuts automation): once it starts, Sunshine
    /// stays in front with the swipe-back hint, so a swipe along the bottom bar
    /// returns to that app. Otherwise it leaves for the Home Screen. In memory
    /// only: it resets when the app backgrounds.
    static var backToPreviousApp = false
    /// The Home Screen quick action (long-press the icon → Share Screen), 1.7.4.
    static let shareQuickActionType = "com.graftedsoftware.sunshine.share"

    static var pendingShareConsent: Bool {
        get { UserDefaults.standard.bool(forKey: pendingShareConsentKey) }
        set { UserDefaults.standard.set(newValue, forKey: pendingShareConsentKey) }
    }
}

/// The block screen's "Start monitoring" bridge. Compiled into the app and the
/// ShieldAction extension, so it stays Foundation-only.
enum ShieldStart {
    static let notificationID = "shield-start"
    private static let queryName = "from"
    private static let queryValue = "shield"

    /// `sunshine://share?from=shield`
    static var url: URL {
        var parts = URLComponents(url: CaptureLaunch.shareURL, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: queryName, value: queryValue)]
        return parts.url!
    }

    static func isFromShield(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains { $0.name == queryName && $0.value == queryValue } == true
    }

    /// Whether Sunshine may post notifications, as the app last saw it, in the
    /// App Group. The block screen's Start works through a notification (an
    /// extension can't open the app), so with notifications off (optional since
    /// 1.7.14, App Review 4.5.4) the block screen says to open Sunshine instead.
    /// Never written counts as allowed.
    static var notificationsAllowed: Bool {
        get { groupDefaults?.object(forKey: notificationsKey) as? Bool ?? true }
        set { groupDefaults?.set(newValue, forKey: notificationsKey) }
    }

    private static let notificationsKey = "shieldNotificationsAllowed"
    /// Mirrors `CaptureIDs.defaultsSuite` on iOS, which the extensions don't compile.
    private static var groupDefaults: UserDefaults? { UserDefaults(suiteName: "group.com.graftedsoftware.sunshine") }

    /// One line in the app's console log (Diagnostics), from the ShieldAction
    /// extension, which doesn't compile Core's `CaptureLog`. Same file, stamp
    /// and single `O_APPEND` write as `CaptureLog`; the names mirror
    /// `CaptureIDs.appGroup` and `CapturePaths`.
    static func log(_ message: String) {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.graftedsoftware.sunshine"
        ) else { return }
        let directory = group.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let data = Data("\(formatter.string(from: Date())) \(message)\n".utf8)
        let descriptor = open(directory.appendingPathComponent("console.log").path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        data.withUnsafeBytes { bytes in
            _ = write(descriptor, bytes.baseAddress, bytes.count)
        }
    }
}
