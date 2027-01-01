import Foundation

// Foundation only, so `scripts/linux-typecheck/check.sh` can run this file's tests on Linux
// (`scripts/linux-typecheck/tests/KeywordSupportTests.swift`).

/// The keyword lists (`keywords.txt`, `keywords-context.txt` in Core/Detection).
/// One word or phrase per line, matched as a whole word, or as a word start with a
/// trailing `*` ("porn*" hits "pornhub"). A phrase's words follow each other with
/// any whitespace between ("escort service": "escort" alone is a presidential
/// escort). In the address bar's domain, where words run together (a phrase's
/// with or without hyphens), an explicit word counts anywhere and an ambiguous
/// one at the start of a label ("sexstories.com", not "essex.gov.uk").
struct KeywordLists: Equatable {
    /// Explicit: in the address or a search they count on their own.
    var explicit: [String] = []
    /// Ambiguous ("Sex: Female" on an adoption listing): count in the domain,
    /// or with an image's support.
    var context: [String] = []
}

/// The listed keyword a frame's or page's text matched, and where.
struct KeywordMatch: Equatable {
    let word: String
    let explicit: Bool
    /// Found in the address bar's domain.
    let inSource: Bool
    /// Found in a search the user typed (1.7.7; Safari: the address's search
    /// query; Windows: a search page's window title).
    var inSearch = false

    /// A listed pair ("free porn"), not a single word ("porn").
    var isPair: Bool { word.contains(where: \.isWhitespace) }

    /// Whether the word counts at `imageScore` (the image models', stage 2's
    /// when it ran, or in Safari's page text an image on the same page).
    ///
    /// 1.7.7 (field testing): with `needsSupport` (`keywords.needSupport`, on by
    /// default) a word counts only in the address, an explicit word in a search,
    /// or with an image score of `KeywordSupport.imageScore`: a word in text alone
    /// flagged ordinary reading (18 alerts in the logs, at most one judged right).
    /// From Jan 2027 (field testing) a single word in text never counts, whatever the
    /// image: only a pair ("free porn") does, with an image's support.
    /// Without it, an explicit word counts anywhere, as before 1.7.7.
    func counts(imageScore: Double, needsSupport: Bool) -> Bool {
        support(imageScore: imageScore, needsSupport: needsSupport) != nil
    }

    /// What made it count, for the log: "address", "search", "image", or
    /// "alone" (an explicit word with the rule off); nil when it doesn't count.
    func support(imageScore: Double, needsSupport: Bool) -> String? {
        if inSource { return "address" }
        if explicit && inSearch { return "search" }
        if (isPair || !needsSupport) && imageScore >= KeywordSupport.imageScore { return "image" }
        if explicit && !needsSupport { return "alone" }
        return nil
    }
}

enum KeywordSupport {
    /// The image score from which a listed pair in text counts
    /// (`Detector.keywordSupportScore`; ambiguous words since Oct 24, every word from 1.7.7, pairs only from Jan 2027).
    static let imageScore = 0.30

    /// The first listed word that can count, best first: any word in the
    /// address's domain, then an explicit word in the search, then a word in
    /// the text or the search: pairs of either list, then single words, which
    /// don't count there (explicit ones first). Each list is tried in its order. So a word in the text, which may not count, never hides one
    /// in the address that does (before 1.7.7 the first word found anywhere
    /// was returned: "porn" in the text before "hentai" in the host).
    /// In text a word matches whole ("sex" misses "sexy", "xxx" misses
    /// "xxxl"); "porn*" matches as a word start. In the domain, explicit words
    /// anywhere and ambiguous ones at a label's start.
    static func match(text: String, domain: String?, search: String? = nil, lists: KeywordLists) -> KeywordMatch? {
        let both = [(lists.explicit, true), (lists.context, false)]
        if let domain, !domain.isEmpty {
            for (words, explicit) in both {
                for keyword in words {
                    let word = stem(keyword)
                    guard !word.isEmpty else { continue }
                    // A phrase's words run together or with hyphens ("escortservice", "escort-service").
                    let joined = phraseWords(word).map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "-?")
                    let inDomain = domain.range(of: (explicit ? "" : "(^|[.-])") + joined, options: .regularExpression) != nil
                    if inDomain {
                        return KeywordMatch(word: word, explicit: explicit, inSource: true)
                    }
                }
            }
        }
        let query = search ?? ""
        if !query.isEmpty {
            for keyword in lists.explicit where inText(query, keyword) {
                return KeywordMatch(word: stem(keyword), explicit: true, inSource: false, inSearch: true)
            }
        }
        for pairs in [true, false] {
            for (words, explicit) in both {
                for keyword in words where inText(text, keyword) || (!explicit && inText(query, keyword)) {
                    let match = KeywordMatch(word: stem(keyword), explicit: explicit, inSource: false)
                    if match.isPair == pairs { return match }
                }
            }
        }
        return nil
    }

    private static func stem(_ keyword: String) -> String {
        keyword.hasSuffix("*") ? String(keyword.dropLast()) : keyword
    }

    /// A listed phrase's words ("escort service": two); a single word is a phrase of one.
    private static func phraseWords(_ word: String) -> [String] {
        word.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    /// A word, or a phrase whose words follow each other with any whitespace between
    /// ("escort\nservice" on two lines of a screen), matched whole; `*` ends it at a word start.
    private static func inText(_ text: String, _ keyword: String) -> Bool {
        let words = phraseWords(stem(keyword))
        guard !words.isEmpty, !text.isEmpty else { return false }
        let phrase = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "\\s+")
        let pattern = "\\b" + phrase + (keyword.hasSuffix("*") ? "" : "\\b")
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Safari's page text and images come in separate messages, so with the
/// support rule (1.7.7) a listed pair in a page's text takes its support from
/// an image or video frame on the same host within `seconds`, whichever came
/// first: an image that reached `KeywordSupport.imageScore` supports a word
/// that comes after it, and a word that waits is counted when such an image
/// comes. Hosts are the page's own (an embedded frame's images come under the
/// frame's host, so an ad's don't support the page). In memory: the handler
/// process outlives a page, and a new one starts empty.
struct PageSupport {
    static let seconds: TimeInterval = 120
    /// At most this many hosts are remembered, the oldest dropped first.
    static let hosts = 50

    private var images: [String: Date] = [:]
    private var words: [String: (match: KeywordMatch, at: Date)] = [:]

    /// An image or frame on `host` scored `score` (the explicit image score
    /// that counts). Returns a word that waited on this host and now counts.
    mutating func image(host: String, score: Double, at now: Date) -> KeywordMatch? {
        prune(now)
        guard score >= KeywordSupport.imageScore else { return nil }
        images[host] = now
        trim(&images) { $0 }
        return words.removeValue(forKey: host)?.match
    }

    /// A word on `host` that doesn't count by itself: true when an image on the
    /// host supports it now; else it waits for one (the latest per host). A single word never counts in
    /// text, so it neither counts here nor takes a waiting pair's place.
    mutating func word(_ match: KeywordMatch, host: String, at now: Date) -> Bool {
        prune(now)
        guard match.isPair else { return false }
        if images[host] != nil {
            return true
        }
        words[host] = (match, now)
        trim(&words) { $0.at }
        return false
    }

    mutating func reset() {
        images = [:]
        words = [:]
    }

    private mutating func prune(_ now: Date) {
        images = images.filter { now.timeIntervalSince($0.value) <= Self.seconds }
        words = words.filter { now.timeIntervalSince($0.value.at) <= Self.seconds }
    }

    private func trim<Value>(_ table: inout [String: Value], at: (Value) -> Date) {
        while table.count > Self.hosts, let oldest = table.min(by: { at($0.value) < at($1.value) }) {
            table.removeValue(forKey: oldest.key)
        }
    }
}
