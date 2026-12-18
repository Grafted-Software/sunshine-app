import Foundation

/// Score cut-offs from the server. `score >= urgent` is urgent,
/// `score >= digest` is digest, anything lower produces no event.
struct Thresholds: Codable, Equatable {
    var digest: Double = 0.60
    var urgent: Double = 0.90

    /// "urgent", "digest", or nil below both cut-offs.
    func tier(for score: Double) -> String? {
        if score >= urgent { return "urgent" }
        if score >= digest { return "digest" }
        return nil
    }

    var logDescription: String {
        "digest=\(String(format: "%.2f", digest)) urgent=\(String(format: "%.2f", urgent))"
    }

    /// The Settings → Sensitivity level these cut-offs are; nil for any other
    /// pair (custom on the server, or a Developer override). The canonical
    /// pairs in `SensitivityLevel` identify the level; the cut-offs it scores
    /// at can come from the server's tuning (`CaptureDefaults.effectiveThresholds`).
    var level: SensitivityLevel? {
        SensitivityLevel.allCases.first { level in
            abs(level.thresholds.digest - digest) < 0.001 && abs(level.thresholds.urgent - urgent) < 0.001
        }
    }

    /// The suggestive signal (swimwear, scant clothing) on these cut-offs'
    /// scale, so one score still picks the tier: at `cuts.digest` it scores
    /// `digest`, at `cuts.urgent` it scores `urgent`, linearly between.
    /// `CaptureDefaults.suggestiveScore` picks the level's cuts.
    ///
    /// Suggestive content is never urgent (Nov 6): the score stops just under
    /// `urgent`, so it is reported as concerning at most. A swimsuit label at
    /// 0.27 had sent "very likely explicit" to the partners at once; Windows
    /// caps the same way (`Cuts::on_scale`).
    func suggestiveScore(_ signal: Double, cuts: (digest: Double, urgent: Double)) -> Double {
        guard signal >= cuts.digest, cuts.urgent > cuts.digest else { return 0 }
        let score = digest + (signal - cuts.digest) / (cuts.urgent - cuts.digest) * (urgent - digest)
        return min(score, urgent - Thresholds.belowUrgent)
    }

    /// How far under `urgent` a suggestive score stops.
    static let belowUrgent = 0.01
}

/// Settings → Sensitivity. Low reports explicit content only; Medium also
/// swimwear and scant clothing; High anything suggestive. The cut-offs apply
/// to the explicit score (NSFW models, explicit keywords, Sensitive Content
/// Analysis); `suggestive` adds the swimwear signal (Vision's swimsuit label,
/// stage 2's suggestive class) on Medium and High.
enum SensitivityLevel: CaseIterable {
    case low, medium, high

    var thresholds: Thresholds {
        switch self {
        case .low: return Thresholds(digest: 0.75, urgent: 0.95)
        case .medium: return Thresholds(digest: 0.60, urgent: 0.90)
        case .high: return Thresholds(digest: 0.45, urgent: 0.80)
        }
    }

    /// What the level scores at, before the server's tuning: the preset pair,
    /// except High, which reports from 0.60 like Medium (Nov 6). At 0.45 the
    /// explicit image score flagged ordinary photos, drawings and cooking
    /// reels several times a day, for a few points of explicit catch; High
    /// still differs by counting more suggestive content. The preset pair
    /// (`thresholds`) stays what identifies the level. Windows:
    /// `SensitivityLevel::scoring`.
    var scoring: Thresholds {
        switch self {
        case .low, .medium: return thresholds
        case .high: return Thresholds(digest: 0.60, urgent: 0.80)
        }
    }

    /// Suggestive signal cut-offs. Oct 24 on an iPad: the swimsuit label read
    /// 0.22 to 0.71 on swimwear photos and at most 0.03 on cooking videos,
    /// dog pages and ordinary screens. Lowered from 0.25 / 0.40 and 0.15 / 0.30
    /// after the Oct 25 blind evaluation (BlindEval/): neutral photos' signal
    /// peaked at 0.021 on iOS (0.04 at the 99th percentile on Windows), and
    /// more swimwear and lingerie reached Medium and High; the same on Windows.
    var suggestive: (digest: Double, urgent: Double)? {
        switch self {
        case .low: return nil
        case .medium: return (0.20, 0.35)
        case .high: return (0.10, 0.25)
        }
    }

    /// The soulair-vision add-on's own cut-offs, as on Windows
    /// (`SensitivityLevel::vision`): its scale isn't the suggestive signal's.
    /// None on Low.
    var vision: (digest: Double, urgent: Double)? {
        switch self {
        case .low: return nil
        case .medium, .high: return (0.60, 0.80)
        }
    }

    /// The add-on's revealing output's own cut-offs, as on Windows
    /// (`SensitivityLevel::revealing`): it counts on High only, and higher
    /// than the other two outputs. At the shared 0.60 / 0.80 a 0.66 revealing
    /// on an ordinary image in Safari reported at 55% (Nov 5).
    var revealing: (digest: Double, urgent: Double)? {
        switch self {
        case .low, .medium: return nil
        case .high: return (0.75, 0.90)
        }
    }
}

/// One label-only event as sent in `POST /v1/sync`.
struct OutgoingEvent: Codable, Equatable {
    let id: UUID
    let at: Date
    let source: String
    let category: String // "sexual" | "test"
    let score: Double
    let tier: String // "digest" | "urgent"
    /// "safari" for the Safari extension; nil (sent as nothing) means screen.
    var channel: String? = nil
    /// What decided it, for the reports (`AlertContext`); nil is sent as nothing.
    var trigger: String? = nil
    var detail: String? = nil
    var found: String? = nil
    /// 1: seen once. 2: confirmed on a second look or capture.
    var looks: Int? = nil
    var agreement: String? = nil
    /// Seen while Sunshine Shield covered the screen (Mac and Windows): sent at digest level, and the report adds the
    /// Shield note. Nil is sent as nothing.
    var shielded: Bool? = nil

    /// The same event at digest level, marked as covered by Sunshine Shield.
    func shieldedCopy() -> OutgoingEvent {
        var event = OutgoingEvent(
            id: id, at: at, source: source, category: category, score: score, tier: "digest",
            channel: channel, trigger: trigger, detail: detail, found: found, looks: looks, agreement: agreement
        )
        event.shielded = true
        return event
    }

    /// The same event with what decided it.
    func with(_ context: AlertContext?, looks: Int?) -> OutgoingEvent {
        var event = self
        event.trigger = context?.trigger
        event.detail = context?.detail
        event.found = context?.found
        event.agreement = context?.agreement
        event.looks = looks
        return event
    }
}

/// Receives events on the main queue. `SyncQueue` conforms.
protocol EventSink: AnyObject {
    func enqueue(_ event: OutgoingEvent)
    /// Called on the main queue when sharing starts or stops.
    func flush(reason: String)
}

/// Groups flagged frames into episodes so a long session yields one event,
/// not one every 5 s. Flagged frames of a category within `windowSeconds` of
/// the previous flagged frame share an episode. The first flagged frame emits
/// an event; later ones emit nothing, except the first urgent frame in an
/// episode that had only been digest, which emits one urgent event.
/// Codable so the short-lived Safari extension can keep its state in the App Group.
struct EpisodeTracker: Codable {
    static let defaultWindowSeconds: TimeInterval = 120

    private struct Episode: Codable {
        var lastFlaggedAt: Date
        var tier: String
    }

    private var episodes: [String: Episode] = [:]

    mutating func observe(
        category: String,
        score: Double,
        source: String,
        at: Date,
        thresholds: Thresholds,
        windowSeconds: TimeInterval = EpisodeTracker.defaultWindowSeconds
    ) -> OutgoingEvent? {
        guard let tier = thresholds.tier(for: score) else { return nil }

        let event = OutgoingEvent(
            id: UUID(),
            at: at,
            source: source,
            category: category,
            score: score,
            tier: tier
        )

        if var episode = episodes[category],
           at.timeIntervalSince(episode.lastFlaggedAt) <= windowSeconds {
            episode.lastFlaggedAt = at
            let upgrade = tier == "urgent" && episode.tier == "digest"
            if upgrade {
                episode.tier = "urgent"
            }
            episodes[category] = episode
            return upgrade ? event : nil
        }

        episodes[category] = Episode(lastFlaggedAt: at, tier: tier)
        return event
    }

    /// Forgets running episodes, so the next flagged frame sends an event.
    mutating func reset() {
        episodes = [:]
    }
}
