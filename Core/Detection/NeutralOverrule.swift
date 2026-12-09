import Foundation

/// Freepik's "neutral" overrules the suggestive signals (1.7.6, Nov 27, field testing).
///
/// The soulair-vision add-on (swimwear, underwear, revealing) and Vision's swimsuit
/// label used to count beside Freepik's verdict, the higher winning, so they reported
/// pictures Freepik had looked at and called neutral (all three flagged lines of field
/// log 16: "neutral 1.00"). Now a suggestive signal counts for nothing when Freepik has
/// looked at the picture it came from and its P(neutral) is at or above the cut-off
/// (`CaptureDefaults.defaultNeutralOverrulesFrom`). Without a verdict it counts as
/// before: a missing second opinion is never a missing report. Freepik's own scores
/// are never touched. Only with Freepik as the model (`Stage2Model.freepik.id`): the
/// cut-off was measured on it. Windows has the same rule (`Cuts::score_why`).
///
/// Foundation only, so it type-checks and runs on Linux.
enum NeutralOverrule {
    /// Whether Freepik's P(neutral) overrules a suggestive signal; false without a verdict.
    static func overrules(neutral: Double?, from cutOff: Double) -> Bool {
        guard let neutral else { return false }
        return neutral >= cutOff
    }

    /// The index of the highest value above 0, the first one on a tie; nil when none is above 0.
    static func peak(_ values: [Double]) -> Int? {
        var best: Int?
        for (index, value) in values.enumerated() where value > 0 {
            if let current = best, values[current] >= value { continue }
            best = index
        }
        return best
    }

    /// Screen share's rule over one frame. `signals`: each suggestive signal, whether
    /// it counts this frame (its score above 0) and the crop it peaked on. `seen`:
    /// Freepik's P(neutral) on each crop it already classified this frame; a crop it
    /// hasn't seen is looked at once through `look`, and what it saw joins `seen`.
    /// `look` gives Freepik's P(neutral), nil when there's no verdict (the look failed,
    /// or a cap held it back), and a detail for the log either way (the verdict's
    /// classes, `failed`, `capped`). Returns, per signal, whether it is overruled, and
    /// the detail of each look taken, so every look and every skip leaves a log line.
    static func judge<Crop: Equatable>(
        signals: [(counts: Bool, crop: Crop)],
        seen: inout [(crop: Crop, neutral: Double)],
        from cutOff: Double,
        look: (Crop) -> (neutral: Double?, detail: String)
    ) -> (overruled: [Bool], looks: [String]) {
        var overruled: [Bool] = []
        var looks: [String] = []
        // Crops already tried without a verdict, so a second signal on the same crop doesn't try again.
        var failed: [Crop] = []
        for signal in signals {
            guard signal.counts else {
                overruled.append(false)
                continue
            }
            var neutral = seen.first(where: { $0.crop == signal.crop })?.neutral
            if neutral == nil, !failed.contains(signal.crop) {
                let verdict = look(signal.crop)
                looks.append(verdict.detail)
                if let value = verdict.neutral {
                    seen.append((crop: signal.crop, neutral: value))
                    neutral = value
                } else {
                    failed.append(signal.crop)
                }
            }
            overruled.append(overrules(neutral: neutral, from: cutOff))
        }
        return (overruled, looks)
    }
}
