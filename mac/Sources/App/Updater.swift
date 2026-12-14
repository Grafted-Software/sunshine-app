import AppKit
import Sparkle

/// Automatic updates (Dec 14, 0.3.1) through Sparkle 2: every 6 hours it reads the signed appcast
/// (`SUFeedURL`, checked against `SUPublicEDKey`), downloads a newer notarized build and installs it. Sparkle would
/// wait for the next quit, which a menu bar agent rarely sees, so the update is installed at once and Sunshine
/// relaunches. That quit isn't a choice to stop: `AppDelegate` lets it through without the Quit prompt or telling
/// partners, as the Windows installer's `--stop-for-update`. A blocked or failed update leaves this version running.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    /// Set once Sparkle is about to replace the app; `applicationShouldTerminate` reads it.
    private(set) var installing = false

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: self,
        userDriverDelegate: self
    )

    func start() {
        do {
            try controller.updater.start()
        } catch {
            CaptureLog.line("mac-update start-failed")
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            CaptureLog.line("mac-update installing version=\(version)")
            installing = true
        }
        immediateInstallHandler()
        return true
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { installing = true }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let code = (error as NSError).code
        MainActor.assumeIsolated {
            installing = false
            CaptureLog.line("mac-update failed code=\(code)")
        }
    }

    /// A menu bar app: Sparkle shows any update it needs to ask about gently, without stealing focus.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
