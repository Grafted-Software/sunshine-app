import Foundation

/// How Safari's scores become events, shared by the Safari handler and the
/// app: the 120 s episode rule on Safari's own tracker, and the held scores
/// of "a report needs two looks". Holds live in the App Group, not in the
/// handler's memory: iOS ends the handler soon after Safari leaves the
/// screen, and a hold kept there vanished with it (Nov 3). The handler settles
/// a hold when its second look comes; expired ones are settled by whichever
/// process runs next: the handler on its next message, the app on each sync.
enum SafariReport {
    /// A flagged score waiting for its second look: an image until content.js
    /// says whether it stayed on screen, a video frame until that video's next
    /// frame. Keyed `u` + the image URL's hash or `v` + host and the page's
    /// video id. Holds no URL.
    struct Hold: Codable, Equatable {
        let score: Double
        let host: String
        let at: Date
        /// The image URL's hash, to remember its warning; nil for a frame.
        let urlKey: String?
        /// What decided the score, for the reports.
        var context: AlertContext?
    }

    /// A hold with no answer by then counts alone.
    static let holdSeconds: TimeInterval = 15

    /// The second look comes this long after the hold (content.js `HOLD_MS`;
    /// Dec 18: 5 s, as screen share; Dec 6: 4 s, was 3). A held video's frame that comes sooner (its first
    /// frame on playing again, a 15 s sample, one already on its way) isn't
    /// the second look: field testing had two holds settled 0.3 and 0.6 s after.
    static let holdLookSeconds: TimeInterval = 5
    /// content.js starts its timer only once native has answered, so its frame
    /// always comes later than `holdLookSeconds`; the slack only absorbs clock steps.
    static let holdLookSlack: TimeInterval = 0.25

    enum SecondLook {
        /// The image stayed on screen: the same picture, the same score.
        case still
        /// The video's next frame scored this.
        case score(Double)
        /// Gone before it could be looked at again, or never answered.
        case gone
    }

    // MARK: Holds

    static func hold(_ hold: Hold, key: String) {
        var holds = CaptureDefaults.safariHolds
        holds[key] = hold
        CaptureDefaults.safariHolds = holds
    }

    static func held(_ key: String) -> Hold? {
        CaptureDefaults.safariHolds[key]
    }

    /// Whether a look at `now` is the hold's second look, not one that came too soon.
    static func isSecondLook(_ hold: Hold, now: Date) -> Bool {
        now.timeIntervalSince(hold.at) >= holdLookSeconds - holdLookSlack
    }

    /// Removes and returns a hold, so only one process settles it.
    static func take(_ key: String) -> Hold? {
        var holds = CaptureDefaults.safariHolds
        guard let hold = holds.removeValue(forKey: key) else { return nil }
        CaptureDefaults.safariHolds = holds
        return hold
    }

    /// Settles every hold older than `holdSeconds` as alone, each at the time it
    /// was seen. Taken out of the App Group first, so the handler and the app
    /// don't both report one (a race inside those few lines remains possible).
    static func settleExpired(now: Date) -> [OutgoingEvent] {
        let holds = CaptureDefaults.safariHolds
        let expired = holds.filter { now.timeIntervalSince($0.value.at) > holdSeconds }
        guard !expired.isEmpty else { return [] }
        CaptureDefaults.safariHolds = holds.filter { !expired.keys.contains($0.key) }
        return expired.values.sorted { $0.at < $1.at }.flatMap { settle($0, second: .gone, late: true).events }
    }

    /// A held score's report, as screen share's two-capture rules: when the
    /// second look is flagged too, the lower of the two counts (urgent only if
    /// both are urgent). Sunshine gives three seconds to look away (1.7.6), so a
    /// held score whose second look found it gone, or a video whose next frame
    /// isn't flagged, isn't reported at any level (each level per its Developer
    /// switch); until 1.7.6 an urgent one went in for review. `late`: no answer
    /// came (the page couldn't look again), so nobody saw it leave: an urgent
    /// one still goes in for review and one at review level isn't reported, as
    /// before. The event keeps the time the hold was seen. `reported` is false
    /// when the hold was dropped (the handler forgets a gone image only then).
    static func settle(
        _ hold: Hold, second: SecondLook, late: Bool = false
    ) -> (warning: String?, events: [OutgoingEvent], reported: Bool) {
        let thresholds = CaptureDefaults.effectiveThresholds
        let raw = DetectionSignals.format(hold.score)
        let both: Double
        let look: String
        switch second {
        case .still:
            both = hold.score
            look = "still"
        case .score(let next):
            both = min(hold.score, next.isFinite ? next : 0)
            look = "next=\(DetectionSignals.format(next))"
        case .gone:
            both = 0
            look = late ? "expired" : "gone"
        }
        let score: Double
        var note = " look=\(look)"
        // For the reports: 2 when the second look agreed, 1 when it stood alone.
        let confirmed = both >= thresholds.digest
        if confirmed {
            score = both
            note += both >= thresholds.urgent ? " urgent=confirmed" : " review=confirmed"
        } else if hold.score >= thresholds.urgent {
            let held = CaptureDefaults.developerSafariUrgentNeedsTwo
            if held && !late {
                CaptureLog.line("safari-held urgent raw=\(raw) look=\(look) \(thresholds.logDescription)")
                return (nil, [], false)
            }
            // No answer: just under Urgent, so it goes in for review (unless the cut-offs are equal).
            score = held ? max(thresholds.digest, thresholds.urgent - 0.01) : hold.score
            note += held ? " urgent=held raw=\(raw)" : ""
        } else if CaptureDefaults.developerSafariReviewNeedsTwo {
            CaptureLog.line("safari-held review raw=\(raw) look=\(look) \(thresholds.logDescription)")
            return (nil, [], false)
        } else {
            score = hold.score
        }
        let (warning, events) = record(
            sexual: score, test: nil, host: hold.host, note: note, seenAt: late ? hold.at : nil,
            context: hold.context, looks: confirmed ? 2 : 1
        )
        return (warning, events, true)
    }

    // MARK: Recording

    /// The 120 s episode rule, on Safari's tracker in the App Group. Returns the
    /// page's warning ("urgent", or "test" for a test-mode hit alone), whether
    /// or not the rule sends an event, and the events to send. `sexual` nil
    /// when it's held; `note` ends the flag line; `seenAt` dates the event
    /// when it's settled late (the tracker still counts it now, so a late one
    /// can't reorder a running episode). `context` and `looks` go with the
    /// sexual event; a test event says it's a test, found where the context says.
    static func record(
        sexual: Double?, test: Double?, host: String, note: String = "", seenAt: Date? = nil,
        context: AlertContext? = nil, looks: Int? = nil
    ) -> (warning: String?, events: [OutgoingEvent]) {
        let now = Date()
        let thresholds = CaptureDefaults.effectiveThresholds
        let window = CaptureDefaults.episodeWindowSeconds
        let source = host.isEmpty ? "unknown" : host
        var tracker = CaptureDefaults.safariEpisodes
        var scores: [(String, Double)] = []
        if let sexual {
            scores.append(("sexual", sexual))
        }
        if let test {
            scores.append(("test", test))
        }
        var warning: String?
        if let sexual, sexual.isFinite, sexual >= thresholds.urgent {
            warning = "urgent"
        } else if let test, test.isFinite, test >= thresholds.urgent {
            warning = "test"
        }
        var events: [OutgoingEvent] = []
        for (category, score) in scores where score.isFinite {
            let event = tracker.observe(
                category: category,
                score: score,
                source: source,
                at: now,
                thresholds: thresholds,
                windowSeconds: window
            )
            if let event {
                var dated = OutgoingEvent(
                    id: event.id, at: seenAt ?? event.at, source: event.source,
                    category: event.category, score: event.score, tier: event.tier
                )
                dated.channel = "safari"
                events.append(category == "test"
                    ? dated.with(AlertContext(trigger: "test", found: context?.found), looks: nil)
                    : dated.with(context, looks: looks))
            }
            if category == "sexual", let tier = thresholds.tier(for: score) {
                // A flagged page inside a running 120 s episode sends nothing new.
                CaptureLog.line(
                    "safari-flagged tier=\(tier) score=\(DetectionSignals.format(score))"
                        + " \(thresholds.logDescription) event=\(event == nil ? 0 : 1)\(note)"
                )
            }
        }
        CaptureDefaults.safariEpisodes = tracker
        return (warning, events)
    }
}
