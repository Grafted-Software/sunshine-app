// Run by check.sh with Core/Detection/KeywordSupport.swift (Foundation only): the 1.7.7 keyword rule. It is
// main.swift so its checks can run at the top level.
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

let lists = KeywordLists(
    explicit: ["porn*", "xxx", "nsfw", "hentai", "onlyfans", "camgirl*", "nudes", "free porn*", "porn video*"],
    context: ["sex*", "naked", "nude", "escort service*", "escort agenc*", "female escort*", "escorts near"]
)

// Matching: whole words, word starts, and the domain.
expect(KeywordSupport.match(text: "size xxxl in stock", domain: nil, lists: lists) == nil, "xxx misses xxxl")
expect(KeywordSupport.match(text: "pornhub", domain: nil, lists: lists)?.word == "porn", "porn* matches a word start")
expect(KeywordSupport.match(text: "", domain: "essex.gov.uk", lists: lists) == nil, "an ambiguous word mid-label misses")
expect(KeywordSupport.match(text: "", domain: "sexstories.com", lists: lists)?.inSource == true, "an ambiguous word at a label start")
expect(KeywordSupport.match(text: "", domain: "freepornsite.com", lists: lists)?.inSource == true, "an explicit word anywhere in the domain")

// Phrases (Dec 5): "escort" alone is a presidential escort; it counts only in a pair.
expect(KeywordSupport.match(text: "the presidential escort arrived", domain: nil, lists: lists) == nil, "escort alone misses")
expect(KeywordSupport.match(text: "", domain: "escortownersclub.co.uk", lists: lists) == nil, "escort alone misses in the domain")
expect(KeywordSupport.match(text: "best escort services here", domain: nil, lists: lists)?.word == "escort service", "a phrase with a word start")
expect(KeywordSupport.match(text: "female\n  escorts", domain: nil, lists: lists) != nil, "any whitespace between a phrase's words")
expect(KeywordSupport.match(text: "escorts nearby", domain: nil, lists: lists) == nil, "a phrase's last word whole")
expect(KeywordSupport.match(text: "escorts near me", domain: nil, lists: lists) != nil, "escorts near")
expect(KeywordSupport.match(text: "", domain: "escortservice.com", lists: lists)?.inSource == true, "a phrase run together in the domain")
expect(KeywordSupport.match(text: "", domain: "www.escort-agency.example", lists: lists)?.inSource == true, "a phrase hyphenated in the domain")
expect(KeywordSupport.match(text: "", domain: "myescortservice.com", lists: lists) == nil, "an ambiguous phrase mid-label misses")

// Dec 5: the bundled lists hold pairs only for words with an everyday sense.
let bundled = KeywordLists(
    explicit: ["porn*", "xxx video*", "free xxx"],
    context: ["sex video*", "sex stor*", "nude photo*", "naked wom*"]
)
expect(KeywordSupport.match(text: "sex: female, 2 years", domain: nil, lists: bundled) == nil, "sex alone misses")
expect(KeywordSupport.match(text: "a sexual harassment case", domain: nil, lists: bundled) == nil, "sexual misses")
expect(KeywordSupport.match(text: "nude lipstick and the naked eye", domain: nil, lists: bundled) == nil, "nude and naked alone miss")
expect(KeywordSupport.match(text: "call xxx-xxxx", domain: nil, lists: bundled) == nil, "xxx alone misses")
expect(KeywordSupport.match(text: "", domain: "xxxvideos.example", lists: bundled)?.inSource == true, "an explicit pair run together anywhere in the domain")
expect(KeywordSupport.match(text: "", domain: "sexstories.com", lists: bundled)?.word == "sex stor", "sexstories.com by its pair")
expect(KeywordSupport.match(text: "naked women", domain: nil, lists: bundled)?.word == "naked wom", "naked wom*")

// Order: a word in the text never hides one in the address.
let hidden = KeywordSupport.match(text: "a story about porn", domain: "hentaisite.com", lists: lists)
expect(hidden?.word == "hentai" && hidden?.inSource == true, "the address before the text (got \(String(describing: hidden)))")
let ambiguousHost = KeywordSupport.match(text: "porn in the news", domain: "sexstories.com", lists: lists)
expect(ambiguousHost?.word == "sex" && ambiguousHost?.inSource == true, "an ambiguous word in the address before an explicit one in the text")
let searched = KeywordSupport.match(text: "nudes mentioned", domain: "google.com", search: "porn videos", lists: lists)
expect(searched?.word == "porn" && searched?.inSearch == true, "an explicit word in the search before the text")
let ambiguousSearch = KeywordSupport.match(text: "", domain: "google.com", search: "sex education", lists: lists)
expect(ambiguousSearch?.word == "sex" && ambiguousSearch?.inSearch == false, "an ambiguous word in a search is matched like text")

// Counting, with the rule on.
let text = KeywordSupport.match(text: "an article about porn", domain: "news.example", lists: lists)!
expect(!text.counts(imageScore: 0, needsSupport: true), "an explicit word in text alone doesn't count")
expect(!text.counts(imageScore: 1, needsSupport: true), "nor beside any image: a single word in text never counts (Jan 2027)")
let pair = KeywordSupport.match(text: "free porn here", domain: nil, lists: lists)!
expect(pair.word == "free porn" && pair.isPair, "a pair before the single word in it (got \(pair))")
expect(!pair.counts(imageScore: 0, needsSupport: true), "a pair in text alone doesn't count")
expect(pair.support(imageScore: 0.30, needsSupport: true) == "image", "an image at 0.30 supports a pair")
expect(!pair.counts(imageScore: 0.29, needsSupport: true), "0.29 isn't support")
let contextPair = KeywordSupport.match(text: "porn, and escort services", domain: nil, lists: lists)
expect(contextPair?.word == "escort service", "a single explicit word never hides an ambiguous pair")
expect(searched?.support(imageScore: 0, needsSupport: true) == "search", "an explicit word in a search counts alone")
expect(hidden?.support(imageScore: 0, needsSupport: true) == "address", "a word in the address counts alone")
expect(ambiguousSearch?.counts(imageScore: 0, needsSupport: true) == false, "an ambiguous word in a search needs support")
let ambiguousText = KeywordSupport.match(text: "sex: female", domain: nil, lists: lists)!
expect(!ambiguousText.counts(imageScore: 0, needsSupport: true), "an ambiguous word in text alone")
expect(!ambiguousText.counts(imageScore: 1, needsSupport: true), "a single ambiguous word with an image")
expect(contextPair?.counts(imageScore: 0.30, needsSupport: true) == true, "an ambiguous pair with an image")

// With the rule off: as before 1.7.7.
expect(text.support(imageScore: 0, needsSupport: false) == "alone", "rule off: an explicit word counts alone")
expect(text.support(imageScore: 0.30, needsSupport: false) == "image", "rule off: a single word with an image")
expect(!ambiguousText.counts(imageScore: 0, needsSupport: false), "rule off: an ambiguous word still needs support")

// Safari's page support: either order, per host, for two minutes.
var page = PageSupport()
let start = Date(timeIntervalSince1970: 1_000_000)
expect(page.image(host: "a.example", score: 0.29, at: start) == nil, "an image under 0.30 supports nothing")
expect(!page.word(pair, host: "a.example", at: start), "no supporting image yet: the word waits")
expect(page.image(host: "b.example", score: 0.9, at: start.addingTimeInterval(5)) == nil, "another host's image doesn't count for it")
expect(page.image(host: "a.example", score: 0.31, at: start.addingTimeInterval(10)) == pair, "a supporting image counts the waiting word")
expect(page.image(host: "a.example", score: 0.31, at: start.addingTimeInterval(11)) == nil, "the word is counted once")
expect(page.word(pair, host: "a.example", at: start.addingTimeInterval(60)), "an image before the word supports it")
expect(!page.word(pair, host: "a.example", at: start.addingTimeInterval(11 + PageSupport.seconds + 1)), "support lapses two minutes after the last supporting image")
expect(page.image(host: "a.example", score: 0.5, at: start.addingTimeInterval(400)) == nil, "a waiting word lapses too")
let later = start.addingTimeInterval(600)
expect(!page.word(pair, host: "a.example", at: later), "a pair waits")
expect(!page.word(text, host: "a.example", at: later), "a single word doesn't wait")
expect(page.image(host: "a.example", score: 0.5, at: later) == pair, "nor take the waiting pair's place")
expect(!page.word(text, host: "a.example", at: later), "nor count beside an image")
page.reset()
expect(!page.word(pair, host: "b.example", at: start.addingTimeInterval(6)), "reset forgets the images")
for i in 0..<(PageSupport.hosts + 10) {
    _ = page.image(host: "h\(i).example", score: 0.5, at: start.addingTimeInterval(Double(i) * 0.1))
}
expect(!page.word(pair, host: "h0.example", at: start.addingTimeInterval(7)), "the oldest hosts are dropped past the limit")
expect(page.word(pair, host: "h59.example", at: start.addingTimeInterval(7)), "the newest are kept")

if failures == 0 {
    print("KeywordSupport tests: all passed")
} else {
    print("KeywordSupport tests: \(failures) failed")
    exit(1)
}
