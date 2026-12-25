import Foundation

/// The answer to the age question before sign-in (Dec 24). The server keeps `adult` or `teen`; `child` never leaves the
/// device, because nobody under 13 gets as far as an account.
enum AgeGroup: String {
    case child, teen, adult

    private static let key = "ageGroup"

    static var saved: AgeGroup? {
        get { UserDefaults.standard.string(forKey: key).flatMap(AgeGroup.init) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: key) }
    }

    /// The group for a store's age range, nil when it says nothing. The bounds are the youngest and oldest possible
    /// ages; the youngest range has no lower bound and the oldest no upper.
    init?(lower: Int?, upper: Int?) {
        guard lower != nil || upper != nil else { return nil }
        switch lower ?? 0 {
        case ..<13: self = .child
        case ..<18: self = .teen
        default: self = .adult
        }
    }
}
