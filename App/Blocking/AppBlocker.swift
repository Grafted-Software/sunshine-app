import Combine
import FamilyControls
import Foundation
import ManagedSettings
import Observation

/// "App Monitoring": shields the chosen apps, categories and web domains
/// whenever screen sharing isn't active. The shields persist across kills and
/// reboots, which is the intended fail-safe. App-only; the two shield extensions
/// only draw the block screen. Main thread only.
@Observable
final class AppBlocker {
    static let shared = AppBlocker()

    /// The user's toggle. Choosing apps turns it on.
    private(set) var enabled: Bool
    /// Opaque picker tokens, kept as JSON in the App Group.
    private(set) var selection: FamilyActivitySelection
    /// Screen Time access. Refreshed on foreground and after asking.
    private(set) var approved: Bool

    /// Sends `POST /v1/monitoring` for source "apps". Set by the app.
    @ObservationIgnored var onReport: ((_ state: String, _ count: Int, _ previous: Int?) -> Void)?
    @ObservationIgnored private var sharingActive = false
    @ObservationIgnored private let store = ManagedSettingsStore(named: LockGrace.storeName)
    @ObservationIgnored private let defaults = UserDefaults(suiteName: CaptureIDs.defaultsSuite)
    @ObservationIgnored private var statusWatch: AnyCancellable?

    private init() {
        let defaults = UserDefaults(suiteName: CaptureIDs.defaultsSuite)
        enabled = defaults?.bool(forKey: CaptureDefaultsKeys.appBlockingEnabled) ?? false
        selection = defaults?.data(forKey: CaptureDefaultsKeys.blockedApps)
            .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) } ?? FamilyActivitySelection()
        approved = AuthorizationCenter.shared.authorizationStatus == .approved
        // Fires now and on every change (willSet, so use the value passed in). Hop to
        // main: the change may come from anywhere, and onReport is set after init.
        statusWatch = AuthorizationCenter.shared.$authorizationStatus.sink { [weak self] status in
            DispatchQueue.main.async {
                self?.accessChanged(status == .approved)
            }
        }
    }

    /// Something is chosen that a Shortcuts automation can cover, which a website isn't.
    var hasApps: Bool {
        #if DEBUG
        if screenshotCount != nil { return true }
        #endif
        return approved && !(selection.applicationTokens.isEmpty && selection.categoryTokens.isEmpty)
    }

    /// What the server counts: apps + categories + web domains.
    var count: Int {
        #if DEBUG
        if let screenshotCount { return screenshotCount }
        #endif
        return selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
    }

    #if DEBUG
    /// Screenshot mode (Debug builds only): a chosen count with access and blocking on,
    /// as the simulator has no Screen Time.
    private var screenshotCount: Int?

    func showForScreenshots(count: Int) {
        screenshotCount = count
        approved = true
        enabled = true
    }
    #endif

    /// Shields the selection unless sharing is active. Idempotent; runs on every
    /// broadcast transition and on foreground. A lock grace (Developer, 1.7.1)
    /// leaves its apps open while it lasts, and ask first between its blocks
    /// (`LockGrace.applyShields`).
    func apply(sharingActive: Bool) {
        self.sharingActive = sharingActive
        LockGrace.applyShields(to: store, selection: selection, on: enabled && !sharingActive)
        // 1.7.12: a kill while sharing can't run the line above, so the extension
        // shields again once the share's heartbeat stops (`ShareBackstop`).
        if sharingActive && enabled {
            ShareBackstop.arm()
        } else {
            ShareBackstop.disarm()
        }
    }

    /// Asks for Screen Time access (only prompts the first time). Returns whether it's approved.
    /// Main actor so the observable `approved` changes on main.
    @MainActor @discardableResult
    func authorize() async -> Bool {
        let ok: Bool
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            ok = true
        } catch {
            CaptureLog.line("apps-auth-failed \(error)")
            ok = AuthorizationCenter.shared.authorizationStatus == .approved
        }
        accessChanged(ok)
        return ok
    }

    /// Saves a picker result and turns blocking on. `previous` is only sent while
    /// blocking was already on, so the server can tell a removal from a first choice.
    func choose(_ new: FamilyActivitySelection) {
        guard new != selection else { return }
        let previous = enabled ? count : nil
        CoveredApps.chose(new, insteadOf: selection)
        selection = new
        ShareBackstop.disarm() // re-armed below with the new selection
        AskFirst.stopWatch() // and so is this
        defaults?.set(try? JSONEncoder().encode(new), forKey: CaptureDefaultsKeys.blockedApps)
        save(enabled: true)
        onReport?("on", count, previous)
    }

    /// The toggle. Off clears the shields and tells partners.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        if !on {
            accessReported = false
        }
        save(enabled: on)
        onReport?(on ? "on" : "off", count, nil)
    }

    /// Settings → Developer reset: no selection, blocking off, shields cleared.
    /// Not reported; the sign-out before it already told partners.
    func reset() {
        selection = FamilyActivitySelection()
        defaults?.removeObject(forKey: CaptureDefaultsKeys.blockedApps)
        accessReported = false
        AskFirst.reset()
        CoveredApps.reset()
        save(enabled: false)
    }

    /// Foreground check: blocking on without Screen Time access means it was revoked
    /// in Settings. Fails closed: blocking and the selection stay, partners are told
    /// once, and it heals itself when access comes back.
    func checkAccess() {
        let ok = AuthorizationCenter.shared.authorizationStatus == .approved
        accessChanged(ok)
        guard enabled, !ok, !accessReported else { return }
        // ponytail: one recheck 3 s later guards against a false first read at launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            let ok = AuthorizationCenter.shared.authorizationStatus == .approved
            accessChanged(ok)
            guard enabled, !ok, !accessReported else { return }
            CaptureLog.line("apps-access-revoked")
            accessReported = true
            onReport?("off", count, nil)
        }
    }

    /// The heal path (checkAccess, authorize, the status observer). Access back while
    /// blocking is on re-applies the shields, and undoes a reported revocation with
    /// `on` (digest only on the server).
    private func accessChanged(_ ok: Bool) {
        #if DEBUG
        if screenshotCount != nil { return }
        #endif
        approved = ok
        guard ok, enabled else { return }
        apply(sharingActive: sharingActive)
        if accessReported {
            accessReported = false
            CaptureLog.line("apps-access-restored")
            onReport?("on", count, nil)
        }
    }

    /// A revocation was reported and not yet undone. Persisted, so it's reported once.
    private var accessReported: Bool {
        get { defaults?.bool(forKey: CaptureDefaultsKeys.appBlockingAccessReported) ?? false }
        set { defaults?.set(newValue, forKey: CaptureDefaultsKeys.appBlockingAccessReported) }
    }

    private func save(enabled on: Bool) {
        enabled = on
        defaults?.set(on, forKey: CaptureDefaultsKeys.appBlockingEnabled)
        apply(sharingActive: sharingActive)
    }
}
