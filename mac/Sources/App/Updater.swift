import AppKit
import Sparkle

/// Automatic updates (Dec 14, 0.3.1) through Sparkle 2: every 6 hours it reads the signed appcast
/// (`SUFeedURL`, checked against `SUPublicEDKey`), downloads a newer notarized build and installs it. Sparkle would
/// wait for the next quit, which a menu bar agent rarely sees, so the update is installed at once and Sunshine
/// relaunches. That quit isn't a choice to stop: `AppDelegate` lets it through without the Quit prompt or telling
/// partners, as the Windows installer's `--stop-for-update`. A blocked or failed update leaves this version running.
///
/// As on Windows (0.3.3): the first check waits 3 minutes after launch, because at login the network often isn't up
/// yet and a failed check would otherwise wait the full 6 hours; a check or download that fails is tried again after
/// 10 minutes; and Settings → Automatic updates turns it all off (on by default).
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

    static let firstCheckDelay: TimeInterval = 3 * 60
    static let retryDelay: TimeInterval = 10 * 60

    private var started = false
    private var retry: Timer?

    /// Settings → Automatic updates. Sparkle keeps the choice in its own defaults (`SUEnableAutomaticChecks`).
    var automatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            controller.updater.automaticallyDownloadsUpdates = newValue
            if !newValue { retry?.invalidate() }
            CaptureLog.line("mac-update automatic=\(newValue ? "on" : "off")")
        }
    }

    func start() {
        Task { @MainActor [self] in
            try? await Task.sleep(for: .seconds(Self.firstCheckDelay))
            guard !started else { return }
            started = true
            do {
                try controller.updater.start()
            } catch {
                CaptureLog.line("mac-update start-failed")
            }
        }
    }

    /// A scheduled check that couldn't read the feed or fetch the update (offline, say) tries again soon.
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard let error = error as NSError? else { return }
        // Sparkle's SUAppcastError (1002) and SUDownloadError (2001). "No update" (1001) and the rest wait as usual.
        let failed = error.code == 1002 || error.code == 2001
        let code = error.code
        MainActor.assumeIsolated {
            guard failed, automatic, !installing else { return }
            CaptureLog.line("mac-update check-failed code=\(code) retry=\(Int(Self.retryDelay))s")
            retry?.invalidate()
            retry = Timer.scheduledTimer(withTimeInterval: Self.retryDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.automatic, self.controller.updater.canCheckForUpdates else { return }
                    self.controller.updater.checkForUpdatesInBackground()
                }
            }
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
