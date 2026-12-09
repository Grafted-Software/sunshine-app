import Foundation

/// Events the Safari extension couldn't send, in the App Group. The app's
/// SyncQueue drains them on its next flush. Both processes go through an
/// NSFileCoordinator around every read-modify-write.
enum SharedEventQueue {
    static let maxEvents = 500

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: CaptureIDs.appGroup)?
            .appendingPathComponent("safari-queue.json")
    }

    static func append(_ events: [OutgoingEvent]) {
        // ponytail: keeps the newest 500; SyncQueue.capped prefers digest drops once drained.
        update { Array(($0 + events).suffix(maxEvents)) }
    }

    /// Returns and removes everything queued.
    static func drain() -> [OutgoingEvent] {
        var drained: [OutgoingEvent] = []
        update { current in
            drained = current
            return []
        }
        return drained
    }

    private static func update(_ change: ([OutgoingEvent]) -> [OutgoingEvent]) {
        guard let fileURL else {
            CaptureLog.line("shared-queue-no-container")
            return
        }
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: fileURL,
            options: [],
            error: &coordinationError
        ) { url in
            let current = (try? Data(contentsOf: url))
                .flatMap { try? SunshineJSON.decoder.decode([OutgoingEvent].self, from: $0) } ?? []
            let next = change(current)
            guard next != current else { return }
            do {
                if next.isEmpty {
                    try FileManager.default.removeItem(at: url)
                } else {
                    try SunshineJSON.encoder.encode(next).write(to: url, options: .atomic)
                }
            } catch {
                CaptureLog.line("shared-queue-write-failed")
            }
        }
        if coordinationError != nil {
            CaptureLog.line("shared-queue-coordination-failed")
        }
    }
}
