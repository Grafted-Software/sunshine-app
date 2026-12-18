import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Pending label-only events, persisted to Application Support, sent with a
/// heartbeat in one `POST /v1/sync` per flush. Each flush first takes in what
/// the Safari extension queued (`SharedEventQueue`). Main-thread only.
///
/// Flush triggers: an urgent event, a 15-minute timer, sharing start/stop
/// (`ScreenCaptureManager.transition`), app foreground and launch
/// (`ScreenCaptureApp`), and sign-in (`AuthSession`). On 2xx the sent events
/// are removed and settings cached (by `SunshineAPI`); on 401 AuthSession
/// signs out; on 400 the sent batch can never succeed and is dropped; on
/// anything else the events stay for the next trigger.
@Observable
final class SyncQueue: EventSink {
    static let maxEvents = 500
    static let flushInterval: TimeInterval = 15 * 60

    private(set) var lastSyncAt: Date?
    private(set) var lastSyncResult: String?
    private var pending: [OutgoingEvent] = []

    var pendingCount: Int { pending.count }

    /// Returns a client for the signed-in server, or nil when signed out.
    private let api: () -> SunshineAPI?
    private let fileURL: URL
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private var flushAgain = false
    @ObservationIgnored private var timer: Timer?
    /// After a failed flush (offline at launch, say): another try in 1 minute, then 2, 4 and 8, before the 15-minute
    /// timer takes over. Reset by a flush that reaches the server.
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var retryDelay: TimeInterval = SyncQueue.firstRetryDelay
    static let firstRetryDelay: TimeInterval = 60

    init(api: @escaping () -> SunshineAPI?, fileURL: URL = SyncQueue.defaultFileURL) {
        self.api = api
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? SunshineJSON.decoder.decode([OutgoingEvent].self, from: data) {
            pending = stored
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.flushInterval, repeats: true) { [weak self] _ in
            self?.flush(reason: "timer")
        }
    }

    static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent(CaptureIDs.hostBundleId, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("sync-queue.json")
    }

    // MARK: - EventSink

    /// Dropped while signed out, so events aren't sent to the next account.
    func enqueue(_ event: OutgoingEvent) {
        precondition(Thread.isMainThread, "SyncQueue is main-thread only")
        guard api() != nil else {
            CaptureLog.line("sync-event-dropped signed-out")
            return
        }
        guard let event = Self.sanitized(event) else {
            CaptureLog.line("sync-event-dropped non-finite-score")
            return
        }
        pending = Self.capped(pending + [event], limit: Self.maxEvents)
        persist()
        if event.tier == "urgent" {
            flush(reason: "urgent")
        }
    }

    /// One flush at a time. A trigger during a flush runs one more flush after it.
    func flush(reason: String) {
        precondition(Thread.isMainThread, "SyncQueue is main-thread only")
        guard let api = api() else { return }
        guard !flushing else {
            flushAgain = true
            return
        }
        flushing = true
        flushAgain = false
        // Safari holds whose page never answered, when the Safari handler hasn't
        // run since to settle them (iOS ended it after Safari left the screen).
        let settled = SafariReport.settleExpired(now: Date())
        AlertNotice.post(for: settled)
        let queued = (SharedEventQueue.drain() + settled).compactMap(Self.sanitized)
        if !queued.isEmpty {
            pending = Self.capped(pending + queued, limit: Self.maxEvents)
            persist()
        }
        let batch = Array(pending.prefix(Self.maxEvents))
        let body = SyncBody(heartbeat: Self.heartbeat(), events: batch)
        // Lets the sharing-stop heartbeat finish after the phone locks (on the Mac, keeps App Nap away).
        let background = BackgroundTask(name: "sunshine-sync")

        Task { @MainActor [weak self] in
            let result: String
            let removeSent: Bool
            do {
                try await api.sync(body)
                result = "ok events=\(batch.count)"
                removeSent = true
            } catch APIError.http(400, _) {
                // A rejected body never succeeds; keep it and the queue wedges forever.
                result = "dropped-invalid count=\(batch.count)"
                removeSent = true
            } catch {
                result = "failed \(error)"
                removeSent = false
            }
            if let self {
                if removeSent {
                    let sent = Set(batch.map(\.id))
                    self.pending.removeAll { sent.contains($0.id) }
                    self.persist()
                }
                if result.hasPrefix("ok") {
                    self.lastSyncAt = Date()
                }
                self.scheduleRetry(failed: !removeSent)
                self.lastSyncResult = result
                CaptureLog.line("sync-\(result) reason=\(reason) pending=\(self.pending.count)")
                self.flushing = false
                if self.flushAgain {
                    self.flush(reason: "again")
                }
            }
            background.end()
        }
    }

    private func scheduleRetry(failed: Bool) {
        retryTimer?.invalidate()
        retryTimer = nil
        guard failed else {
            retryDelay = Self.firstRetryDelay
            return
        }
        guard retryDelay < Self.flushInterval else { return }
        let delay = retryDelay
        retryDelay *= 2
        retryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.flush(reason: "retry")
        }
    }

    /// One sync with the pending events and a fresh heartbeat, awaited, so a
    /// user-initiated sign-out reaches the server as sharing=false. Errors are ignored.
    @MainActor
    func finalFlush() async {
        guard let api = api() else { return }
        let body = SyncBody(heartbeat: Self.heartbeat(), events: Array(pending.prefix(Self.maxEvents)))
        do {
            try await api.sync(body)
            CaptureLog.line("sync-final-ok events=\(body.events.count)")
        } catch {
            CaptureLog.line("sync-final-failed \(error)")
        }
    }

    /// Drops every pending event, e.g. on sign-out.
    func clear() {
        precondition(Thread.isMainThread, "SyncQueue is main-thread only")
        pending = []
        _ = SharedEventQueue.drain() // the extension's queued events go with the account
        lastSyncAt = nil
        lastSyncResult = nil
        scheduleRetry(failed: false)
        persist()
    }

    // MARK: - Pure helpers

    /// Keeps at most `limit` events, dropping the oldest digest-tier events
    /// first and only then the oldest events of any tier.
    static func capped(_ events: [OutgoingEvent], limit: Int) -> [OutgoingEvent] {
        var events = events
        while events.count > limit {
            let index = events.firstIndex { $0.tier == "digest" } ?? 0
            events.remove(at: index)
        }
        return events
    }

    /// Fits the event to the contract: nil for a non-finite score, `source` cut
    /// to 253 characters (domains and "unknown" are ASCII), empty source → "unknown".
    static func sanitized(_ event: OutgoingEvent) -> OutgoingEvent? {
        guard event.score.isFinite else { return nil }
        let source = String(event.source.prefix(253))
        var sanitized = OutgoingEvent(
            id: event.id,
            at: event.at,
            source: source.isEmpty ? "unknown" : source,
            category: event.category,
            score: event.score,
            tier: event.tier,
            channel: event.channel
        )
        // What decided it, as the app set it (the server drops a malformed value, not the event).
        sanitized.trigger = event.trigger
        sanitized.detail = event.detail
        sanitized.found = event.found
        sanitized.looks = event.looks
        sanitized.agreement = event.agreement
        sanitized.shielded = event.shielded
        return sanitized
    }

    #if os(macOS)
    private static let osName = "macOS"
    #else
    private static let osName = "iOS"
    #endif

    static func heartbeat(at date: Date = Date()) -> Heartbeat {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return Heartbeat(
            at: date,
            sharing: CaptureDefaults.broadcastState == "active",
            os: "\(osName) \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            appVersion: appVersion ?? "0"
        )
    }

    private func persist() {
        guard let data = try? SunshineJSON.encoder.encode(pending) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            CaptureLog.line("sync-queue-write-failed")
        }
    }
}

#if os(iOS)
/// One `beginBackgroundTask`, ended exactly once: by the work or on expiry.
/// Used by the sync flush and `AuthSession.reportMonitoring`.
final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        MainActor.assumeIsolated {
            id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                self?.end()
            }
        }
    }

    /// Main thread only (the flush Task and the expiration handler both are).
    func end() {
        MainActor.assumeIsolated {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
#else
/// The Mac never suspends a running app, but App Nap can slow one whose window is hidden: a
/// `ProcessInfo` activity keeps the sync and monitoring reports at full speed until they end.
final class BackgroundTask {
    private var activity: NSObjectProtocol?

    init(name: String) {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: name)
    }

    func end() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }
}
#endif
