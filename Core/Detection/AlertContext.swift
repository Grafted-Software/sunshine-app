import Foundation

/// What decided an alert, sent with its event so a report can say it plainly
/// (Nov 3): a false alarm must read as one, not as "sexual content". Labels
/// only, never content: `detail` is the kind of suggestive content or a word
/// from Sunshine's own keyword lists. The server's contract names the values.
struct AlertContext: Equatable, Codable {
    /// explicit | suggestive | nudity_check | keyword | test
    var trigger: String
    /// suggestive: swimwear | underwear | revealing (nil: suggestive in general);
    /// keyword: the listed word.
    var detail: String?
    /// image | video | page_text | address | search | screen | screen_text | window_title
    /// (search: 1.7.7, a listed word typed in a search)
    var found: String?
    /// Images: two_models when two independent models agreed, else one_model.
    var agreement: String?

    /// The part that decided a score: the highest of the parts it's made of
    /// (each with what it is), an earlier one on a tie. Nil when none is above 0.
    static func deciding(_ parts: [(score: Double, context: AlertContext)]) -> AlertContext? {
        var best: (score: Double, context: AlertContext)?
        for part in parts where part.score.isFinite && part.score > (best?.score ?? 0) {
            best = part
        }
        return best?.context
    }

    /// Where a matched listed word was: the address bar's domain, a search
    /// (1.7.7), or the text where it was looked for.
    static func keyword(_ match: KeywordMatch, foundIn text: String) -> AlertContext {
        let found = match.inSource ? "address" : match.inSearch ? "search" : text
        return AlertContext(trigger: "keyword", detail: String(match.word.prefix(32)), found: found)
    }
}
