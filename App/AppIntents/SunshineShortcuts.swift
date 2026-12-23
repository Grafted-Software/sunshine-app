import AppIntents

/// Shortcuts: whether Sunshine is sharing the screen right now, so an
/// automation only brings Sunshine up when it isn't: "When [app] is opened →
/// Is Screen Shared → If false → Start Sharing → Open [app]". Runs without
/// opening the app. Yes also right after a skipped Start Sharing, so that
/// opening the app doesn't ask again (`CaptureLaunch.shareSkippedAt`), and for
/// an app the user doesn't monitor (`CaptureDefaults.shortcutApps`).
struct IsScreenSharedIntent: AppIntent {
    static var title: LocalizedStringResource = "Is Screen Shared"
    static var description = IntentDescription(
        "Whether Sunshine is sharing your screen right now. Also yes for 5 seconds after you skip Start Sharing's prompt, so an automation doesn't ask again at once, and for an app you don't monitor (Settings → Share automation)."
    )
    static var openAppWhenRun = false

    static var parameterSummary: some ParameterSummary {
        Summary("Is Screen Shared") {
            \.$app
        }
    }

    /// The ready-made shortcut fills it in. Without it Sunshine answers for every app alike.
    @Parameter(title: "App", description: "The app that was opened. Sunshine asks once whether you monitor it.")
    var app: String?

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let sharing = CaptureDefaults.isSharing
        let skipped = !sharing && CaptureLaunch.shareJustSkipped
        let notMonitored = app.flatMap { CaptureDefaults.shortcutApps[$0] } == false
        let answer = sharing || skipped || notMonitored
        // For Start Sharing, which comes next after a no.
        CaptureLaunch.shortcutApp = answer ? nil : app.flatMap { $0.isEmpty ? nil : $0 }
        CaptureLog.line(
            "shortcut-is-screen-shared \(sharing ? 1 : 0)\(skipped ? " just-skipped" : "")\(notMonitored ? " not-monitored" : "")"
        )
        return .result(value: answer)
    }
}

/// Shortcuts (1.7.1): for "When [app] is opened → Check Monitoring → If false
/// → Share Screen". Puts the shields back unless Sunshine is sharing, so an
/// app a lock left open (Developer → Lock and background audio) is covered
/// before it can be used, and says whether the share is on. With Developer's
/// "Shortcut tries the saved share", it first tries to restart a paused share.
/// Runs without opening the app.
struct CheckMonitoringIntent: AppIntent {
    static var title: LocalizedStringResource = "Check Monitoring"
    static var description = IntentDescription(
        "Shields your monitored apps unless Sunshine is sharing your screen, and returns whether it is."
    )
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let manager = ScreenCaptureManager.current else {
            LockGrace.end(reason: "shortcut-no-manager")
            AppBlocker.shared.apply(sharingActive: false)
            LockGrace.log("lock-shortcut-check no-manager")
            return .result(value: false)
        }
        let sharing = await manager.shortcutCheckMonitoring()
        return .result(value: sharing)
    }
}

/// Shortcuts (1.7.7): Share Screen that waits for the answer, for "When [app]
/// is opened → Is Screen Shared → If false → Start Sharing → Open [app]".
/// Share Screen itself returns at once (Control Center, Siri). Opens
/// the app, which shows the share prompt.
struct StartSharingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Sharing"
    static var description = IntentDescription(
        "Opens the screen-share prompt and waits up to 25 seconds for your answer. Returns whether Sunshine is sharing your screen, so a shortcut can go back to the app you were in."
    )
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let manager = ScreenCaptureManager.current else {
            CaptureLog.line("shortcut-start-sharing no-manager")
            return .result(value: false)
        }
        let sharing = await manager.shortcutStartSharing()
        return .result(value: sharing)
    }
}

struct SunshineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ResumeSharingIntent(),
            phrases: [
                "Share screen with \(.applicationName)",
                "Start \(.applicationName) screen share",
                "Quick share with \(.applicationName)"
            ],
            shortTitle: "Share Screen",
            systemImageName: "circle.fill"
        )
    }
}
