import Foundation

enum CaptureLaunch {
    static let urlScheme = "sunshine"
    static let shareHost = "share"
    static let shareURL = URL(string: "sunshine://share")!
    /// Opens Reports (`AlertNotice`'s tap).
    static let reportsHost = "reports"
    static let pendingShareConsentKey = "pendingShareConsent"
    /// This share was asked for from another app (the block screen's Start, the
    /// Share Screen control or a Shortcuts automation): once it starts, Sunshine
    /// stays in front with the swipe-back hint, so a swipe along the bottom bar
    /// returns to that app. Otherwise it leaves for the Home Screen. In memory
    /// only: it resets when the app backgrounds.
    static var backToPreviousApp = false
    /// When a shortcut's Start Sharing last came back without a share. The shortcut goes on to open the app it came
    /// from, which counts as opening it and runs the automation again, and a prompt then would come back for ever
    /// (field testing, Dec 21: 2 s after a cancel). So Is Screen Shared says yes until `skipSeconds` later, once the
    /// app is behind its block screen. In memory only: the shortcut's next steps find Sunshine still running.
    static var shareSkippedAt: Date?
    private static let skipSeconds: TimeInterval = 5
    static var shareJustSkipped: Bool {
        guard let shareSkippedAt else { return false }
        return Date().timeIntervalSince(shareSkippedAt) < skipSeconds
    }
    /// The Home Screen quick action (long-press the icon → Share Screen), 1.7.4.
    static let shareQuickActionType = "com.graftedsoftware.sunshine.share"

    static var pendingShareConsent: Bool {
        get { UserDefaults.standard.bool(forKey: pendingShareConsentKey) }
        set { UserDefaults.standard.set(newValue, forKey: pendingShareConsentKey) }
    }
}

/// The block screen's Start. Compiled into the app and the shield extensions, so
/// it stays Foundation-only.
///
/// Until Dec 22, 2026 Start posted a notification to tap, because an extension
/// couldn't open the app. iOS 26.5 can (`ShieldActionResponse.openParentalControlsApp`),
/// but it tells the app nothing, so the press is left in the App Group for the app
/// to find as it comes forward, with the app it was pressed on (Dec 23, `CoveredApps`).
enum ShieldStart {
    private static let pressedKey = "shieldStartPressedAt"
    private static let pressedAppKey = "shieldStartPressedApp"
    /// A press older than this didn't bring Sunshine forward: the user opened it themselves.
    private static let pressSeconds: TimeInterval = 20
    /// Mirrors `CaptureIDs.defaultsSuite` on iOS, which the extensions don't compile.
    private static var groupDefaults: UserDefaults? { UserDefaults(suiteName: "group.com.graftedsoftware.sunshine") }

    /// The ShieldAction extension: Start was pressed. `app`: the app's token as JSON,
    /// empty when iOS only gives its category, nil on a website's block screen.
    static func press(app: Data?) {
        groupDefaults?.set(app, forKey: pressedAppKey)
        groupDefaults?.set(Date(), forKey: pressedKey)
        // Out of this process before it answers: iOS can stop the extension right after.
        groupDefaults?.synchronize()
        log("shield-start pressed")
    }

    /// The app, coming forward: how long ago Start was pressed, in milliseconds, and on
    /// which app, or nil if it wasn't. A press counts once.
    static func takePress() -> (ms: Int, app: Data?)? {
        guard let pressedAt = groupDefaults?.object(forKey: pressedKey) as? Date else { return nil }
        groupDefaults?.removeObject(forKey: pressedKey)
        let seconds = Date().timeIntervalSince(pressedAt)
        guard seconds >= 0 && seconds < pressSeconds else { return nil }
        return (Int(seconds * 1000), groupDefaults?.data(forKey: pressedAppKey))
    }

    /// One line in the app's console log (Diagnostics), from the Screen Time
    /// extensions, which don't compile Core's `CaptureLog`. Same file, stamp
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
