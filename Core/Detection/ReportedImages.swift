import Foundation

/// iOS 1.7.10 (field testing): an image Safari has reported isn't
/// reported again. The handler forgets an image it checked after 10 minutes,
/// so one picture that flagged once flagged again each time it came round: log
/// 17's alert was the picture behind log 16's, twelve hours later. Its partners
/// already have it, so a second report adds nothing.
///
/// Kept in the App Group (the handler's process is short-lived), by the image
/// address's hash only, with the warning it raised so coming back to it shows
/// the warning again without scoring it. For `days` (the tuning's
/// `safari.reportedImageDays`, 7; 0 turns it off), at most `limit` images.
/// Foundation only, so `check.sh` runs its tests.
///
/// Safari only: a video frame has no address, screen share sees pixels, and
/// Windows reads screen regions, so none of them can tell a picture it reported
/// from a new one (ROADMAP, parity).
struct ReportedImages: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let at: Date
        /// "urgent" when the page was warned, else nil.
        let warning: String?
    }

    static let defaultDays: Double = 7
    static let limit = 1000

    private(set) var entries: [String: Entry] = [:]

    /// The image's entry when it was reported within `days`.
    func reported(_ key: String, now: Date, days: Double) -> Entry? {
        guard days > 0, let entry = entries[key] else { return nil }
        return now.timeIntervalSince(entry.at) < days * 86_400 ? entry : nil
    }

    /// Remembers a reported image, dropping the expired ones and, past `limit`,
    /// the oldest. A later report of the same image keeps the stronger warning.
    mutating func add(_ key: String, warning: String?, now: Date, days: Double) {
        guard days > 0 else { return }
        var kept = warning
        if let previous = reported(key, now: now, days: days)?.warning, kept != "urgent" {
            kept = previous
        }
        entries[key] = Entry(at: now, warning: kept)
        entries = entries.filter { now.timeIntervalSince($0.value.at) < days * 86_400 }
        if entries.count > Self.limit {
            let oldest = entries.sorted { $0.value.at < $1.value.at }.prefix(entries.count - Self.limit)
            for (key, _) in oldest {
                entries.removeValue(forKey: key)
            }
        }
    }
}
