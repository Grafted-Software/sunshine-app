import Foundation

// Foundation only, so `scripts/linux-typecheck/check.sh` can run this file's tests on Linux
// (`scripts/linux-typecheck/tests/Stage2Rules/main.swift`).

/// How stage 2's explicit score counts on screen share (iOS 1.7.9), the same as
/// Safari's closer look counts it (`SafariChecker.closerLook`): Freepik's verdict
/// says what an image is, but it doesn't report alone. Windows has the same rules in
/// `core::score::Cuts::scored`.
enum Stage2Rules {
    /// Stage 2's explicit score (Freepik's medium + high) as it counts, and a log note.
    /// - `marqo`: Marqo's score on the crop stage 2 judged. Nil when Marqo didn't run
    ///   there: then neither rule applies, since a missing second opinion is never a
    ///   missing report.
    /// - `floor`: under it the score counts for nothing (`stage2.explicitMarqoFloor`,
    ///   0.15: Safari's closer-look gate; field testing). Nil: off.
    /// - `urgentNeedsBoth`: at Urgent it needs Marqo at the concerning cut-off, else it
    ///   stops just under Urgent (`stage2.urgentNeedsBoth`, as `safari.urgentNeedsBoth`).
    /// The note is ` s2gated=<the score>` or ` s2urgent=capped`, else empty.
    static func explicit(
        _ score: Double, marqo: Double?, floor: Double?, urgentNeedsBoth: Bool, digest: Double, urgent: Double
    ) -> (score: Double, note: String) {
        guard let marqo else { return (score, "") }
        if let floor, marqo < floor, score > 0 {
            return (0, " s2gated=" + String(format: "%.2f", score))
        }
        if urgentNeedsBoth, score >= urgent, marqo < digest {
            return (min(score, max(digest, urgent - 0.01)), " s2urgent=capped")
        }
        return (score, "")
    }
}
