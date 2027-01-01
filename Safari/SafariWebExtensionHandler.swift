import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os
import SafariServices

/// Native side of the Safari extension. background.js forwards each content
/// script message here and gets back `{ok: Bool, warn?: "urgent" | "test"}`;
/// `warn` makes content.js cover the page. Page text, images and
/// frames are scored and dropped; only label-only events leave the device.
/// The setup page's ping also gets `check`: "on", or "private-off".
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = SafariMessage(item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:])
        Task {
            let reply = await SafariChecker.shared.reply(message)
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: reply]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
    }
}

/// One message from content.js, cut to the limits at the trust boundary:
/// - `page` {host, title, description, text, part, search}: text at most 8,000
///   characters, on load and again with the text an endless page adds (title
///   and description empty then). content.js sends text only once it has
///   stayed on screen 3 s (1.7.6), so page text needs no hold here. `part` says which: "load" (the first read)
///   or "added"; logged so a flag can be traced to one or the other. From 1.7.7
///   a search the address holds (its query, at most 300 characters) comes at
///   once in a message of its own, `part` "search", with no text.
/// - `images` {host, urls}: at most 5 http(s) URLs (content.js sends 4 a tick,
///   every image that comes on screen, embedded frames included).
/// - `frame` {host, data, video}: a JPEG data URL of at most 2 MB, and the
///   page's id for the video it came from.
/// - `unreadable` {host, what}: a video whose frames the page can't read
///   (another site's, without permission), logged so the gap shows.
/// - `confirm` {host, urls, gone, videos}: the second look at what native held
///   (`SafariChecker.Hold`): held images still on screen (`urls`) and gone
///   (`gone`), and held videos with no next frame to take (`videos`).
/// - `ping` {incognito, allSites, privateTabs, check}: Safari is in front, maybe in a Private tab.
///   `check` is the page's origin on a `/safari-check`, else missing.
/// - `setup` {allSites, privateTabs}: the background script started, or a permission changed.
struct SafariMessage: Sendable {
    static let maxTextCharacters = 8_000
    static let maxImages = 5

    let type: String
    let host: String
    /// Host, title, description and body text, lowercased. Never logged or stored.
    let text: String
    let urls: [URL]
    /// `urls` as content.js sent them, so a hold names images the way the page does.
    let urlStrings: [String]
    /// `confirm`: held images no longer on screen.
    let gone: [URL]
    let frame: Data?
    /// `frame`: the page's id for its video; `confirm`: held videos with no next frame.
    let video: String
    let videos: [String]
    /// `unreadable`: what couldn't be read ("video").
    let what: String
    /// `page`: "load", "added" or "search", else "?".
    let part: String
    /// `page`: the search the address holds (1.7.7), lowercased; empty when none.
    /// Matched against the lists and dropped, as page text is: never logged or stored.
    let search: String
    /// `permissions.contains(<all_urls>)`; nil when the script couldn't tell.
    let allSites: Bool?
    /// The ping came from a Private tab.
    let incognito: Bool
    /// `extension.isAllowedIncognitoAccess()`: Allow in Private Browsing; nil when the script couldn't tell.
    let privateTabs: Bool?
    /// `ping` on a `/safari-check`: the page's origin; empty on any other page.
    let check: String

    init(_ raw: [String: Any]) {
        func string(_ key: String, _ limit: Int) -> String {
            String((raw[key] as? String ?? "").prefix(limit))
        }
        type = string("type", 16)
        let host = string("host", 253).lowercased()
        self.host = host
        text = [
            host,
            string("title", 300),
            string("description", 300),
            string("text", Self.maxTextCharacters)
        ].joined(separator: " ").lowercased()
        func links(_ key: String) -> [(String, URL)] {
            (raw[key] as? [String] ?? [])
                .prefix(Self.maxImages)
                .compactMap { string in URL(string: string).map { (string, $0) } }
                .filter { $0.1.scheme == "https" || $0.1.scheme == "http" }
        }
        let sent = links("urls")
        urls = sent.map(\.1)
        urlStrings = sent.map(\.0)
        gone = links("gone").map(\.1)
        video = string("video", 64)
        what = string("what", 16).filter { $0.isLetter }
        let part = string("part", 8)
        self.part = ["load", "added", "search"].contains(part) ? part : "?"
        search = string("search", 300).lowercased()
        videos = (raw["videos"] as? [String] ?? []).prefix(Self.maxImages).map { String($0.prefix(64)) }
        let dataURL = string("data", SafariChecker.maxFrameBytes * 4 / 3 + 64)
        frame = dataURL.hasPrefix("data:image/")
            ? dataURL.split(separator: ",", maxSplits: 1).last.flatMap { Data(base64Encoded: String($0)) }
            : nil
        allSites = raw["allSites"] as? Bool
        incognito = raw["incognito"] as? Bool ?? false
        privateTabs = raw["privateTabs"] as? Bool
        check = string("check", 300)
    }
}

/// One per extension process. Serializes the Detector (not thread-safe),
/// the classification limit (two a second) and the URL memory.
actor SafariChecker {
    static let shared = SafariChecker()
    /// An image download stops past this. Only a 512 px thumbnail is decoded,
    /// so a full-resolution photo costs little more than a small one; until
    /// Nov 3 the cap was 2 MB, and larger photos weren't checked at all.
    static let maxImageBytes = 16 * 1024 * 1024
    /// A video frame from content.js (512 px JPEG).
    static let maxFrameBytes = 2 * 1024 * 1024
    static let urlMemorySeconds: TimeInterval = 10 * 60
    static let urlMemoryCount = 500
    /// Two images a second at most: an endless feed sends every image that
    /// comes on screen (content.js, 4 per 2 s tick).
    static let classificationSpacing: TimeInterval = 0.5
    static let seenPingSeconds: TimeInterval = 60 * 60

    private var detector: Detector?
    /// Freepik's closer look (Settings → Developer → Safari), made on first use.
    private var stage2: SafariStage2?
    /// The head's state as last logged (`CaptureDefaults.headStatus`).
    private var loggedHeadStatus = ""
    private lazy var keywords = Detector.loadKeywords()
    /// SHA-256 of the image URL → when it was checked.
    private var checked: [String: Date] = [:]
    /// Sensitivity and test mode when `checked` was filled. The handler process
    /// outlives a settings change, so a change forgets what was checked.
    /// Compared as values: until Nov 2 they were compared JSON-encoded, and
    /// JSONEncoder's key order isn't stable, so `checked` was often wiped and
    /// the same images scored again seconds apart.
    private var checkedThresholds: Thresholds?
    private var checkedTestMode = false
    private var nextSlot = Date.distantPast
    /// Image URL key → the warning it raised, for images skipped as recently
    /// checked. Forgotten with `checked`.
    private var warned: [String: String] = [:]
    /// 1.7.7: image URL key → its explicit image score that counts, when it can
    /// support a listed word in its page's text (`PageSupport`), for images
    /// skipped as recently checked. Forgotten with `checked`.
    private var supported: [String: Double] = [:]
    /// A listed word in page text and the images that support it (1.7.7).
    private var pageSupport = PageSupport()
    /// The support rule's state when `checked` was filled.
    private var checkedNeedsSupport = CaptureDefaults.keywordsNeedSupport

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    private static var testMode: Bool {
        (CaptureDefaults.testUntil ?? .distantPast) > Date()
    }

    /// What native sends back to content.js.
    /// `hold` names what native held for a second look, for content.js to
    /// check again in a few seconds: {urls, videos}.
    func reply(_ message: SafariMessage) async -> [String: Any] {
        let outcome = await handle(message)
        var reply: [String: Any] = ["ok": outcome.ok]
        if let warning = outcome.warning {
            reply["warn"] = warning
        }
        if !outcome.heldURLs.isEmpty || !outcome.heldVideos.isEmpty {
            reply["hold"] = ["urls": outcome.heldURLs, "videos": outcome.heldVideos]
        }
        if let check = outcome.check {
            reply["check"] = check
        }
        return reply
    }

    struct Outcome {
        var ok = true
        var warning: String?
        var heldURLs: [String] = []
        var heldVideos: [String] = []
        var check: String?
    }

    /// `ok` is false when Safari monitoring is off or signed out (then nothing
    /// is checked), or the type is unknown. `warning` is set when something in
    /// the message scored urgent (it would email partners right away):
    /// "urgent", or "test" for a test-mode hit alone. Per page, not per
    /// episode, so every such page is covered. With the "needs two" rules, a
    /// flagged image or frame warns only once its second look agrees.
    func handle(_ message: SafariMessage) async -> Outcome {
        guard CaptureDefaults.safariMonitoringEnabled, Self.api() != nil else { return Outcome(ok: false) }
        var outcome = Outcome()
        var warning: String?
        forgetIfSettingsChanged()
        // Holds whose page never answered (closed, or Safari left) count alone,
        // whichever handler process held them.
        outbox += SafariReport.settleExpired(now: Date())
        switch message.type {
        case "setup":
            Self.recordSetup(message, at: Date())
        case "ping":
            Self.recordSetup(message, at: Date())
            outcome.check = Self.checkAnswer(message)
            await ping()
        case "page":
            warning = scorePage(message)
        case "images":
            // 1.7.10: images reported in the last `safariReportedImageDays` (ReportedImages).
            let reported = CaptureDefaults.safariReportedImages
            let reportedDays = CaptureDefaults.safariReportedImageDays
            for (url, sent) in zip(message.urls, message.urlStrings) {
                if isNew(url) {
                    if let entry = reported.reported(Self.key(url), now: Date(), days: reportedDays) {
                        // Its partners have it: not scored or reported again, and its warning shows again.
                        CaptureLog.line("safari-image-reported-before\(entry.warning.map { " warn=\($0)" } ?? "")")
                        if let found = entry.warning {
                            rememberWarning(found, forKey: Self.key(url))
                        }
                        warning = Self.stronger(warning, entry.warning)
                        continue
                    }
                    guard let data = await fetch(url), let scores = await classify(data, kind: "image", source: url.absoluteString) else { continue }
                    let judged = judge(scores, key: "u" + Self.key(url), url: url, host: message.host)
                    if let found = judged.warning {
                        rememberWarning(found, forKey: Self.key(url))
                    }
                    if judged.held {
                        outcome.heldURLs.append(sent)
                    }
                    warning = Self.stronger(warning, judged.warning)
                    if scores.support >= KeywordSupport.imageScore {
                        rememberSupport(scores.support, forKey: Self.key(url))
                    }
                    warning = Self.stronger(warning, supportWord(host: message.host, score: scores.support))
                } else {
                    // Checked in the last 10 minutes: warn again without re-scoring,
                    // so coming back to the page is covered too, and support its text again.
                    warning = Self.stronger(warning, warned[Self.key(url)])
                    if let support = supported[Self.key(url)] {
                        warning = Self.stronger(warning, supportWord(host: message.host, score: support))
                    }
                }
            }
        case "frame":
            if let data = message.frame, let scores = await classify(data, kind: "frame", source: message.host) {
                // Without an id (an older content.js), a frame can't get a second look.
                let key = message.video.isEmpty ? nil : "v" + message.host + " " + message.video
                let judged = judge(scores, key: key, url: nil, host: message.host)
                if judged.held {
                    outcome.heldVideos.append(message.video)
                }
                warning = Self.stronger(judged.warning, supportWord(host: message.host, score: scores.support))
            }
        case "unreadable":
            // Never the host or address: the log holds what was missed, not where.
            CaptureLog.line("safari-unreadable \(message.what)")
        case "confirm":
            // Held images still on screen agree with themselves (the same picture
            // scores the same); gone ones, and videos with no next frame, count alone.
            for url in message.urls {
                warning = Self.stronger(warning, settle(key: "u" + Self.key(url), second: .still))
            }
            for url in message.gone {
                _ = settle(key: "u" + Self.key(url), second: .gone)
            }
            for video in message.videos {
                _ = settle(key: "v" + message.host + " " + video, second: .gone)
            }
        default:
            return Outcome(ok: false)
        }
        await deliverPending()
        outcome.warning = warning
        return outcome
    }

    /// "urgent" outranks "test".
    private static func stronger(_ a: String?, _ b: String?) -> String? {
        a == "urgent" || b == "urgent" ? "urgent" : (a ?? b)
    }

    // MARK: - Activity

    /// What the app's Safari step shows (`SafariSetup`): the extension runs (seen), it saw a page (a ping), All
    /// Websites (allSites), and Private Browsing, as the extension says or a Private tab's own ping proves.
    static func recordSetup(_ message: SafariMessage, at now: Date) {
        CaptureDefaults.safariExtensionSeenAt = now
        if let allSites = message.allSites {
            CaptureDefaults.safariAllSitesGranted = allSites
        }
        if message.type == "ping" {
            CaptureDefaults.safariPageSeenAt = now
        }
        if message.incognito {
            CaptureDefaults.safariPrivateAllowed = true
        } else if let privateTabs = message.privateTabs {
            CaptureDefaults.safariPrivateAllowed = privateTabs
        }
    }

    /// What the signed-in server's setup page shows (`safari-check.ts` there), for that page alone: an answer tells
    /// a page that Sunshine is here.
    private static func checkAnswer(_ message: SafariMessage) -> String? {
        guard !message.check.isEmpty, let server = CaptureDefaults.serverConfig?.pagesURL,
              SafariSetup.isCheckPage(origin: message.check, server: server) else { return nil }
        func said(_ answer: Bool?) -> String { answer.map { $0 ? "1" : "0" } ?? "?" }
        CaptureLog.line("safari-check incognito=\(said(message.incognito)) private=\(said(message.privateTabs)) all-sites=\(said(message.allSites))")
        return CaptureDefaults.safariPrivateAllowed == false ? "private-off" : "on"
    }

    /// Marks Safari active, and sends `safari_seen_at` at most hourly.
    private func ping() async {
        let now = Date()
        CaptureDefaults.safariActiveUntil = now.addingTimeInterval(CaptureSampling.safariActiveSeconds)

        let previous = CaptureDefaults.safariSeenSentAt
        if let previous, now.timeIntervalSince(previous) < Self.seenPingSeconds { return }
        guard let api = Self.api() else { return }
        // Claimed before sending so a second tab's ping doesn't send too.
        CaptureDefaults.safariSeenSentAt = now
        do {
            try await api.sync(SyncBody(heartbeat: nil, events: [], safariSeenAt: now))
            CaptureLog.line("safari-seen-sent")
        } catch {
            CaptureDefaults.safariSeenSentAt = previous
            CaptureLog.line("safari-seen-failed \(error)")
        }
    }

    // MARK: - Scoring

    private var outbox: [OutgoingEvent] = []

    /// The app's keyword match over host, title, description and text, and the
    /// search the address holds. Its second look was content.js's: the text
    /// stayed on screen 3 s. 1.7.7 (field testing): with the support rule
    /// (`CaptureDefaults.keywordsNeedSupport`) a word counts only in the host,
    /// an explicit word in the search, or a pair with an image or video frame on the
    /// same host at the support score within two minutes, whichever came first
    /// (`PageSupport`; a word that waits is counted by `supportWord`). Without
    /// the rule, an explicit word counts anywhere and an ambiguous one only in
    /// the host, as before.
    private func scorePage(_ message: SafariMessage) -> String? {
        let needsSupport = CaptureDefaults.keywordsNeedSupport
        let match = KeywordSupport.match(text: message.text, domain: message.host, search: message.search, lists: keywords)
        var support = match?.support(imageScore: 0, needsSupport: needsSupport)
        if let match, support == nil, needsSupport, pageSupport.word(match, host: message.host, at: Date()) {
            support = "image"
        }
        let counts = support != nil
        let sexual = counts ? Detector.keywordScore : 0
        var test: Double?
        if Self.testMode {
            let hit = message.text.contains("dog") || message.text.contains("example.com")
            test = hit ? Detector.testTextScore : 0
        }
        let keyword = match.map { (counts ? "" : "~") + $0.word } ?? "0"
        var summary = "kw=\(keyword)"
        if let support {
            summary += " by=\(support)"
        }
        summary += " testtext=\((test ?? 0) > 0 ? 1 : 0) chars=\(message.text.count) part=\(message.part)"
            + " ks=\(needsSupport ? 1 : 0)"
        CaptureLog.line("safari-page-scored \(summary)")
        CaptureDefaults.noteScore(channel: "safari page", summary)
        // Without a counted word only a test-mode hit sends an event, and it says page text too.
        let context = match.flatMap { counts ? AlertContext.keyword($0, foundIn: "page_text") : nil }
            ?? AlertContext(trigger: "test", found: "page_text")
        return record(sexual: sexual, test: test, host: message.host, context: context)
    }

    /// An image or video frame on `host` whose explicit image score that counts
    /// is `score`: a listed word that waited on the host's text for an image's
    /// support (`PageSupport`) counts now, reported as found in the page text.
    private func supportWord(host: String, score: Double) -> String? {
        guard CaptureDefaults.keywordsNeedSupport,
              let match = pageSupport.image(host: host, score: score, at: Date()) else { return nil }
        CaptureLog.line("safari-page-supported kw=\(match.word) by=image score=\(DetectionSignals.format(score))")
        return record(
            sexual: Detector.keywordScore, test: nil, host: host, context: AlertContext.keyword(match, foundIn: "page_text")
        )
    }

    /// One image's scores, logged with where it came from (`kind=image|frame`);
    /// nil when it can't be decoded. `source`: the image's address or the video's host, sent
    /// only with Settings → Developer → Upload flagged captures (`FlaggedUpload`), never logged.
    private func classify(_ data: Data, kind: String, source: String) async -> Scores? {
        // Reserve the next free second before waiting, so concurrent messages queue up.
        let slot = max(Date(), nextSlot)
        nextSlot = slot.addingTimeInterval(Self.classificationSpacing)
        let wait = slot.timeIntervalSinceNow
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        guard let image = Self.downsample(data) else {
            // Not an image ImageIO decodes (SVG, or an error page served as 200).
            CaptureLog.line("safari-decode-failed bytes=\(data.count)")
            return nil
        }
        let detector = self.detector ?? Detector()
        self.detector = detector
        let started = Date()
        // Settings → Developer → Safari. The add-on's run also gives the Marqo
        // check, Safari's stage 2: with no closer look, lovoo's score alone
        // flagged about a fifth of neutral photos (Oct 25). Freepik's closer
        // look, on by default from 1.7.6, comes after the detector (`closerLook`).
        var options = Detector.Options()
        options.imageModels = CaptureDefaults.developerSafariTiles
        options.nsfwModel = CaptureDefaults.developerSafariNSFWModel
        options.sensitive = CaptureDefaults.developerSafariSensitive
        // Apple's check counts only when the explicit image score gives it some
        // support (eight false urgents on Oct 26–29); with the closer look on,
        // Freepik's score (below).
        options.sensitiveNeedsSupport = true
        options.soulairVision = CaptureDefaults.developerSoulairVisionSafari
        options.explicit = CaptureDefaults.developerSafariExplicit
        let result = detector.analyze(image, testMode: Self.testMode, options: options)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        // 1.6.8: the closer look's gate, the swimsuit label's support and the add-on's
        // own outputs read the whole image, so a tile alone doesn't send Freepik an
        // image, back the label or make the add-on's score.
        let gateWhole = CaptureDefaults.developerSafariCloserLookGateWhole
        let labelWhole = CaptureDefaults.developerSafariLabelSupportWhole
        let labelSupport = CaptureDefaults.safariLabelSupport(result.signals, whole: labelWhole)
        let addOnWhole = CaptureDefaults.developerSafariAddOnWhole
        let addOn = CaptureDefaults.safariAddOn(result.signals, whole: addOnWhole)
        // Swimwear on Medium and High, as on screen share, and the add-on through its own
        // cut-offs: each 0 or at least the level's concerning cut-off.
        let suggestive = max(
            CaptureDefaults.suggestiveScore(CaptureDefaults.swimsuitLabel(result.signals.swimwear, vision: labelSupport)),
            CaptureDefaults.visionScore(addOn)
        )
        // 1.7.6 (Nov 27, field testing): Freepik's "neutral" overrules them, and a flag
        // from either asks Freepik to look under the gate too (`NeutralOverrule`).
        let neutralRule = CaptureDefaults.developerSafariNeutralOverrules
        let neutralFrom = CaptureDefaults.developerSafariNeutralOverrulesFrom
        // The closer look, when it's on: what it makes of the explicit image score.
        let closer = CaptureDefaults.developerSafariCloserLook
            ? closerLook(at: image, result: result, gateWhole: gateWhole, asked: neutralRule && suggestive > 0)
            : nil
        if closer == nil {
            // Switched off while the handler lives: Freepik's memory goes too.
            stage2?.release()
        }
        // The signals as they count: the closer look's explicit score, and Apple's
        // check against it. With it off, the detector's own.
        var counted = result.signals
        var imageSexual = result.sexual
        if let closer {
            counted.image = closer.explicit
            counted.sensitive = Detector.sensitiveCounts && counted.sensitiveFound
                && (!options.sensitiveNeedsSupport || closer.explicit >= Detector.sensitiveSupportScore)
            // 1.7.6 (field testing: `sex*` read in an image counted on Marqo's 0.31 beside
            // Freepik's "neutral 1.00"): an ambiguous listed word takes its support from
            // the explicit score that counts, as Apple's check does and as screen share
            // does: Freepik's where it decided, nothing under the gate. Without the
            // model, the detector's own answer stands.
            if !closer.fallback {
                counted.keyword = counted.keywordCounts(imageScore: closer.explicit)
            }
            imageSexual = max(
                closer.explicit,
                counted.keyword ? Detector.keywordScore : 0,
                counted.sensitive ? Detector.sensitiveScore : 0
            )
        }
        // Without Freepik's verdict on this image the suggestive signals count as before.
        let overruled = neutralRule && suggestive > 0
            && NeutralOverrule.overrules(neutral: closer?.neutral, from: neutralFrom)
        var sexual = max(imageSexual, overruled ? 0 : suggestive)
        // Dec 21, 2026: the head on Freepik's features (`FreepikHead`), judging the picture's part of the score; a
        // listed word isn't its business. Logged always; with the veto on, a flag it would drop counts for nothing
        // and what's left is the word, if it counts without the picture's support.
        let headStatus = CaptureDefaults.headStatus(safari: true)
        if headStatus != loggedHeadStatus {
            loggedHeadStatus = headStatus
            CaptureLog.line("head safari \(headStatus)")
        }
        var head: FreepikHead.Verdict?
        var headDropped: Double?
        if let look = closer?.look, let rungs = look.rungs, let rule = CaptureDefaults.headRule(safari: true) {
            let picture = max(
                counted.image, counted.sensitive ? Detector.sensitiveScore : 0, overruled ? 0 : suggestive
            )
            let cuts = CaptureDefaults.effectiveThresholds
            let verdict = rule.judge(
                rungs, score: picture, marqo: result.signals.marqo ?? 0, digest: cuts.digest, urgent: cuts.urgent
            )
            head = verdict
            if verdict.outcome == .drop, CaptureDefaults.headVeto(safari: true) {
                headDropped = picture
                counted.image = 0
                counted.sensitive = false
                counted.keyword = counted.keywordCounts(imageScore: 0)
                sexual = counted.keyword ? Detector.keywordScore : 0
            }
        }
        // This handler's memory, and what iOS still allows it before ending it, so
        // the add-on's and the closer look's cost here can be read in Diagnostics without a Mac.
        let available = SafariStage2.availableMB()
        // The detector's own signals, but `kw=` as the word counted.
        var logged = result.signals
        logged.keyword = counted.keyword
        var summary = "sexual=\(DetectionSignals.format(sexual))"
            + " test=\(result.test.map(DetectionSignals.format) ?? "-")"
            + " \(logged.logDescription)"
        if let closer {
            summary += " " + closer.log
        }
        if overruled {
            summary += " overruled=\(DetectionSignals.format(suggestive))"
        }
        if let head {
            summary += head.logDescription
        }
        if let headDropped {
            summary += " dropped=\(DetectionSignals.format(headDropped))"
        }
        summary += " \(image.width)x\(image.height) ms=\(elapsed)"
            + " mem=\(Int(ProcessStats.sample().footprintMB))MB avail=\(available)MB"
            + " cfg=tiles:\(options.imageModels ? 1 : 0),lovoo:\(options.nsfwModel ? 1 : 0),sca:\(options.sensitive ? 1 : 0)"
            + ",sv:\(options.soulairVision ? 1 : 0),mq:\(options.explicit.rawValue),s2:\(closer == nil ? 0 : 1)"
        summary += ",gw:\(gateWhole ? 1 : 0),lw:\(labelWhole ? 1 : 0),aw:\(addOnWhole ? 1 : 0)"
            + ",ub:\(CaptureDefaults.developerSafariUrgentNeedsBoth ? 1 : 0)"
            + ",nv:\(CaptureDefaults.neutralRuleState(on: neutralRule, from: neutralFrom))"
            + ",ks:\(CaptureDefaults.keywordsNeedSupport ? 1 : 0) kind=\(kind)"
        CaptureLog.line("safari-scored \(summary)")
        CaptureDefaults.noteScore(channel: "safari", summary)
        let context = Self.deciding(
            counted, labelSupport: labelSupport, addOn: addOn, options: options, kind: kind,
            twoModels: closer?.decided == true, overruled: overruled || headDropped != nil
        )
        // Settings → Developer → Upload flagged captures (off by default; developer accounts only): the picture as
        // it was scored, before the second look, with its scores and where it came from. One the head dropped goes
        // too: otherwise a wrong drop would never be seen.
        let digest = CaptureDefaults.effectiveThresholds.digest
        let channel = "safari-" + kind
        if sexual.isFinite, max(sexual, headDropped ?? 0) >= digest, FlaggedUpload.claim(channel: channel) {
            var trigger = context?.trigger ?? "-"
            if let detail = context?.detail {
                trigger += "/" + detail
            }
            var meta: [String: FlaggedUploadValue] = [
                "raw": .number(sexual), "digest": .number(digest),
                "urgent": .number(CaptureDefaults.effectiveThresholds.urgent),
                "trigger": .string(trigger), "summary": .string(summary), "source": .string(String(source.prefix(2000))),
                "head": .string(headStatus),
            ]
            if let headDropped {
                meta["head_dropped"] = .number(headDropped)
            }
            meta.merge(FreepikLook.meta(marqo: result.signals.marqo, look: closer?.look, verdict: head)) { $1 }
            FlaggedUpload.send(image, channel: channel, meta: meta)
        }
        return Scores(sexual: sexual, test: result.test, context: context, support: counted.image)
    }

    /// What the closer look made of one image's explicit image score, and its log fields.
    struct CloserLook {
        /// The explicit image score that counts.
        let explicit: Double
        /// Freepik decided it (the image reached the gate).
        let decided: Bool
        /// The model is missing or failed, so `explicit` is the detector's own, capped.
        let fallback: Bool
        /// Freepik's P(neutral) whenever it looked, above the gate or under it; nil when it didn't.
        let neutral: Double?
        /// What it saw whenever it looked, with the head's numbers (`FreepikHead`).
        var look: FreepikLook?
        /// `s2=n/l/m/h s2score= s2ms=`, `s2=below-gate` (with `s2under=… s2underscore=…`
        /// and `s2asked=1` when it looked), `s2=missing` or `s2=failed`.
        let log: String
    }

    /// Freepik's closer look (Settings → Developer → Safari), on the whole
    /// image the detector saw, as Windows does: Marqo only chooses what gets
    /// one. The gate compares Marqo's whole-image score with `gateWhole` (the
    /// default since 1.6.8; the explicit image score when Marqo didn't run),
    /// else the explicit image score, its best crop. From the gate, Freepik's
    /// P(medium) + P(high) is the explicit image score; below it, with the
    /// model there, the explicit image score counts for nothing, a tile's high
    /// score included (with `gateWhole`, by design). Without the model (not downloaded,
    /// failed to load, or the prediction failed) today's score counts, capped
    /// just under the level's urgent cut-off: a missing second opinion must
    /// never mean a missing report, and one model alone isn't urgent.
    ///
    /// 1.7.0 (Nov 16, field testing: a neutral skit reported twice by Freepik
    /// alone, Marqo 0.06–0.11 on the whole frame): the gate is 0.15 again, as
    /// on Windows. Between `safariCloserLookUnderGateFrom` and the gate Freepik
    /// still looks, but its verdict only goes in the log (`s2under=`). And with
    /// `developerSafariUrgentNeedsBoth`, Freepik at Urgent stops just under it
    /// unless Marqo's best square reaches the concerning cut-off (`s2urgent=capped`).
    ///
    /// 1.7.6 (Nov 27, field testing): the logged-only look under the gate needs
    /// `developerSafariCloserLookLogUnder` (off by default). `asked`: a suggestive
    /// flag asks Freepik to look under the gate whatever Marqo says, for its
    /// P(neutral) alone (`s2asked=1` when nothing else would have looked); like
    /// every verdict under the gate it never counts for the explicit score.
    private func closerLook(at image: CGImage, result: DetectionResult, gateWhole: Bool, asked: Bool) -> CloserLook {
        let stage2 = self.stage2 ?? SafariStage2()
        self.stage2 = stage2
        let thresholds = CaptureDefaults.effectiveThresholds
        let score = result.signals.image
        let capped = min(score, max(0, thresholds.urgent - 0.01))
        let gated = gateWhole ? (result.signals.marqoWhole ?? score) : score
        let units = CaptureDefaults.developerSafariCloserLookUnits
        let release = CaptureDefaults.developerSafariCloserLookRelease
        guard gated >= CaptureDefaults.developerSafariCloserLookGate else {
            guard stage2.usable else {
                return CloserLook(
                    explicit: capped, decided: false, fallback: true, neutral: nil, log: "s2=\(stage2.unusableReason)"
                )
            }
            var log = "s2=below-gate"
            var neutral: Double?
            var look: FreepikLook?
            let logUnder = CaptureDefaults.developerSafariCloserLookLogUnder
                && gated >= CaptureDefaults.safariCloserLookUnderGateFrom
            if logUnder || asked {
                // A look that comes back without a verdict says so (`s2under=failed`): no
                // verdict, so the suggestive signals count as before.
                if case .ran(let verdict) = stage2.look(at: image, units: units, release: release) {
                    let f = DetectionSignals.format
                    log += " s2under=n\(f(verdict.neutral))/l\(f(verdict.low))/m\(f(verdict.medium))/h\(f(verdict.high))"
                        + " s2underscore=\(f(verdict.explicit))"
                    neutral = verdict.neutral
                    look = Self.look(verdict)
                } else {
                    log += " s2under=failed"
                }
                if !logUnder {
                    log += " s2asked=1"
                }
            }
            return CloserLook(explicit: 0, decided: false, fallback: false, neutral: neutral, look: look, log: log)
        }
        let outcome = stage2.look(at: image, units: units, release: release)
        switch outcome {
        case .ran(let verdict):
            var explicit = verdict.explicit
            var log = verdict.logDescription
            if CaptureDefaults.developerSafariUrgentNeedsBoth, explicit >= thresholds.urgent,
               (result.signals.marqo ?? score) < thresholds.digest {
                explicit = min(explicit, max(thresholds.digest, thresholds.urgent - 0.01))
                log += " s2urgent=capped"
            }
            return CloserLook(
                explicit: explicit, decided: true, fallback: false, neutral: verdict.neutral, look: Self.look(verdict), log: log
            )
        case .missing:
            return CloserLook(explicit: capped, decided: false, fallback: true, neutral: nil, log: "s2=missing")
        case .failed:
            return CloserLook(explicit: capped, decided: false, fallback: true, neutral: nil, log: "s2=failed")
        }
    }

    private static func look(_ verdict: SafariStage2.Verdict) -> FreepikLook {
        FreepikLook(crop: nil, scale: [verdict.neutral, verdict.low, verdict.medium, verdict.high], rungs: verdict.rungs)
    }

    /// An image or frame's scores, and what decided the sexual one (for the reports).
    struct Scores {
        let sexual: Double
        let test: Double?
        let context: AlertContext?
        /// The explicit image score that counts (Freepik's where it decided, none
        /// under the gate, the detector's own without the closer look or the model):
        /// what supports a listed word in the page's text (1.7.7, `PageSupport`).
        var support: Double = 0
    }

    /// What decided an image's score: each part of it (as `classify` combines
    /// them), labelled, and the highest wins.
    /// `labelSupport`: the add-on's outputs the swimsuit label took its support
    /// from (`CaptureDefaults.safariLabelSupport`), as `classify` scored it.
    /// `addOn`: the add-on's outputs that counted (`CaptureDefaults.safariAddOn`),
    /// as `classify` scored them.
    /// `twoModels`: Freepik's closer look decided the explicit score of an
    /// image the explicit image score sent it.
    /// `overruled`: Freepik's neutral overruled the swimsuit label and the add-on (1.7.6).
    private static func deciding(
        _ signals: DetectionSignals, labelSupport: [Double]?, addOn: [Double]?, options: Detector.Options, kind: String,
        twoModels: Bool, overruled: Bool
    ) -> AlertContext? {
        let found = kind == "frame" ? "video" : "image"
        let both = twoModels
            || ((options.explicit == .both || options.explicit == .strict) && options.nsfwModel && signals.marqo != nil)
        let swimwear = AlertContext(trigger: "suggestive", detail: "swimwear", found: found)
        var parts: [(score: Double, context: AlertContext)] = [
            (signals.image, AlertContext(trigger: "explicit", found: found, agreement: both ? "two_models" : "one_model")),
            (overruled ? 0 : CaptureDefaults.suggestiveScore(CaptureDefaults.swimsuitLabel(signals.swimwear, vision: labelSupport)), swimwear),
        ]
        if signals.keyword, let match = signals.keywordMatch {
            parts.append((Detector.keywordScore, AlertContext.keyword(match, foundIn: found)))
        }
        if signals.sensitive {
            parts.append((Detector.sensitiveScore, AlertContext(trigger: "nudity_check", found: found)))
        }
        // Two calls on purpose, not `vision(overruled ? nil : addOn)`: from that one line the
        // Swift 6.4 optimiser (Xcode 27's) makes code that fails its own verification in
        // `classify`, which this is inlined into. Found Nov 27 after 1.7.6's first archive failed
        // compiling this target (scripts/linux-typecheck/README.md). `vision(nil)` is (0, nil).
        let vision = overruled ? CaptureDefaults.vision(nil) : CaptureDefaults.vision(addOn)
        parts.append((vision.score, AlertContext(trigger: "suggestive", detail: vision.kind, found: found)))
        return AlertContext.deciding(parts)
    }

    // MARK: - A report needs two looks

    /// What an image or frame's scores report. A flagged score with either
    /// "needs two" rule on is held for its second look (`SafariReport.Hold`),
    /// unless it is the second look: the next frame of a video already held,
    /// from `SafariReport.holdLookSeconds` after the hold (one sooner is logged
    /// `safari-early-frame` and doesn't settle it).
    /// Test mode's score is never held. `key` nil (no id to look again by)
    /// reports as scored.
    private func judge(
        _ scores: Scores, key: String?, url: URL?, host: String
    ) -> (warning: String?, held: Bool) {
        let thresholds = CaptureDefaults.effectiveThresholds
        let rules = CaptureDefaults.developerSafariUrgentNeedsTwo || CaptureDefaults.developerSafariReviewNeedsTwo
        guard let key else {
            return (record(sexual: scores.sexual, test: scores.test, host: host, context: scores.context), false)
        }
        if let hold = SafariReport.held(key) {
            let test = record(sexual: nil, test: scores.test, host: host, context: scores.context)
            let now = Date()
            // Too soon to be the second look: the hold waits for content.js's frame `holdLookSeconds` after it.
            guard SafariReport.isSecondLook(hold, now: now) else {
                let after = String(format: "%.1f", now.timeIntervalSince(hold.at))
                CaptureLog.line("safari-early-frame raw=\(DetectionSignals.format(scores.sexual)) after=\(after)s")
                return (test, false)
            }
            return (Self.stronger(settle(key: key, second: .score(scores.sexual)), test), false)
        }
        guard rules, scores.sexual.isFinite, scores.sexual >= thresholds.digest else {
            let warning = record(sexual: scores.sexual, test: scores.test, host: host, context: scores.context)
            if let url, scores.sexual.isFinite, scores.sexual >= thresholds.digest {
                markReported(Self.key(url), warning: warning)
            }
            return (warning, false)
        }
        SafariReport.hold(
            SafariReport.Hold(
                score: scores.sexual, host: host, at: Date(), urlKey: url.map(Self.key), context: scores.context
            ),
            key: key
        )
        CaptureLog.line("safari-hold raw=\(DetectionSignals.format(scores.sexual)) \(url == nil ? "frame" : "image")")
        return (record(sexual: nil, test: scores.test, host: host, context: scores.context), true)
    }

    /// Reports a held score once its second look is in (`SafariReport.settle`).
    /// An image gone by then and not reported is forgotten here, as content.js
    /// forgets it, so if it comes back on screen it's scored and looked at
    /// again (1.7.6: gone isn't reported at all, so it mustn't stay "checked"
    /// for 10 minutes). One that was reported all the same (its level's "needs
    /// two" switch is off) stays checked, as any reported image.
    private func settle(key: String, second: SafariReport.SecondLook) -> String? {
        guard let hold = SafariReport.take(key) else { return nil }
        let settled = SafariReport.settle(hold, second: second)
        if case .gone = second, !settled.reported, let urlKey = hold.urlKey {
            checked.removeValue(forKey: urlKey)
        }
        outbox += settled.events
        if let urlKey = hold.urlKey, let warning = settled.warning {
            rememberWarning(warning, forKey: urlKey)
        }
        if settled.reported, let urlKey = hold.urlKey {
            markReported(urlKey, warning: settled.warning)
        }
        return settled.warning
    }

    /// 1.7.10: an image reported here isn't reported again for
    /// `safariReportedImageDays` (`ReportedImages`; field testing).
    private func markReported(_ urlKey: String, warning: String?) {
        let days = CaptureDefaults.safariReportedImageDays
        guard days > 0 else { return }
        var images = CaptureDefaults.safariReportedImages
        // Only "urgent" is shown again ("test" is test mode's); an `if`, not `?:` in the
        // argument list (scripts/linux-typecheck/README.md, "Why an optimised build").
        var kept: String?
        if warning == "urgent" {
            kept = warning
        }
        images.add(urlKey, warning: kept, now: Date(), days: days)
        CaptureDefaults.safariReportedImages = images
    }

    /// `SafariReport.record`, its events queued for delivery.
    private func record(sexual: Double?, test: Double?, host: String, context: AlertContext?) -> String? {
        let (warning, events) = SafariReport.record(sexual: sexual, test: test, host: host, context: context)
        outbox += events
        return warning
    }

    // MARK: - Delivery

    /// `POST /v1/sync` with no heartbeat. On failure the events go to the
    /// App Group queue, which the app sends on its next flush.
    private func deliverPending() async {
        guard !outbox.isEmpty else { return }
        let events = outbox
        outbox = []
        AlertNotice.post(for: events)
        for event in events {
            CaptureLog.line("safari-event category=\(event.category) tier=\(event.tier)")
        }
        guard let api = Self.api() else {
            CaptureLog.line("safari-event-dropped signed-out")
            return
        }
        do {
            try await api.sync(SyncBody(heartbeat: nil, events: events))
            CaptureLog.line("safari-sync-ok events=\(events.count)")
        } catch APIError.http(400, _) {
            CaptureLog.line("safari-sync-dropped-invalid count=\(events.count)")
        } catch {
            SharedEventQueue.append(events)
            CaptureLog.line("safari-sync-queued \(error)")
        }
    }

    /// The app's server and the shared Keychain token. No sign-out on 401: the app handles that.
    private static func api() -> SunshineAPI? {
        guard let config = CaptureDefaults.serverConfig, Keychain.token() != nil else { return nil }
        return SunshineAPI(baseURL: config.baseURL, token: { Keychain.token() })
    }

    // MARK: - Images

    /// Skips URLs checked in the last 10 minutes. Only hashes are kept.
    private func isNew(_ url: URL) -> Bool {
        let key = Self.key(url)
        let now = Date()
        if let at = checked[key], now.timeIntervalSince(at) < Self.urlMemorySeconds {
            return false
        }
        checked[key] = now
        // ponytail: O(n) eviction of the oldest entry; n is capped at 500.
        if checked.count > Self.urlMemoryCount,
           let oldest = checked.min(by: { $0.value < $1.value })?.key {
            checked.removeValue(forKey: oldest)
        }
        return true
    }

    /// A change of sensitivity, test mode or the keyword support rule forgets
    /// what was checked, the warnings and support it gave, and the words waiting.
    private func forgetIfSettingsChanged() {
        let thresholds = CaptureDefaults.thresholds
        let needsSupport = CaptureDefaults.keywordsNeedSupport
        guard thresholds != checkedThresholds || Self.testMode != checkedTestMode || needsSupport != checkedNeedsSupport
        else { return }
        checked.removeAll()
        warned.removeAll()
        supported.removeAll()
        pageSupport.reset()
        checkedThresholds = thresholds
        checkedTestMode = Self.testMode
        checkedNeedsSupport = needsSupport
    }

    private static func key(_ url: URL) -> String {
        Data(SHA256.hash(data: Data(url.absoluteString.utf8))).base64EncodedString()
    }

    private func rememberSupport(_ score: Double, forKey key: String) {
        if supported.count >= Self.urlMemoryCount {
            supported.removeAll()
        }
        supported[key] = score
    }

    private func rememberWarning(_ warning: String, forKey key: String) {
        if warned.count >= Self.urlMemoryCount {
            warned.removeAll()
        }
        warned[key] = warning
    }

    /// Ephemeral, no cookies, 20 s, stops past `maxImageBytes`. A failure is
    /// logged with its reason (`safari-fetch-failed reason=status-403`,
    /// `too-large`, `timeout`, `network`), never the URL, so what Safari can't
    /// check shows: an image behind a login answers 401, 403 or 404 without
    /// the user's cookies.
    private func fetch(_ url: URL) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                CaptureLog.line("safari-fetch-failed reason=status-\(code)")
                return nil
            }
            guard response.expectedContentLength <= Int64(Self.maxImageBytes) else {
                CaptureLog.line("safari-fetch-failed reason=too-large bytes=\(response.expectedContentLength)")
                return nil
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(Int(response.expectedContentLength))
            }
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxImageBytes {
                    CaptureLog.line("safari-fetch-failed reason=too-large bytes=\(data.count)+")
                    return nil
                }
            }
            return data
        } catch let error as URLError where error.code == .timedOut {
            CaptureLog.line("safari-fetch-failed reason=timeout")
            return nil
        } catch {
            CaptureLog.line("safari-fetch-failed reason=network")
            return nil
        }
    }

    /// Decodes at most 512 px on the long edge, without decoding the full image.
    static func downsample(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
