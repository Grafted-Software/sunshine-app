import Foundation

/// Fetches the server's detection tuning (`GET /v1/config`) once per launch,
/// and when Settings → Developer asks. One conditional request, usually a 304
/// of a few hundred bytes; nothing polls. The values apply from the next
/// classified frame (stage 2 reloads if its model or compute units changed).
@MainActor
enum TuningSync {
    private static var syncedThisLaunch = false

    /// Once per launch; an attempt that didn't reach the server (offline)
    /// leaves it for the next time the app comes to the front.
    static func syncOnLaunch(using api: SunshineAPI, manager: ScreenCaptureManager) async {
        guard !syncedThisLaunch else { return }
        syncedThisLaunch = true
        if await sync(using: api, manager: manager).hasPrefix("couldn't") {
            syncedThisLaunch = false
        }
    }

    /// Returns a short state for the Developer card, also logged as `tuning …`.
    static func sync(using api: SunshineAPI, manager: ScreenCaptureManager) async -> String {
        let state: String
        do {
            if let fetched = try await api.tuning(etag: CaptureDefaults.remoteTuningETag) {
                if CaptureDefaults.storeRemoteTuning(fetched.data, etag: fetched.etag) {
                    state = "updated \(CaptureDefaults.remoteTuning.version ?? "(no version)")"
                    manager.stage2SettingsChanged()
                } else {
                    state = "the server's tuning isn't valid; keeping the last one"
                }
            } else {
                state = "unchanged \(CaptureDefaults.remoteTuning.version ?? "")"
            }
            CaptureDefaults.remoteTuningSyncedAt = Date()
        } catch APIError.http(404, _) {
            let had = CaptureDefaults.remoteTuningJSON != nil
            CaptureDefaults.clearRemoteTuning()
            CaptureDefaults.remoteTuningSyncedAt = Date()
            if had {
                manager.stage2SettingsChanged()
            }
            state = "the server has no tuning; built-in defaults"
        } catch {
            state = "couldn't ask the server: \(ErrorCopy.message(for: error) ?? "unknown error")"
        }
        CaptureLog.line("tuning \(state)")
        return state
    }
}
