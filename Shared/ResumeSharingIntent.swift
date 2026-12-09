import AppIntents

/// Share Screen: Control Center's control, Siri, and the Shortcuts automation
/// "When [app] is opened → Check Monitoring → If false → Share Screen". Runs in
/// the app, which opens on the share prompt.
struct ResumeSharingIntent: AppIntent {
    static var title: LocalizedStringResource = "Share Screen"
    static var description = IntentDescription(
        "Opens the system screen-share consent."
    )
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        // Asked for over another app (Control Center, an automation): once the
        // share is on, a swipe on the bottom bar goes back to it (1.7.4).
        CaptureLaunch.backToPreviousApp = true
        CaptureLaunch.pendingShareConsent = true
        return .result()
    }
}
