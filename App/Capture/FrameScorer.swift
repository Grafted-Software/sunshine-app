import CoreGraphics
import Foundation

/// Screen share's scoring, shared by the iOS app (`ScreenCaptureManager`) and Sunshine for Mac
/// (`mac/Sources/Capture/ScreenCaptureManager.swift`), so both decide alike (CLAUDE.md, parity): stage 1
/// (`Detector`), stage 2 and its rules, Freepik's neutral rule, "a report needs two captures", episodes, events
/// and the content warning, and the `frame-scored` / `flagged` / `stats` log lines. Moved here unchanged from
/// the iOS manager on Dec 7, 2026; the owner keeps the stream, the frame gate and the lifecycle.
///
/// The owner hands it one frame at a time (`submit`) and hears back on `onHeld` (a capture is held: analyse the
/// next one even on a still screen) and `onFinished` (the next frame may come). Everything else runs on its own
/// serial `detectionQueue`. Screenshots are never written or sent.
final class FrameScorer {
    /// Receives flagged events on the main queue. Set by the sync layer.
    weak var eventSink: EventSink?
    /// On `detectionQueue`: a capture of this display, taken at this time, was held for a second
    /// look (the owner looks again `CaptureSampling.recheckAfterHoldSeconds` after it).
    var onHeld: ((_ display: UInt32, _ takenAt: Date) -> Void)?
    /// On `detectionQueue`: the frame is done.
    var onFinished: (() -> Void)?
    /// Serious thermal state or Low Power Mode (the owner decides): stage 2 gets one crop. Read on `detectionQueue`.
    var backoff = false
    /// Sunshine Shield (the Mac; nil on iOS, which can't draw over other apps). Called on `detectionQueue`.
    weak var shield: ShieldHooks?

    let detectionQueue = DispatchQueue(
        label: CaptureIDs.detectionQueueLabel,
        qos: .utility
    )
    /// Loads the stage 2 model so detection never waits on it: the first
    /// load of a new model version took 29 s on an iPad, later ones 0.1 s.
    private let stage2LoadQueue = DispatchQueue(
        label: CaptureIDs.stage2LoadQueueLabel,
        qos: .utility
    )

    private var detector: Detector?
    private var episodes = EpisodeTracker()
    private var stage2: Stage2Classifier?
    /// `Stage2Classifier.configurationKey` when `stage2` was made: a model that
    /// finishes downloading mid-session, or a compute-unit change, loads anew.
    private var stage2Key: String?
    /// True while `stage2LoadQueue` is making a classifier.
    private var stage2Loading = false
    /// Bumped by `releaseModels`, so a load that lands after it is dropped.
    private var stage2Generation = 0
    /// Start times of stage 2 runs in the last minute ("flags" mode budget).
    private var stage2Runs: [Date] = []
    /// The last stage 2 verdict, carried over frames the cap keeps it from seeing.
    private var lastStage2: (score: Double, at: Date)?
    /// The stage 2 suggestive class (Freepik low, MobileNet sexy) from this
    /// frame's run; nil when stage 2 didn't run on it.
    private var stage2Suggestive: Double?
    /// Freepik's P(neutral) on each crop stage 2 classified this frame (nil: the
    /// whole frame), for `overrule`; nil when stage 2 gave no fresh verdict from
    /// Freepik on this frame (off, capped, carried, loading, failed, another model).
    /// Empty in "flags" mode on a frame under stage 2's gate with Freepik loaded:
    /// `overrule` may then look for P(neutral) alone.
    private var stage2Neutral: [(crop: CGRect?, neutral: Double)]?
    /// Every look Freepik took at this frame (stage 2's crops, and `overrule`'s), for the head's verdict.
    private var freepikLooks: [FreepikLook] = []
    /// The head's state as last logged (`CaptureDefaults.headStatus`).
    private var headStatus = ""
    /// "A report needs two captures": the last captures at Urgent and at review level
    /// (`CaptureConfirm`, as Windows' `core::confirm`), per display (Dec 7, 2026: the Mac scores
    /// every display in turn, and one display's clean capture mustn't drop another's hold).
    /// iOS has one display, 0.
    private var confirms: [UInt32: CaptureConfirm] = [:]
    /// The `stats` log line: one every `statsIntervalSeconds` of classified frames.
    private var statsSample: ProcessStats.Sample?
    private var statsFrames = 0
    private var statsMilliseconds = 0
    private var statsStage2Runs = 0
    private static let statsIntervalSeconds: TimeInterval = 60

    /// The soulair-vision add-on for the log: "1" on and downloaded, "0" off,
    /// "missing" on but not downloaded yet.
    static var soulairVisionState: String {
        guard CaptureDefaults.developerSoulairVision else { return "0" }
        return SoulairVisionModel.installedURL() == nil ? "missing" : "1"
    }

    /// Freepik's neutral rule for the log as it is in force (`nv=0.95`, 1.7.6): `nv=off` with
    /// the rule off, stage 2 off or another stage 2 model, where it can't apply (as on Windows).
    static var neutralRule: String {
        let inForce = CaptureDefaults.developerStage2NeutralOverrules
            && CaptureDefaults.developerStage2Mode != "off"
            && CaptureDefaults.developerStage2Model.id == Stage2Model.freepik.id
        // 1.7.9: and the floor stage 2's explicit part needs from Marqo (`emq=0.15`, or `off`).
        let floor = CaptureDefaults.stage2ExplicitMarqoFloor.map(DetectionSignals.format) ?? "off"
        return "nv=" + CaptureDefaults.neutralRuleState(on: inForce, from: CaptureDefaults.developerStage2NeutralOverrulesFrom)
            + " emq=" + floor
    }

    /// Screen share's stage 1 switches for the log: `lovoo=1 sca=1 mq=both`.
    static var stage1Switches: String {
        "lovoo=\(CaptureDefaults.developerNSFWModel ? 1 : 0) sca=\(CaptureDefaults.developerSensitive ? 1 : 0)"
            + " mq=\(CaptureDefaults.developerExplicit.rawValue)"
    }

    /// Settings → Developer: forgets running episodes so the next flagged
    /// frame sends an event. The Safari tracker is reset by the caller.
    func resetEpisodes() {
        detectionQueue.async { [weak self] in
            self?.episodes.reset()
            CaptureLog.line("episodes-reset screen")
        }
    }

    /// Runs on detectionQueue.
    /// `recheck`: a still screen scored again (`stillRecheckSeconds`), logged `still=1`.
    private func detect(_ image: CGImage, at date: Date, testMode: Bool, recheck: Bool = false, display: UInt32 = 0) {
        autoreleasepool {
            let detector: Detector
            if let existing = self.detector {
                detector = existing
            } else {
                detector = Detector()
                self.detector = detector
            }

            let started = Date()
            let mode = CaptureDefaults.developerStage2Mode
            let options = Detector.Options(
                fineGrid: CaptureDefaults.developerFineGrid,
                imageModels: mode != "freepik",
                pictures: CaptureDefaults.developerStage1Crops == "pictures",
                soulairVision: CaptureDefaults.developerSoulairVision,
                nsfwModel: CaptureDefaults.developerNSFWModel,
                sensitive: CaptureDefaults.developerSensitive,
                // 1.7.9: Apple's check needs support, as in Safari (recounted on stage 2's score below).
                sensitiveNeedsSupport: true,
                explicit: CaptureDefaults.developerExplicit,
                neuralEngineOnly: CaptureDefaults.developerStage1NeuralEngineOnly
            )
            let result = detector.analyze(image, testMode: testMode, options: options)
            var sexual = result.sexual
            let (stage2Note, stage2Ran, stage2Score) = runStage2(
                on: image, result: result, at: date, mode: mode,
                thresholds: CaptureDefaults.effectiveThresholds, sexual: &sexual
            )
            // An ambiguous keyword counted (or not) on stage 2's score when it decided.
            var signals = result.signals
            if let stage2Score {
                signals.keyword = signals.keywordCounts(imageScore: stage2Score)
                // 1.7.9: Apple's check against the score stage 2's rules left, as in Safari (`sca=~1` when it doesn't count).
                signals.sensitive = Detector.sensitiveCounts && signals.sensitiveFound && stage2Score >= Detector.sensitiveSupportScore
            }
            // Swimwear and scant clothing count on their own on Medium and High
            // (`Thresholds.suggestiveScore`); stage 2's score used to replace the
            // swimsuit label, which read 0.71 on a bikini that MobileNet called 0.12.
            // The swimsuit label only with the add-on's support (`CaptureDefaults.swimsuitLabel`).
            let label = CaptureDefaults.swimsuitLabel(signals.swimwear, vision: signals.soulairVision)
            // 1.7.6 (Nov 27, field testing): Freepik's "neutral" on the crop the label or the
            // add-on peaked on overrules that signal; without a fresh verdict both count as before.
            let rule = overrule(on: image, result: result, label: label, at: date, mode: mode)
            let countedLabel = rule.label ? 0 : label
            let addOn = rule.addOn ? nil : signals.soulairVision
            // Stage 2's own suggestive class: from 1.7.9 only with `developerStage2LowCounts`
            // (off by default), as in Safari, where it has only ever been logged (`s2=…/l…`).
            let stage2Low = CaptureDefaults.developerStage2LowCounts ? stage2Suggestive : nil
            let suggestive = max(countedLabel, stage2Low ?? 0)
            sexual = max(sexual, CaptureDefaults.suggestiveScore(suggestive))
            // The soulair-vision add-on beside them, through its own cut-offs, as
            // on Windows (on Medium and High; nil when it didn't run or was overruled).
            sexual = max(sexual, CaptureDefaults.visionScore(addOn))
            // What the rule took away, on the level's scale (`overruled=`).
            let overruled = max(
                rule.label ? CaptureDefaults.suggestiveScore(label) : 0,
                rule.addOn ? CaptureDefaults.visionScore(signals.soulairVision) : 0
            )
            var context = Self.deciding(
                signals: signals, options: options, stage2Score: stage2Score,
                label: countedLabel, addOn: addOn, suggestive: suggestive, stage2Suggestive: stage2Low
            )
            // Dec 21, 2026: the head on Freepik's features (`FreepikHead`), judging the picture's part of the score;
            // a listed word isn't its business. Logged always; with the veto on, a flag it would drop counts for
            // nothing and what's left is the word, if it counts without the picture's support.
            let picture = max(
                stage2Score ?? signals.image, signals.sensitive ? Detector.sensitiveScore : 0,
                CaptureDefaults.suggestiveScore(suggestive), CaptureDefaults.visionScore(addOn)
            )
            let head = judgeHead(result: result, label: countedLabel, addOn: addOn, picture: picture)
            var headNote = head.verdict?.logDescription ?? ""
            var headDropped: Double?
            if let verdict = head.verdict, verdict.outcome == .drop, CaptureDefaults.headVeto(safari: false) {
                headDropped = picture
                // "Flags" mode past its cap carries stage 2's last score: a dropped one carries nothing.
                if let lastStage2, lastStage2.at == date {
                    self.lastStage2 = (0, date)
                }
                headNote += " dropped=\(DetectionSignals.format(picture))"
                signals.keyword = signals.keywordCounts(imageScore: 0)
                signals.sensitive = false
                sexual = signals.keyword ? Detector.keywordScore : 0
                context = Self.deciding(
                    signals: signals, options: options, stage2Score: 0,
                    label: 0, addOn: nil, suggestive: 0, stage2Suggestive: nil
                )
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            // Scores and listed words only: no screen text, no source, no pixels.
            let summary = "sexual=\(DetectionSignals.format(sexual))"
                + " test=\(result.test.map(DetectionSignals.format) ?? "-")"
                + " \(signals.logDescription)\(stage2Note)\(rule.note)\(headNote) sug=\(DetectionSignals.format(suggestive))"
                + "\(overruled > 0 ? " overruled=\(DetectionSignals.format(overruled))" : "")"
                + "\(recheck ? " still=1" : "") ms=\(elapsed)"
            CaptureLog.line("frame-scored \(summary)")
            if headDropped != nil {
                CaptureLog.line("head-dropped screen\(headNote)")
            }
            CaptureDefaults.noteScore(channel: "screen", summary)
            noteStats(milliseconds: elapsed, stage2Ran: stage2Ran, at: date)
            let thresholds = CaptureDefaults.effectiveThresholds
            // A report needs two captures (`CaptureConfirm`; Settings → Developer, on by
            // default, as on Windows): Sunshine trains looking away, and every false flag
            // so far was one capture between clean ones. A flagged capture with no other
            // within about two sampling intervals isn't reported (urgent ones since 1.7.6
            // at any level), and the next capture, 2 s later, is analysed even if the
            // screen hasn't changed, so what stays on screen confirms itself. From 1.7.11
            // (field testing) it has to be the next capture: a clean one between drops the
            // hold. A held urgent capture followed by one at review level reports at review.
            let rawSexual = sexual
            let rules = CaptureConfirm.Rules(
                urgent: CaptureDefaults.developerUrgentNeedsTwo,
                review: CaptureDefaults.developerReviewNeedsTwo,
                next: CaptureDefaults.developerNextCaptureConfirms
            )
            let judged = confirms[display, default: CaptureConfirm()].judge(
                rawSexual, at: date, digest: thresholds.digest, urgent: thresholds.urgent,
                rules: rules, window: CaptureDefaults.sampleIntervalSeconds * 2.5 + 1
            )
            sexual = judged.score
            let urgentNote = judged.note
            // For the reports: 2 when another capture confirmed it, 1 when it stood alone.
            let looks = judged.looks
            if let held = judged.held {
                CaptureLog.line("\(held) raw=\(DetectionSignals.format(rawSexual)) \(thresholds.logDescription)")
                // The next capture is analysed even on a still screen (the owner clears its frame hash),
                // and comes sooner than the interval.
                onHeld?(display, date)
            }
            let window = CaptureDefaults.episodeWindowSeconds
            var events: [OutgoingEvent] = []
            let sexualEvent = episodes.observe(
                category: "sexual",
                score: sexual,
                source: result.source,
                at: date,
                thresholds: thresholds,
                windowSeconds: window
            )
            if let sexualEvent {
                events.append(sexualEvent.with(context, looks: looks))
            }
            if let tier = thresholds.tier(for: sexual) {
                // A flagged frame inside a running 120 s episode sends nothing new.
                CaptureLog.line(
                    "flagged tier=\(tier) score=\(DetectionSignals.format(sexual))"
                        + " \(thresholds.logDescription) event=\(sexualEvent == nil ? 0 : 1)\(urgentNote)"
                )
            }
            // Settings → Developer → Upload flagged captures (off by default; developer accounts only): this capture
            // and its scores, held or not, so a false alarm can be looked at later (`FlaggedUpload`). One the head
            // dropped goes too: otherwise a wrong drop would never be seen.
            if max(rawSexual, headDropped ?? 0) >= thresholds.digest, FlaggedUpload.claim(channel: "screen", at: date) {
                let trigger = (context?.trigger ?? "-") + (context?.detail.map { "/" + $0 } ?? "")
                var meta: [String: FlaggedUploadValue] = [
                    "raw": .number(rawSexual), "score": .number(sexual), "digest": .number(thresholds.digest),
                    "urgent": .number(thresholds.urgent), "held": .bool(judged.held != nil),
                    "event": .bool(sexualEvent != nil), "still": .bool(recheck), "display": .number(Double(display)),
                    "trigger": .string(trigger), "summary": .string(summary),
                    "switches": .string("\(Self.stage1Switches) \(Self.neutralRule) sv=\(Self.soulairVisionState)"),
                    "head": .string(headStatus),
                ]
                if let headDropped {
                    meta["head_dropped"] = .number(headDropped)
                }
                meta.merge(FreepikLook.meta(marqo: signals.marqo, look: head.look, verdict: head.verdict)) { $1 }
                FlaggedUpload.send(image, channel: "screen", meta: meta)
            }
            if testMode, let score = result.test, let event = episodes.observe(
                category: "test",
                score: score,
                source: result.source,
                at: date,
                thresholds: thresholds,
                windowSeconds: window
            ) {
                events.append(event.with(AlertContext(trigger: "test", found: "screen"), looks: nil))
            }

            // Sunshine Shield (Mac): told every scored capture before the two-captures rule, so it can go up on the
            // first sight of a picture at urgent and tell when the content has passed. Keywords alone never raise it
            // (as Windows): a raw score that is just a counted keyword's is words. While it's up, what's seen goes
            // out at digest level with the Shield note, and the warning and notice stay down (the cover says it all).
            let wordsOnly = signals.keyword && rawSexual <= Detector.keywordScore
            let shielded = shield?.scored(
                ShieldSight(
                    urgent: rawSexual >= thresholds.urgent && !wordsOnly,
                    testUrgent: testMode && (result.test ?? 0) >= thresholds.urgent,
                    flagged: rawSexual >= thresholds.digest || (testMode && (result.test ?? 0) >= thresholds.urgent),
                    changed: !recheck,
                    display: display
                )
            ) ?? false
            if shielded, let shield {
                events = events.map { shield.mark($0) }
            }

            if !events.isEmpty {
                let pending = events
                if !shielded { AlertNotice.post(for: pending) }
                DispatchQueue.main.async { [weak self] in
                    for event in pending {
                        CaptureLog.line(
                            "event-enqueued category=\(event.category) tier=\(event.tier) score=\(String(format: "%.2f", event.score))"
                        )
                        self?.eventSink?.enqueue(event)
                    }
                }
            }

            // The warning on this device goes up on every urgent capture (after
            // the two-captures check), not once per episode: it's there to deter,
            // so content that stays on screen keeps raising it. The episode window
            // only groups what partners are sent. Real content outranks a test hit.
            let urgentSexual = thresholds.tier(for: sexual) == "urgent"
            let urgentTest = testMode && (result.test ?? 0) >= thresholds.urgent
            if (urgentSexual || urgentTest) && !shielded {
                let test = !urgentSexual
                DispatchQueue.main.async {
                    ContentWarning.post(test: test)
                }
            }
        }

        onFinished?()
    }

    /// The head's verdict on this frame (`FreepikHead`), and the look it judged: of the crops Freepik looked at, the one
    /// the head finds most explicit, so one crop it agrees with keeps the flag. No verdict, which never drops anything,
    /// without a rule at this level, when a look came without the head's numbers, or when the swimsuit label or the
    /// add-on counts from a crop Freepik didn't look at. `picture`: the score without listed words.
    private func judgeHead(result: DetectionResult, label: Double, addOn: [Double]?, picture: Double)
        -> (look: FreepikLook?, verdict: FreepikHead.Verdict?) {
        let status = CaptureDefaults.headStatus(safari: false)
        if status != headStatus {
            headStatus = status
            CaptureLog.line("head screen \(status)")
        }
        guard let first = freepikLooks.first else { return (nil, nil) }
        guard let rule = CaptureDefaults.headRule(safari: false) else { return (first, nil) }
        var peaks: [Int?] = []
        if CaptureDefaults.suggestiveScore(label) > 0 {
            peaks.append(NeutralOverrule.peak(result.crops.map(\.swimwear)))
        }
        if CaptureDefaults.visionScore(addOn) > 0 {
            peaks.append(NeutralOverrule.peak(result.crops.map { CaptureDefaults.visionScore($0.soulairVision) }))
        }
        for peak in peaks {
            guard let peak else { return (first, nil) }
            let crop = result.crops[peak].rect
            guard freepikLooks.contains(where: { $0.crop == crop }) else { return (first, nil) }
        }
        var best: (look: FreepikLook, rungs: [Double])?
        for look in freepikLooks {
            guard let rungs = look.rungs else { return (first, nil) }
            if let current = best, rule.sum(current.rungs) >= rule.sum(rungs) { continue }
            best = (look: look, rungs: rungs)
        }
        guard let best else { return (first, nil) }
        let cuts = CaptureDefaults.effectiveThresholds
        let verdict = rule.judge(
            best.rungs, score: picture, marqo: result.signals.marqo ?? 0, digest: cuts.digest, urgent: cuts.urgent
        )
        return (best.look, verdict)
    }

    /// Settings → Developer → Head under Marqo's floor (off by default): what Freepik and the head would say about a
    /// capture stage 2 skipped because Marqo stayed under its floor. It answers whether a lower floor with the head
    /// would catch more without more false alarms. A `head-floor` log line, and an upload (channel `screen-floor`) of
    /// what would be reported; the capture's own score is untouched.
    private func lookUnderFloor(at image: CGImage, result: DetectionResult, marqo: Double, mode: String, date: Date) {
        let floor = CaptureDefaults.defaultStage2ExplicitMarqoFloor
        guard CaptureDefaults.developerHeadUnderFloor, !backoff, marqo >= floor, let classifier = stage2,
              classifier.available, classifier.kind == .freepik, let rule = CaptureDefaults.headRule(safari: false),
              let crop = stage2Crops(for: image, result: result, mode: mode).first else { return }
        let picture = crop.flatMap { image.cropping(to: $0) } ?? image
        guard let look = classifier.classify(picture) else { return }
        statsStage2Runs += 1
        let cuts = CaptureDefaults.effectiveThresholds
        let judgedMarqo = result.marqo(on: [crop]) ?? marqo
        let counted = Stage2Rules.explicit(
            look.score, marqo: judgedMarqo, floor: floor, urgentNeedsBoth: CaptureDefaults.developerStage2UrgentNeedsBoth,
            digest: cuts.digest, urgent: cuts.urgent
        )
        let verdict = look.rungs.map {
            rule.judge($0, score: counted.score, marqo: judgedMarqo, digest: cuts.digest, urgent: cuts.urgent)
        }
        let line = "score=\(DetectionSignals.format(counted.score)) \(look.logDescription)"
            + " s2mq=\(DetectionSignals.format(judgedMarqo))\(verdict?.logDescription ?? " head=none")"
        CaptureLog.line("head-floor \(line)")
        guard let verdict, verdict.outcome == .keep || verdict.outcome == .bypass,
              FlaggedUpload.claim(channel: "screen-floor", at: date) else { return }
        var meta: [String: FlaggedUploadValue] = [
            "raw": .number(counted.score), "digest": .number(cuts.digest), "urgent": .number(cuts.urgent),
            "summary": .string(line), "head": .string(CaptureDefaults.headStatus(safari: false)),
        ]
        let seen = FreepikLook(crop: crop, verdict: look)
        meta.merge(FreepikLook.meta(marqo: judgedMarqo, look: seen, verdict: verdict)) { $1 }
        FlaggedUpload.send(image, channel: "screen-floor", meta: meta)
    }

    /// What decided a frame's score, for the reports: each part of the score
    /// (as `detect` combines them), labelled, and the highest wins. A screen
    /// frame is "screen": iOS can't tell an image from a video in it.
    /// `label` and `addOn`: the swimsuit label and the add-on's outputs as they
    /// counted (0 and nil when Freepik's neutral overruled them, 1.7.6).
    private static func deciding(
        signals: DetectionSignals, options: Detector.Options, stage2Score: Double?,
        label: Double, addOn: [Double]?, suggestive: Double, stage2Suggestive: Double?
    ) -> AlertContext? {
        let digest = CaptureDefaults.effectiveThresholds.digest
        var parts: [(score: Double, context: AlertContext)] = []
        if let stage2Score {
            // Stage 2 decided; stage 1's explicit score at review level too is a second model agreeing.
            let agreement = signals.image >= digest ? "two_models" : "one_model"
            parts.append((stage2Score, AlertContext(trigger: "explicit", found: "screen", agreement: agreement)))
        } else {
            let both = (options.explicit == .both || options.explicit == .strict) && options.nsfwModel && signals.marqo != nil
            parts.append((signals.image, AlertContext(trigger: "explicit", found: "screen", agreement: both ? "two_models" : "one_model")))
        }
        if signals.keyword, let match = signals.keywordMatch {
            parts.append((Detector.keywordScore, AlertContext.keyword(match, foundIn: "screen_text")))
        }
        if signals.sensitive {
            parts.append((Detector.sensitiveScore, AlertContext(trigger: "nudity_check", found: "screen")))
        }
        // Vision's swimsuit label or stage 2's suggestive class, whichever was higher.
        let swimwear = label >= (stage2Suggestive ?? 0)
        parts.append((CaptureDefaults.suggestiveScore(suggestive),
                      AlertContext(trigger: "suggestive", detail: swimwear ? "swimwear" : nil, found: "screen")))
        let vision = CaptureDefaults.vision(addOn)
        parts.append((vision.score, AlertContext(trigger: "suggestive", detail: vision.kind, found: "screen")))
        return AlertContext.deciding(parts)
    }

    /// Runs the stage 2 model on the best crop when Settings → Developer asks
    /// for it. When it runs, its graded score replaces the image models'
    /// score; Sensitive Content Analysis and explicit keywords keep their
    /// fixed scores, and an ambiguous keyword counts on stage 2's score.
    /// When the per-minute cap holds, a verdict from the last 30 s stands in;
    /// without one, the image models alone can't reach urgent (as on Windows:
    /// an urgent score needs stage 2's agreement). Returns the log note,
    /// whether it ran, and the score stage 2 decided with (run or carried).
    private func runStage2(
        on image: CGImage,
        result: DetectionResult,
        at date: Date,
        mode: String,
        thresholds: Thresholds,
        sexual: inout Double
    ) -> (note: String, ran: Bool, score: Double?) {
        stage2Suggestive = nil
        stage2Neutral = nil
        freepikLooks = []
        guard mode != "off" else { return ("", false, nil) }
        let signals = result.signals
        let stage1Image = max(signals.image, signals.swimwear)
        let fixed = { (imageScore: Double) in
            max(
                signals.keywordCounts(imageScore: imageScore) ? Detector.keywordScore : 0,
                // 1.7.9: Apple's check only with the support of the explicit score that counts, as in Safari.
                signals.sensitiveFound && imageScore >= Detector.sensitiveSupportScore ? Detector.sensitiveScore : 0
            )
        }
        let everyFrame = mode == "always" || mode == "freepik"
        let wanted = everyFrame || result.sexual >= Stage2Classifier.gateScore
        guard wanted else {
            // 1.7.6: under the gate stage 2's verdict isn't wanted, but a flag from the add-on
            // or the swimsuit label may still ask Freepik for its P(neutral) (`overrule`), as
            // Windows' Flags mode does. Never for the explicit score: that stays stage 1's.
            if CaptureDefaults.developerStage2NeutralOverrules, let classifier = stage2, classifier.available,
               classifier.kind.id == Stage2Model.freepik.id {
                stage2Neutral = []
            }
            return (" s2=-", false, nil)
        }
        // Dec 7, 2026 (battery): under Marqo's floor on every crop, stage 2's explicit score would
        // count for nothing (`Stage2Rules.explicit`), so it isn't run: the frame scores as if it had
        // run and said 0. Freepik's neutral rule still asks for its own look where the swimsuit
        // label or the add-on needs one (`overrule`, `stage2Neutral` empty). Not when Marqo didn't
        // run (no floor applies), in "freepik" mode, or when the suggestive class counts.
        if mode == "always", CaptureDefaults.developerStage2SkipUnderFloor, !CaptureDefaults.developerStage2LowCounts,
           let floor = CaptureDefaults.stage2ExplicitMarqoFloor, let marqo = signals.marqo, marqo < floor {
            loadStage2IfNeeded()
            if CaptureDefaults.developerStage2NeutralOverrules, let classifier = stage2, classifier.available,
               classifier.kind.id == Stage2Model.freepik.id {
                stage2Neutral = []
            }
            lookUnderFloor(at: image, result: result, marqo: marqo, mode: mode, date: date)
            sexual = fixed(0)
            return (" s2=skipped s2mq=\(DetectionSignals.format(marqo))", false, 0)
        }
        if !everyFrame {
            stage2Runs.removeAll { date.timeIntervalSince($0) > 60 }
            guard stage2Runs.count < Stage2Classifier.runsPerMinute else {
                if let last = lastStage2,
                   date.timeIntervalSince(last.at) <= Stage2Classifier.verdictCarrySeconds {
                    sexual = max(last.score, fixed(last.score))
                    return (" s2=carried s2score=\(DetectionSignals.format(last.score))", false, last.score)
                }
                let belowUrgent = max(0, thresholds.urgent - 0.01)
                sexual = max(min(result.sexual, belowUrgent), fixed(stage1Image))
                return (" s2=capped", false, nil)
            }
        }
        loadStage2IfNeeded()
        guard let classifier = stage2 else {
            // As when capped: stage 1 alone can reach review but not urgent.
            let belowUrgent = max(0, thresholds.urgent - 0.01)
            sexual = max(min(result.sexual, belowUrgent), fixed(stage1Image))
            return (" s2=loading", false, nil)
        }
        // 1.7.9: without a verdict, stage 1 alone stops just under Urgent, as when loading or
        // capped, and as Safari without its closer look's model: one model alone isn't urgent.
        let belowUrgent = max(0, thresholds.urgent - 0.01)
        guard classifier.available else {
            sexual = max(min(result.sexual, belowUrgent), fixed(stage1Image))
            return (" s2=unavailable", false, nil)
        }
        let rects = stage2Crops(for: image, result: result, mode: mode)
        let crops = rects.map { rect in rect.flatMap { image.cropping(to: $0) } ?? image }
        guard let run = classifier.classify(crops: crops) else {
            sexual = max(min(result.sexual, belowUrgent), fixed(stage1Image))
            return (" s2=failed", false, nil)
        }
        // Only "flags" mode reads (and prunes) the budget, so only it records runs.
        if !everyFrame {
            stage2Runs.append(date)
        }
        // 1.7.9 (field testing, and the owner's parity with Safari): its explicit part counts only
        // with Marqo's support on the crop it judged, and at Urgent only with Marqo at Concerning
        // there (`CaptureDefaults.stage2Counted`, `Stage2Rules`). Everything downstream sees the
        // counted value: the frame's score, a listed word's and Apple's check's support, a carried
        // verdict. `s2=` stays the model's own; `s2gated=` / `s2urgent=capped` say what changed,
        // `s2mq=` the Marqo it was judged against.
        let judgedMarqo = result.marqo(on: rects) ?? signals.marqo
        let counted = CaptureDefaults.stage2Counted(run.best.score, marqo: judgedMarqo)
        let score = counted.score
        let marqoNote = judgedMarqo.map { " s2mq=\(DetectionSignals.format($0))" } ?? ""
        lastStage2 = (score, date)
        stage2Suggestive = run.best.low
        // 1.7.6: each crop's P(neutral), for `overrule` (Freepik only: the cut-off was measured on it).
        if classifier.kind.id == Stage2Model.freepik.id {
            var neutral: [(crop: CGRect?, neutral: Double)] = []
            for (rect, verdict) in zip(rects, run.each) {
                if let verdict {
                    neutral.append((crop: rect, neutral: verdict.neutral))
                    freepikLooks.append(FreepikLook(crop: rect, verdict: verdict))
                }
            }
            stage2Neutral = neutral
        }
        sexual = max(score, fixed(score))
        let where_ = rects.map { $0.map { "\(Int($0.width))px" } ?? "whole" }.joined(separator: "+")
        return (
            " \(run.best.logDescription)\(counted.note)\(marqoNote) s2crops=\(run.count) s2total=\(run.milliseconds) s2crop=\(where_)",
            true, score
        )
    }

    /// Freepik's "neutral" overrules the swimsuit label and the add-on (1.7.6, Nov 27,
    /// field testing; `NeutralOverrule`, as on Safari and Windows). Each is judged on the
    /// crop it peaked on (`DetectionResult.crops`; the add-on's by `visionScore`, which
    /// counts revealing on High only), and only while its score would count: this
    /// frame's stage 2 verdict on that crop, else one more look at it now (at most one
    /// per signal, `s2sug=` in the note: the verdict's classes, `failed` or `capped`). A
    /// P(neutral) at or above the cut-off overrules that signal. Only with the rule on
    /// and Freepik's verdict on this frame, or in "flags" mode under the gate with
    /// Freepik loaded (`stage2Neutral` empty); otherwise both count as before.
    /// `label`: the swimsuit label as `detect` scores it.
    ///
    /// Each look counts in `s2runs` (the `stats` line), and in "flags" mode against
    /// the per-minute cap: with the cap reached there is no look and the signal counts
    /// as before. They are taken under thermal back-off and Low Power Mode too: a
    /// flagged frame is rare, and skipping the look would bring the false flags back
    /// on a warm phone.
    private func overrule(on image: CGImage, result: DetectionResult, label: Double, at date: Date, mode: String)
        -> (label: Bool, addOn: Bool, note: String) {
        guard CaptureDefaults.developerStage2NeutralOverrules, var seen = stage2Neutral, let classifier = stage2,
              classifier.kind.id == Stage2Model.freepik.id else { return (false, false, "") }
        let crops = result.crops
        let labelPeak = NeutralOverrule.peak(crops.map(\.swimwear))
        let addOnPeak = NeutralOverrule.peak(crops.map { CaptureDefaults.visionScore($0.soulairVision) })
        let labelCounts = CaptureDefaults.suggestiveScore(label) > 0 && labelPeak != nil
        let addOnCounts = CaptureDefaults.visionScore(result.signals.soulairVision) > 0 && addOnPeak != nil
        let judged = NeutralOverrule.judge(
            signals: [
                (counts: labelCounts, crop: labelPeak.flatMap { crops[$0].rect }),
                (counts: addOnCounts, crop: addOnPeak.flatMap { crops[$0].rect }),
            ],
            seen: &seen,
            from: CaptureDefaults.developerStage2NeutralOverrulesFrom
        ) { crop in
            if mode == "flags" {
                stage2Runs.removeAll { date.timeIntervalSince($0) > 60 }
                guard stage2Runs.count < Stage2Classifier.runsPerMinute else { return (neutral: nil, detail: "capped") }
            }
            let picture = crop.flatMap { image.cropping(to: $0) } ?? image
            guard let verdict = classifier.classify(picture) else { return (neutral: nil, detail: "failed") }
            if mode == "flags" {
                stage2Runs.append(date)
            }
            statsStage2Runs += 1
            freepikLooks.append(FreepikLook(crop: crop, verdict: verdict))
            return (neutral: verdict.neutral, detail: verdict.detail)
        }
        let note = judged.looks.isEmpty ? "" : " s2sug=" + judged.looks.joined(separator: "+")
        return (judged.overruled[0], judged.overruled[1], note)
    }

    /// Loads the stage 2 model ahead of the first frame: on every app open,
    /// when a share starts and when a download finishes. Does nothing with
    /// stage 2 off or once the current configuration is loaded.
    func preloadStage2() {
        detectionQueue.async { [weak self] in
            guard CaptureDefaults.developerStage2Mode != "off" else { return }
            self?.loadStage2IfNeeded()
        }
    }

    /// Settings → Developer changed the stage 2 mode or its compute units:
    /// "off" frees the model (so `mem=` shows the stage 1 baseline), anything
    /// else loads what the new setting needs.
    func stage2SettingsChanged() {
        if CaptureDefaults.developerStage2Mode == "off" {
            releaseModels(reason: "stage2-off", includingDetector: false)
        } else {
            preloadStage2()
        }
    }

    /// Frees the stage 2 model and, with `includingDetector`, stage 1's models.
    /// They load again when needed (stage 2 in about 0.1 s after its first load).
    func releaseModels(reason: String, includingDetector: Bool = true) {
        detectionQueue.async { [weak self] in
            guard let self else { return }
            let holding = self.stage2 != nil || self.stage2Loading || (includingDetector && self.detector != nil)
            guard holding else { return }
            let before = ProcessStats.sample().footprintMB
            autoreleasepool {
                self.stage2Generation += 1
                self.stage2 = nil
                self.stage2Key = nil
                if includingDetector {
                    self.detector = nil
                }
            }
            let after = ProcessStats.sample().footprintMB
            CaptureLog.line("models-released \(reason) mem=\(Int(before))->\(Int(after))MB")
        }
    }

    /// Runs on detectionQueue. Starts a load on `stage2LoadQueue` when there's
    /// no classifier or its configuration (model version, compute units) has
    /// changed. The old one goes first, so two are never in memory at once.
    private func loadStage2IfNeeded() {
        guard !stage2Loading else { return }
        let key = Stage2Classifier.configurationKey
        guard stage2 == nil || key != stage2Key else { return }
        stage2 = nil
        stage2Loading = true
        let generation = stage2Generation
        stage2LoadQueue.async { [weak self] in
            let classifier = Stage2Classifier()
            self?.detectionQueue.async {
                guard let self else { return }
                self.stage2Loading = false
                guard generation == self.stage2Generation else { return }
                self.stage2 = classifier
                self.stage2Key = key
            }
        }
    }

    /// Which crops stage 2 looks at; nil stands for the whole frame.
    /// "freepik": the whole frame and the three big tiles (one centre tile
    /// under backoff). Otherwise the best crop, plus the big tile around it
    /// when Settings → Developer asks for two crops and backoff is off.
    private func stage2Crops(for image: CGImage, result: DetectionResult, mode: String) -> [CGRect?] {
        let big = Detector.tileRects(width: image.width, height: image.height, fineGrid: false)
        if mode == "freepik" {
            if backoff, big.count >= 2 { return [big[1]] }
            return [nil] + big.map { Optional($0) }
        }
        var crops: [CGRect?] = [result.bestCrop]
        if CaptureDefaults.developerStage2TwoCrops, !backoff, let best = result.bestCrop,
           let around = big.filter({ $0 != best }).max(by: { $0.intersection(best).area < $1.intersection(best).area }),
           around.intersection(best).area > 0 {
            crops.append(around)
        }
        return crops
    }

    /// One `stats` line a minute while frames are being classified: this
    /// process's CPU share of one core and memory, how many frames and stage 2
    /// runs, the mean classification time, thermal state and Low Power Mode.
    private func noteStats(milliseconds: Int, stage2Ran: Bool, at date: Date) {
        statsFrames += 1
        statsMilliseconds += milliseconds
        if stage2Ran {
            statsStage2Runs += 1
        }
        guard let previous = statsSample else {
            statsSample = ProcessStats.sample()
            return
        }
        guard date.timeIntervalSince(previous.wall) >= Self.statsIntervalSeconds else { return }
        let now = ProcessStats.sample()
        CaptureLog.line(
            "stats cpu=\(ProcessStats.cpuPercent(from: previous, to: now))% mem=\(Int(now.footprintMB))MB"
                + " frames=\(statsFrames) avg-ms=\(statsMilliseconds / max(1, statsFrames))"
                + " s2runs=\(statsStage2Runs) stage2=\(CaptureDefaults.developerStage2Mode)"
                + " model=\(CaptureDefaults.developerStage2Model.rawValue)"
                + " s1=\(CaptureDefaults.developerStage1Crops) sv=\(Self.soulairVisionState) \(Self.stage1Switches)"
                + " \(Self.neutralRule) crops=\(CaptureDefaults.developerStage2TwoCrops ? 2 : 1)"
                + " units=\(CaptureDefaults.developerStage2NeuralEngineOnly ? "ane" : "all")"
                + " confirm=\(CaptureDefaults.developerUrgentNeedsTwo ? 2 : 1)/\(CaptureDefaults.developerReviewNeedsTwo ? 2 : 1)\(CaptureDefaults.developerNextCaptureConfirms ? "" : " next=0")"
                + " w=\(DetectionSignals.format(CaptureDefaults.developerSuggestiveWeight))"
                + " grid=\(CaptureDefaults.developerFineGrid ? 1 : 0)"
                + " interval=\(Int(CaptureDefaults.sampleIntervalSeconds))s recheck=\(Int(CaptureDefaults.stillRecheckSeconds))s"
                + " backoff=\(backoff ? 1 : 0)"
                + " thermal=\(ProcessStats.thermalState) lowpower=\(ProcessStats.lowPowerMode ? 1 : 0)"
        )
        statsSample = now
        statsFrames = 0
        statsMilliseconds = 0
        statsStage2Runs = 0
    }

    /// Hands a frame to scoring. `recheck`: a still screen scored again (`stillRecheckSeconds`), logged `still=1`.
    /// `display`: which display it shows (the Mac's `CGDirectDisplayID`; iOS 0), so each is confirmed on its own.
    func submit(_ image: CGImage, at date: Date, testMode: Bool, recheck: Bool, display: UInt32 = 0) {
        detectionQueue.async { [weak self] in
            self?.detect(image, at: date, testMode: testMode, recheck: recheck, display: display)
        }
    }

    /// A share (iOS) or a monitoring session (Mac) starts: a fresh `stats` minute, and nothing for a lone flagged
    /// capture to pair with.
    func sessionStarted() {
        detectionQueue.async { [weak self] in
            guard let self else { return }
            self.statsSample = ProcessStats.sample()
            self.confirms.removeAll()
            self.statsFrames = 0
            self.statsMilliseconds = 0
            self.statsStage2Runs = 0
        }
    }
}

private extension FreepikLook {
    init(crop: CGRect?, verdict: Stage2Classifier.Verdict) {
        self.init(crop: crop, scale: [verdict.neutral, verdict.low, verdict.medium, verdict.high], rungs: verdict.rungs)
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// One scored capture, as Sunshine Shield sees it (before the two-captures rule).
struct ShieldSight {
    /// A picture or video at or above urgent (not words alone).
    let urgent: Bool
    /// Test mode's hit at or above urgent.
    let testUrgent: Bool
    /// At or above review level, or a test hit: the content hasn't passed.
    let flagged: Bool
    /// A new screen, not a still one scored again: a frozen frame proves nothing.
    let changed: Bool
    let display: UInt32
}

/// Sunshine Shield's side of the scoring (the Mac's `SunshineShield`). Called on the scorer's `detectionQueue`.
protocol ShieldHooks: AnyObject {
    /// Returns whether the cover is up now (it may have just been asked to go up by this sight).
    func scored(_ sight: ShieldSight) -> Bool
    /// An event seen while the cover is up: digest level with the Shield note (a test cover leaves it as it is).
    func mark(_ event: OutgoingEvent) -> OutgoingEvent
}
