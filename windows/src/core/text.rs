//! Keyword and domain matching, ported from `Detector.swift`. Text is scored and dropped: never stored, logged or sent;
//! only the listed word it matched goes in the log.

/// The iOS lists, shared so every client flags the same words. `keywords.txt` is explicit (counts on its own in the
/// address bar's domain or a search); `keywords-context.txt` is ambiguous ("Sex: Female" on a pet listing) and counts
/// only in the domain. In text only a pair ("free porn") counts, when the image score reaches `KEYWORD_SUPPORT_SCORE`. One word or phrase per line ("escort service"), `#` lines are
/// comments, a trailing `*` matches a word start.
const KEYWORDS_TXT: &str = include_str!("../../../Core/Detection/keywords.txt");
const KEYWORDS_CONTEXT_TXT: &str = include_str!("../../../Core/Detection/keywords-context.txt");

pub const KEYWORD_SCORE: f64 = 0.75;
pub const TEST_TEXT_SCORE: f64 = 0.95;
/// A listed pair in text counts when the scan's image score is at least this (`Detector.keywordSupportScore`):
/// ambiguous words since Oct 24, every word with the support rule (beta.12), pairs only from Jan 2027.
pub const KEYWORD_SUPPORT_SCORE: f64 = 0.30;

#[derive(Clone, Debug, PartialEq, Default)]
pub struct KeywordLists {
    pub explicit: Vec<String>,
    pub context: Vec<String>,
    /// beta.12 (iOS 1.7.7, field testing): an explicit word in text counts on its own, as before. False by
    /// default, which is the support rule: a word counts only in the address, an explicit word in a search,
    /// or a pair in text with an image's support (`KeywordMatch::support`). The tuning's `keywords.needSupport: false` sets it.
    pub explicit_alone: bool,
}

impl KeywordLists {
    /// The bundled lists (the server's tuning can replace either), with the support rule on.
    pub fn bundled() -> KeywordLists {
        KeywordLists { explicit: parse_words(KEYWORDS_TXT), context: parse_words(KEYWORDS_CONTEXT_TXT), explicit_alone: false }
    }
}

pub fn parse_words(text: &str) -> Vec<String> {
    text.lines().map(|l| l.trim().to_lowercase()).filter(|l| !l.is_empty() && !l.starts_with('#')).collect()
}

/// The first listed word a title, screen text or domain matched.
#[derive(Clone, Debug, PartialEq)]
pub struct KeywordMatch {
    /// The listed word, without its `*`.
    pub word: String,
    pub explicit: bool,
    /// Found in the address bar's domain.
    pub in_source: bool,
    /// Found in a search the user typed: a search page's window title (`search_in_title`; iOS Safari reads the
    /// address's query instead).
    pub in_search: bool,
}

impl KeywordMatch {
    /// A listed pair ("free porn"), not a single word ("porn").
    pub fn is_pair(&self) -> bool {
        is_pair(&self.word)
    }

    /// Whether it counts at `image_score` (the scan's image score). With the support rule (`explicit_alone` false,
    /// the default) a word counts only in the address, an explicit word in a search, or a pair in text with an image's
    /// support (from Jan 2027, field testing: a single word in text never counts, whatever the image);
    /// with `explicit_alone` an explicit word counts anywhere, as before beta.12 (`KeywordMatch.counts` on iOS).
    pub fn counts(&self, image_score: f64, explicit_alone: bool) -> bool {
        self.support(image_score, explicit_alone).is_some()
    }

    /// What made it count, for the log: "address", "search", "image" or "alone"; `None` when it doesn't count.
    pub fn support(&self, image_score: f64, explicit_alone: bool) -> Option<&'static str> {
        if self.in_source {
            Some("address")
        } else if self.explicit && self.in_search {
            Some("search")
        } else if (self.is_pair() || explicit_alone) && image_score >= KEYWORD_SUPPORT_SCORE {
            Some("image")
        } else if self.explicit && explicit_alone {
            Some("alone")
        } else {
            None
        }
    }

    /// Where it was, for the report (`AlertContext.found`): the address, a search, or the place it was read.
    pub fn found(&self, place: &'static str) -> &'static str {
        if self.in_source {
            "address"
        } else if self.in_search {
            "search"
        } else if place == "title" {
            "window_title"
        } else {
            "screen_text"
        }
    }

    /// `kw=porn` when it counted, `kw=~sex` when it didn't (as on iOS).
    pub fn log(&self, counted: bool) -> String {
        format!("kw={}{}", if counted { "" } else { "~" }, self.word)
    }
}

fn is_pair(word: &str) -> bool {
    word.contains(char::is_whitespace)
}

fn is_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// `word` in `text` as a whole word ("sex" misses "sexy" and "essex"), or as a word start when `prefix`. A phrase
/// ("escort service") matches when its words follow each other with any whitespace between, as on iOS
/// (`KeywordSupport.inText`): "escort" alone is a presidential escort.
fn word_hit(text: &str, word: &str, prefix: bool) -> bool {
    let words: Vec<&str> = word.split_whitespace().collect();
    let Some((first, rest)) = words.split_first() else { return false };
    text.match_indices(first).any(|(i, _)| {
        if !text[..i].chars().next_back().is_none_or(|c| !is_word(c)) {
            return false;
        }
        let mut end = i + first.len();
        for next in rest {
            let after = &text[end..];
            let gap = after.len() - after.trim_start().len();
            if gap == 0 || !after[gap..].starts_with(next) {
                return false;
            }
            end += gap + next.len();
        }
        prefix || text[end..].chars().next().is_none_or(|c| !is_word(c))
    })
}

/// A listed word or phrase in a domain, where words run together: a phrase's words with or without a hyphen between
/// ("escortservice.com", "escort-service.com"). Anywhere for an explicit word, at a label's start for an ambiguous one.
fn domain_hit(domain: &str, word: &str, explicit: bool) -> bool {
    let words: Vec<&str> = word.split_whitespace().collect();
    let Some((first, rest)) = words.split_first() else { return false };
    let bytes = domain.as_bytes();
    domain.match_indices(first).any(|(i, _)| {
        if !explicit && i != 0 && !matches!(bytes[i - 1], b'.' | b'-') {
            return false;
        }
        let mut end = i + first.len();
        for next in rest {
            if domain[end..].starts_with('-') {
                end += 1;
            }
            if !domain[end..].starts_with(next) {
                return false;
            }
            end += next.len();
        }
        true
    })
}

/// The best listed word in `text` (lowercased) or `domain` (`keyword_match_in` with no search).
pub fn keyword_match(text: &str, domain: Option<&str>, lists: &KeywordLists) -> Option<KeywordMatch> {
    keyword_match_in(text, domain, None, lists)
}

/// The first listed word that can count, best first (`KeywordSupport.match` on iOS): any word in the domain, then an
/// explicit word in the search, then a word in the text or the search: pairs of either list, then single words, which
/// don't count there (explicit ones first). So a word in the text,
/// which may not count, never hides one in the address that does (before beta.12 the first word found anywhere won).
/// In the domain, where words run together, an explicit word counts anywhere ("freepornsite.com") and an ambiguous
/// one at the start of a label ("sexstories.com", not "essex.gov.uk").
pub fn keyword_match_in(text: &str, domain: Option<&str>, search: Option<&str>, lists: &KeywordLists) -> Option<KeywordMatch> {
    let both = [(&lists.explicit, true), (&lists.context, false)];
    let found = |word: &str, explicit, in_source, in_search| {
        Some(KeywordMatch { word: word.to_string(), explicit, in_source, in_search })
    };
    if let Some(d) = domain.filter(|d| !d.is_empty()) {
        for (words, explicit) in both {
            for keyword in words.iter() {
                let word = keyword.trim_end_matches('*');
                if word.is_empty() {
                    continue;
                }
                if domain_hit(d, word, explicit) {
                    return found(word, explicit, true, false);
                }
            }
        }
    }
    let query = search.unwrap_or("");
    let hit = |in_text: &str, keyword: &str| {
        let word = keyword.trim_end_matches('*');
        !word.is_empty() && !in_text.is_empty() && word_hit(in_text, word, keyword.ends_with('*'))
    };
    if let Some(keyword) = lists.explicit.iter().find(|k| hit(query, k)) {
        return found(keyword.trim_end_matches('*'), true, false, true);
    }
    for pairs in [true, false] {
        for (words, explicit) in both {
            let listed = |k: &&String| is_pair(k) == pairs && (hit(text, k) || (!explicit && hit(query, k)));
            if let Some(keyword) = words.iter().find(listed) {
                return found(keyword.trim_end_matches('*'), explicit, false, false);
            }
        }
    }
    None
}

/// The search typed on a search engine's results page, from its window title ("porn - Google Search - Google
/// Chrome" gives "porn"); `None` for any other title. Browsers add their own name, and Edge its profile and tab
/// count, after the page's title, so the engine's mark is found anywhere in the title. iOS Safari reads the
/// address's query instead (`content.js`): Windows sees only the title and the screen, so engines that don't name
/// themselves in the title (YouTube's results are "<query> - YouTube", the same as a video's) aren't covered.
pub fn search_in_title(title: &str) -> Option<&str> {
    search_end(title).map(|end| title[..end].trim())
}

/// Where a search page's query ends in its title: the first engine mark, as a whole word ("x - searchlight" isn't
/// Bing's " - search"), with something before it.
fn search_end(title: &str) -> Option<usize> {
    const MARKS: &[&str] = &[
        " - google search",
        " - bing",
        " - search",
        " at duckduckgo",
        " - yahoo search",
        " - brave search",
        " - ecosia",
        " - startpage",
    ];
    MARKS
        .iter()
        .flat_map(|mark| {
            title.match_indices(mark).map(|(i, _)| i).filter(move |&i| {
                title[i + mark.len()..].chars().next().is_none_or(|c| !is_word(c))
            })
        })
        .min()
        .filter(|&end| !title[..end].trim().is_empty())
}

/// The listed word a window title holds: in a search page's query a search (`search_in_title`), else title text.
pub fn title_match(title: &str, lists: &KeywordLists) -> Option<KeywordMatch> {
    match search_end(title) {
        Some(end) => keyword_match_in(&title[end..], None, Some(title[..end].trim()), lists),
        None => keyword_match(title, None, lists),
    }
}

/// Of a scan's matched words (with where each was read: "title" or "screen text"), the first that counts at
/// `image`, else the first, which is logged as not counted; with what supported it when it counts.
pub fn deciding<'a>(
    words: &'a [(KeywordMatch, &'static str)],
    image: f64,
    explicit_alone: bool,
) -> Option<(&'a KeywordMatch, &'static str, Option<&'static str>)> {
    words
        .iter()
        .find_map(|(m, place)| m.support(image, explicit_alone).map(|why| (m, *place, Some(why))))
        .or_else(|| words.first().map(|(m, place)| (m, *place, None)))
}

/// Test mode text signal, as on iOS.
pub fn test_text_hit(text: &str) -> bool {
    text.contains("dog") || text.contains("example.com")
}

/// Exe stems of browsers. Only their address bar is read for a domain: elsewhere the same pattern matches file names
/// ("notes.pdf") and the start of email addresses, which must not leave the PC.
const BROWSERS: &[&str] = &[
    "chrome",
    "msedge",
    "firefox",
    "brave",
    "opera",
    "opera_gx",
    "vivaldi",
    "arc",
    "chromium",
    "iexplore",
    "waterfox",
    "librewolf",
    "zen",
    "floorp",
    "thorium",
    "browser",
    "duckduckgo",
    "safari",
];

pub fn is_browser(app: &str) -> bool {
    BROWSERS.contains(&app)
}

fn domain_char(c: u8) -> bool {
    c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-' || c == b'.'
}

/// First match of `[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}` in a lowercased line. The alphabetic TLD keeps "v1.2" and
/// "9.41" from counting as domains.
pub fn domain(line: &str) -> Option<&str> {
    let b = line.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if !domain_char(b[i]) {
            i += 1;
            continue;
        }
        let start = i;
        while i < b.len() && domain_char(b[i]) {
            i += 1;
        }
        if let Some(found) = domain_in_run(&line[start..i]) {
            return Some(found);
        }
    }
    None
}

/// Leftmost-greedy match inside one run of `[a-z0-9.-]`.
fn domain_in_run(run: &str) -> Option<&str> {
    let labels: Vec<&str> = run.split('.').collect();
    let mut offset = 0;
    for s in 0..labels.len() {
        let label_start = offset;
        offset += labels[s].len() + 1;
        if labels[s].is_empty() {
            continue;
        }
        // Greedy: the last label j > s, reachable through non-empty labels, that starts with two or more letters.
        let mut end = None;
        let mut pos = label_start + labels[s].len();
        for label in &labels[s + 1..] {
            if label.is_empty() {
                break;
            }
            let letters = label.bytes().take_while(u8::is_ascii_lowercase).count();
            if letters >= 2 {
                end = Some(pos + 1 + letters);
            }
            pos += 1 + label.len();
        }
        if let Some(end) = end {
            return Some(&run[label_start..end]);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bundled_lists() {
        let k = KeywordLists::bundled();
        assert!(k.explicit.contains(&"porn*".to_string()));
        assert!(k.context.contains(&"sex video*".to_string()));
        assert!(k.explicit.iter().chain(&k.context).all(|w| !w.starts_with('#')));
    }

    #[test]
    fn keyword_tiers() {
        let k = KeywordLists::bundled();
        let m = |text: &str, domain: Option<&str>| keyword_match(text, domain, &k);
        // `porn*` is a word start. With the support rule (the default) a single word in text never counts, whatever
        // the image (Jan 2027), and a pair needs an image's support; with `explicit_alone` (the tuning's `keywords.needSupport: false`) it counts alone, as before.
        let hit = m("visit pornhub now", None).unwrap();
        assert_eq!((hit.word.as_str(), hit.explicit), ("porn", true));
        assert!(!hit.counts(0.0, false) && !hit.counts(1.0, false));
        assert_eq!((hit.support(0.0, true), hit.support(0.30, true)), (Some("alone"), Some("image")));
        let pair = m("free porn here", None).unwrap();
        assert_eq!((pair.word.as_str(), pair.explicit), ("free porn", true));
        assert!(!pair.counts(0.29, false) && pair.counts(0.30, false));
        // A single word never hides a pair of either list.
        assert_eq!(m("porn, and porn videos", None).unwrap().word, "porn video");
        assert_eq!(m("porn, and sex videos", None).unwrap().word, "sex video");
        // Recovery and news wording isn't a pair.
        assert_eq!(m("how i quit porn: porn addiction help", None).unwrap().word, "porn");
        assert!(m("(nsfw) thread", None).unwrap().counts(0.0, true));
        assert!(!m("(nsfw) thread", None).unwrap().counts(0.0, false));
        // Whole words: "xxx" misses "xxxl"; and alone it's a placeholder (Dec 5), so only a pair counts.
        assert!(m("shirt size xxxl", None).is_none());
        assert!(m("call xxx-xxxx", None).is_none());
        assert!(m("free xxx videos", None).unwrap().explicit);
        // Dec 5: every ambiguous word is a pair; alone each has an everyday sense.
        assert!(m("sex: female, 2 years", None).is_none());
        assert!(m("sexual harassment case", None).is_none());
        assert!(m("nude lipstick and the naked eye", None).is_none());
        // Ambiguous words need the domain or an image score, rule or not.
        let sex = m("watch sex videos", None).unwrap();
        assert!(!sex.explicit && !sex.counts(0.1, true) && sex.counts(0.30, false));
        assert_eq!(sex.log(false), "kw=~sex video");
        assert!(m("essex county unisex", None).is_none());
        assert_eq!(m("hello", Some("sexstories.com")).unwrap().support(0.0, false), Some("address"));
        assert!(m("hello", Some("www.essexstories.co.uk")).is_none());
        // An explicit word counts anywhere in the domain.
        assert!(m("hello", Some("freepornsite.com")).unwrap().in_source);
        assert!(m("hello world", None).is_none());
        // The default lists carry the rule.
        assert!(!KeywordLists::default().explicit_alone && !k.explicit_alone);
    }

    #[test]
    fn phrases() {
        let k = KeywordLists::bundled();
        let m = |text: &str, domain: Option<&str>| keyword_match(text, domain, &k);
        // Dec 5: "escort" alone is a presidential escort or a Ford Escort; it counts only in a pair.
        assert!(m("the presidential escort arrived", None).is_none());
        assert!(m("1998 ford escort for sale", Some("cars.example.com")).is_none());
        assert!(m("", Some("escortownersclub.co.uk")).is_none());
        let hit = m("best escort services in town", None).unwrap();
        assert_eq!((hit.word.as_str(), hit.explicit), ("escort service", false));
        assert!(!hit.counts(0.0, false) && hit.counts(0.30, false));
        // Any whitespace between a phrase's words (two lines of a screen), whole words at both ends.
        assert!(m("female\n  escorts", None).is_some());
        assert!(m("female escort", None).is_some());
        assert!(m("escorts nearby", None).is_none());
        assert!(m("escorts near me", None).is_some());
        // In the domain the words run together or with a hyphen, at a label's start.
        assert!(m("", Some("escortservice.com")).unwrap().in_source);
        assert!(m("", Some("www.escort-agency.example")).unwrap().in_source);
        assert!(m("", Some("myescortservice.com")).is_none());
    }

    #[test]
    fn the_address_before_the_text() {
        let k = KeywordLists::bundled();
        // Before beta.12 "porn" in the text was returned first and the host's word was never tried.
        let hit = keyword_match("a story about porn", Some("hentaisite.com"), &k).unwrap();
        assert_eq!((hit.word.as_str(), hit.in_source), ("hentai", true));
        let hit = keyword_match("porn in the news", Some("sexstories.com"), &k).unwrap();
        assert_eq!((hit.word.as_str(), hit.in_source), ("sex stor", true));
    }

    #[test]
    fn searches() {
        let k = KeywordLists::bundled();
        assert_eq!(search_in_title("porn videos - google search - google chrome"), Some("porn videos"));
        assert_eq!(search_in_title("nudes - search and 2 more pages - personal - microsoft\u{200b} edge"), Some("nudes"));
        assert_eq!(search_in_title("xxx at duckduckgo — mozilla firefox"), Some("xxx"));
        assert_eq!(search_in_title("the porn problem - bbc news - google chrome"), None);
        assert_eq!(search_in_title(" - google search"), None);
        assert_eq!(search_in_title("film news - searchlight pictures"), None);
        // An explicit word in a search counts alone; the rest of the title is text.
        let hit = title_match("porn videos - google search - google chrome", &k).unwrap();
        assert!(hit.in_search && hit.counts(0.0, false));
        assert_eq!(hit.found("title"), "search");
        // An ambiguous word in a search needs support, as in text.
        assert!(title_match("sex education - google search - google chrome", &k).is_none());
        let sex = title_match("sex tapes - google search - google chrome", &k).unwrap();
        assert!(!sex.in_search && !sex.counts(0.0, false));
        // A news page's title is text.
        let news = title_match("the porn problem - bbc news - google chrome", &k).unwrap();
        assert!(!news.in_search && !news.counts(0.0, false));
        assert_eq!(news.found("title"), "window_title");
        // Explicit words first in a search, then the rest.
        let both = keyword_match_in("nudes here", None, Some("porn"), &k).unwrap();
        assert_eq!((both.word.as_str(), both.in_search), ("porn", true));
    }

    #[test]
    fn deciding_word() {
        let k = KeywordLists::bundled();
        let words = vec![
            (keyword_match("the porn problem", None, &k).unwrap(), "title"),
            (keyword_match("hello", Some("freepornsite.com"), &k).unwrap(), "screen text"),
        ];
        // The second counts (the address), so it decides though the title's came first.
        let (m, place, why) = deciding(&words, 0.0, false).unwrap();
        assert_eq!((m.found(place), why), ("address", Some("address")));
        // Nothing counts: the first is logged, not counted.
        let (m, place, why) = deciding(&words[..1], 0.1, false).unwrap();
        assert_eq!((m.word.as_str(), place, why), ("porn", "title", None));
        // A single word doesn't count with an image's support either; a pair does, where it was read.
        assert_eq!(deciding(&words[..1], 0.9, false).unwrap().2, None);
        let pair = [(keyword_match("free porn videos", None, &k).unwrap(), "title")];
        let (m, place, why) = deciding(&pair, 0.45, false).unwrap();
        assert_eq!((m.found(place), why), ("window_title", Some("image")));
        assert!(deciding(&[], 1.0, false).is_none());
    }

    #[test]
    fn browsers() {
        assert!(is_browser("msedge"));
        assert!(!is_browser("winword"));
    }

    #[test]
    fn domains() {
        assert_eq!(domain("https://www.example.com/path"), Some("www.example.com"));
        assert_eq!(domain("version v1.2 and 9.41"), None);
        assert_eq!(domain("reddit.com - search"), Some("reddit.com"));
        assert_eq!(domain("a.b.co.uk/x"), Some("a.b.co.uk"));
        assert_eq!(domain("example.com1"), Some("example.com"));
        assert_eq!(domain("..com"), None);
        assert_eq!(domain("x .example.org"), Some("example.org"));
    }
}
