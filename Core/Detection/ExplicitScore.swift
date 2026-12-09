import Foundation

/// How stage 1's explicit image score combines the built-in NSFW model
/// (lovoo) with Marqo's own explicit output, which comes free with the
/// soulair-vision add-on's run. Settings → Developer, per channel; the
/// server's `stage1.explicit` and `safari.explicit`.
///
/// Oct 25, the blind evaluations' shared images (lovoo from iOS, Marqo from
/// Windows; % reaching High's review / urgent): lovoo alone flagged 22% / 7%
/// of neutral photos, which Safari, with no stage 2, reported as they were.
/// The geometric mean flagged 1% / 0% and kept 70% / 40% of the explicit set
/// (lovoo alone 70% / 50%, the lower of the two 60% / 25%).
enum ExplicitScore: String, CaseIterable {
    /// lovoo alone, as before 1.6.6.
    case lovoo
    /// The geometric mean of the two: neither one alone lifts it. Default.
    case both
    /// The lower of the two.
    case strict
    /// Marqo alone.
    case marqo

    /// The combined score on one crop (`Detector` keeps the best crop's).
    /// Without Marqo (the add-on isn't downloaded or is off), lovoo alone;
    /// with lovoo off, Marqo alone.
    func score(lovoo: Double?, marqo: Double?) -> Double {
        switch (lovoo, marqo) {
        case (nil, nil):
            return 0
        case let (lovoo?, nil):
            return lovoo
        case let (nil, marqo?):
            return marqo
        case let (lovoo?, marqo?):
            switch self {
            case .lovoo: return lovoo
            case .both: return (lovoo * marqo).squareRoot()
            case .strict: return min(lovoo, marqo)
            case .marqo: return marqo
            }
        }
    }

    /// Settings → Developer's segment title.
    var title: String {
        switch self {
        case .lovoo: return "Off"
        case .both: return "Both"
        case .strict: return "Strict"
        case .marqo: return "Marqo"
        }
    }
}
