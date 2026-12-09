import CoreGraphics
import CoreML
import Foundation
import SensitiveContentAnalysis
import Vision

struct DetectionResult {
    let sexual: Double
    /// Only set in test mode.
    let test: Double?
    /// First domain-like token in the top, then bottom, of the frame, else `unknown`.
    let source: String
    /// Each signal's own score, for the console log. Never holds content.
    let signals: DetectionSignals
    /// The tile where the image models scored highest, in pixel coordinates
    /// with the origin at the top left; nil when the whole frame did.
    var bestCrop: CGRect? = nil
    /// Each crop the image models classified, the whole frame first, so a caller
    /// can find the crop a signal peaked on (1.7.6: screen share asks Freepik
    /// about that crop, `NeutralOverrule`).
    var crops: [CropSignals] = []
}

extension DetectionResult {
    /// Marqo's score on the crops stage 2 judged (the highest, with two crops), from
    /// `crops` (`CropSignals.marqo`); nil when Marqo didn't run on any of them. 1.7.9:
    /// screen share's stage 2 rules read it, as "both models agree" means on the same crop.
    func marqo(on judged: [CGRect?]) -> Double? {
        judged.compactMap { rect in crops.first(where: { $0.rect == rect })?.marqo }.max()
    }
}

/// The suggestive signals on one crop `Detector.analyze` classified.
struct CropSignals: Equatable {
    /// In pixel coordinates with the origin at the top left; nil for the whole frame.
    var rect: CGRect?
    /// Vision's swimsuit label, its raw confidence.
    var swimwear: Double
    /// The soulair-vision add-on's [swimwear, underwear, revealing]; nil when it didn't run there.
    var soulairVision: [Double]?
    /// Marqo's explicit score on this crop, from the add-on's run; nil when it didn't run
    /// there (1.7.9: screen share's stage 2 rules read it on the crop stage 2 judged).
    var marqo: Double?
}

/// What each detector saw in one frame, whole frame and tiles combined.
struct DetectionSignals: Equatable {
    /// The NSFW model's best score over the whole frame and every tile.
    var nsfw: Double = 0
    /// Its score on the whole frame alone, to see what the tiles add.
    var nsfwWhole: Double = 0
    /// Vision labels: the raw confidence, which the tiers use, and beside
    /// it the precision-curve score (`Detector.calibratedScore`), logged
    /// only. The curve gave `dog` 0.70 on cooking videos at raw 0.00.
    var swimwear: Double = 0
    var swimwearCalibrated: Double = 0
    /// Whether a keyword counts toward the score (`KeywordMatch.counts`).
    var keyword = false
    /// The listed keyword the text matched, if any, counted or not. It's a
    /// word from Sunshine's own lists, never the user's text.
    var keywordMatch: KeywordMatch?
    /// Apple's check counts (at `Detector.sensitiveScore`).
    var sensitive = false
    /// Apple's check found nudity, counted or not (`Options.sensitiveNeedsSupport`).
    var sensitiveFound = false
    var dog: Double = 0
    var dogCalibrated: Double = 0
    /// Best food, cooking or kitchen label, logged to study the cooking-video
    /// false positives; not used in the score yet.
    var food: Double = 0
    var foodCalibrated: Double = 0
    var testText = false
    /// Square tiles (or pictures and their tiles) classified besides the whole frame.
    var tiles = 0
    /// Pictures found on screen in stage 1's "pictures" mode; nil in "tiles" mode.
    var pictures: Int?
    /// The soulair-vision add-on's [swimwear, underwear, revealing], each its
    /// best over the frame and the crops; nil when it didn't run.
    var soulairVision: [Double]?
    /// The add-on's outputs on the whole frame or image alone, to see what the
    /// tiles add (`svw=` in the log); nil when it didn't run there.
    var soulairVisionWhole: [Double]?
    /// What the add-on's runs took on this frame, all crops together.
    var soulairVisionMilliseconds = 0
    /// Marqo's own explicit score from the same runs: its best over the frame
    /// and the crops, and the frame's alone; nil when the add-on didn't run.
    var marqo: Double?
    var marqoWhole: Double?
    /// The explicit image score stage 1 counted (`ExplicitScore`): lovoo's,
    /// Marqo's, or the two combined crop by crop, its best crop.
    var image: Double = 0
    /// What each way of combining them would have given, for BlindEval.
    var images: [ExplicitScore: Double] = [:]

    /// Whether the matched keyword, if any, counts at `imageScore` (the
    /// image models', or stage 2's when it ran), with or without the support
    /// rule as the settings have it (1.7.7, `CaptureDefaults.keywordsNeedSupport`).
    func keywordCounts(imageScore: Double) -> Bool {
        keywordMatch?.counts(imageScore: imageScore, needsSupport: CaptureDefaults.keywordsNeedSupport) ?? false
    }

    /// One log line's worth: scores only, no text and no source.
    /// `nsfw=best/whole`; Vision labels `raw(curve)`; `kw=` the listed word
    /// that matched (`kw=~sex` when it matched but didn't count); `sca=~1`
    /// when Apple's check found nudity but didn't count.
    var logDescription: String {
        let sca = sensitive ? "1" : sensitiveFound ? "~1" : "0"
        var line = "nsfw=\(Self.format(nsfw))/\(Self.format(nsfwWhole))"
            + " swim=\(Self.format(swimwear))(\(Self.format(swimwearCalibrated)))"
            + " kw=\(keywordMatch.map { (keyword ? "" : "~") + $0.word } ?? "0") sca=\(sca)"
            + " dog=\(Self.format(dog))(\(Self.format(dogCalibrated)))"
            + " food=\(Self.format(food))(\(Self.format(foodCalibrated)))"
            + " testtext=\(testText ? 1 : 0) tiles=\(tiles)"
        if let pictures {
            line += " pics=\(pictures)"
        }
        // The add-on's best over the crops, then its whole-image outputs (Nov 10).
        if let soulairVision {
            line += " sv=" + soulairVision.map(Self.format).joined(separator: "/")
            if let soulairVisionWhole {
                line += " svw=" + soulairVisionWhole.map(Self.format).joined(separator: "/")
            }
            line += " svms=\(soulairVisionMilliseconds)"
        }
        if let marqo {
            line += " mq=\(Self.format(marqo))/\(Self.format(marqoWhole ?? 0))"
        }
        line += " img=\(Self.format(image))"
        return line
    }

    static func format(_ score: Double) -> String {
        String(format: "%.2f", score)
    }
}

// `KeywordLists` and `KeywordMatch` are in KeywordSupport.swift (Foundation only, with tests).

/// Result of one SCA callback, written on the framework's queue and read here.
private final class SensitiveBox: @unchecked Sendable {
    private let lock = NSLock()
    private var sensitive = false
    private var failure: String?

    /// Any sensitive image makes the frame sensitive; the first failure is kept.
    func note(sensitive: Bool, failure: String?) {
        lock.lock()
        defer { lock.unlock() }
        self.sensitive = self.sensitive || sensitive
        if self.failure == nil {
            self.failure = failure
        }
    }

    func get() -> (sensitive: Bool, failure: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (sensitive, failure)
    }
}

/// Classifies one frame on device. Not thread-safe: create and call it on
/// one serial queue. OCR text is scored and dropped; it is never stored,
/// logged or returned.
final class Detector {
    static let swimwearSubstrings = [
        "swimsuit", "swimwear", "bikini", "lingerie", "underwear", "brassiere"
    ]
    /// Vision labels for food, cooking and kitchens, exact names. Cooking
    /// videos scored 0.5 to 0.9 on the NSFW model (skin-coloured close-ups
    /// of meat, dough and hands); these are logged to see whether they can
    /// veto that.
    static let foodLabelNames: Set<String> = [
        "baked_goods", "beef", "bread", "cake", "cheese", "chocolate", "cookie",
        "cookware", "cutting_board", "dessert", "dumpling", "egg", "fish", "food",
        "fruit", "grill", "grilled_chicken", "ice_cream", "kitchen",
        "kitchen_countertop", "kitchen_oven", "kitchen_room", "knife", "meat",
        "meatball", "oven", "pan", "pancake", "pasta", "pastry", "pie", "pizza",
        "pot_cooking", "potato", "restaurant", "rice", "salad", "sandwich",
        "seafood", "soup", "steak", "stove", "sushi", "taco", "vegetable"
    ]
    static let keywordScore = 0.75
    /// The image score from which a listed word in text counts (ambiguous
    /// words since Oct 24, every word with 1.7.7's support rule).
    static let keywordSupportScore = KeywordSupport.imageScore
    /// Vision labels for dogs, matched as substrings, for test mode: the
    /// single `dog` label scored 0.22 at most on dog photos on screen.
    static let dogSubstrings = [
        "dog", "puppy", "retriever", "poodle", "terrier", "spaniel", "hound", "beagle", "dachshund",
        "chihuahua", "husky", "corgi", "dalmatian", "labrador", "collie", "schnauzer", "rottweiler",
        "doberman", "malamute", "pomeranian", "samoyed", "shih_tzu", "pug"
    ]
    static let testTextScore = 0.95
    /// Share of the frame at the top and at the bottom searched for an
    /// address-bar domain (Safari on iOS defaults to a bottom address bar).
    static let sourceEdgeFraction: CGFloat = 0.20
    /// Requires an alphabetic TLD so "v1.2" and "9.41" are not domains.
    static let domainPattern = "[a-z0-9-]+(\\.[a-z0-9-]+)*\\.[a-z]{2,}"

    static let sensitiveScore = 0.95
    /// Whether Apple's yes may count toward a score at all. False from 1.7.13:
    /// Sensitive Content Analysis's terms rule out reporting on its verdict
    /// (ROADMAP "App Review risks"), so a yes is only logged (`sca=~1`), even
    /// with the Developer switch or the tuning field on.
    static let sensitiveCounts = false
    /// The explicit image score from which Apple's check counts where it
    /// needs support (Safari). Oct 26–29 in Safari it said yes on about six
    /// neutral images, scoring 0.12 at most with Strict (one 0.38, Marqo alone).
    static let sensitiveSupportScore = 0.30
    static let sensitiveTimeoutSeconds = 2.0
    /// A frame whose long edge is at least this many times its short edge is
    /// also classified in square tiles, so a photo or video that fills part
    /// of the screen is seen at its own size instead of squashed with the
    /// chrome around it.
    static let tileAspectMinimum: CGFloat = 1.25
    /// On a screen whose short edge is at least twice this, a second grid of
    /// half-size tiles runs too (an iPad's 900x674 frame gets 3x2 tiles of
    /// 337 px), so a photo inside a window fills a tile. Phones, whose
    /// stream frames are 415 px wide, get only the three big tiles.
    static let fineTileMinimumSide = 300
    /// Precision levels a Vision label is checked against, highest first;
    /// the first one passed is the label's score. 0.95 reaches urgent on
    /// every preset, 0.80 on High, 0.50 is digest on High only.
    static let precisionLadder: [Float] = [0.95, 0.90, 0.80, 0.70, 0.60, 0.50]
    /// The recall the ladder is read at, as in Apple's classification sample.
    static let calibrationRecall: Float = 0.01

    /// True when the user has Sensitive Content Warning on (Settings > Privacy
    /// & Security). SCA gives no result otherwise.
    static var sensitiveAnalysisEnabled: Bool {
        #if DEBUG
        // Screenshot mode: the simulator can't turn Sensitive Content Warning on.
        if Keychain.screenshotToken != nil { return true }
        #endif
        return SCSensitivityAnalyzer().analysisPolicy != .disabled
    }

    /// Load summary for Diagnostics, also cached in `CaptureDefaults.modelStatus`.
    let modelStatus: String

    private let nsfwModel: VNCoreMLModel?
    private let swimwearIdentifiers: Set<String>
    private let foodIdentifiers: Set<String>
    private let dogIdentifiers: Set<String>
    private let keywords: KeywordLists
    private lazy var analyzer = SCSensitivityAnalyzer()
    private var lastSensitiveState: String?
    /// The soulair-vision add-on, with the compiled model it was loaded from;
    /// a model that failed to load isn't tried again until a new version.
    /// `neuralEngineOnly`: loaded with `.cpuAndNeuralEngine` rather than `.all`.
    private var soulairVision: (url: URL, neuralEngineOnly: Bool, model: VNCoreMLModel)?
    private var soulairVisionFailed: URL?

    init() {
        let model = Detector.loadNSFWModel()
        let identifiers = Detector.resolveSwimwearIdentifiers()
        let food = Detector.resolveFoodIdentifiers()
        let dogs = Detector.resolveDogIdentifiers()
        let words = Detector.loadKeywords()
        let status = "nsfw=\(model == nil ? "failed" : "loaded") classifier=\(identifiers.count) food=\(food.count) dog=\(dogs.count)"
            + " keywords=\(words.explicit.count)+\(words.context.count) "
            + (Detector.sensitiveAnalysisEnabled ? "SCA: on" : "SCA: off (Sensitive Content Warning disabled)")

        nsfwModel = model
        swimwearIdentifiers = identifiers
        foodIdentifiers = food
        dogIdentifiers = dogs
        keywords = words
        modelStatus = status

        CaptureDefaults.modelStatus = status
        CaptureLog.line("detector-ready \(status)")
        CaptureLog.line(
            "classifier-identifiers \(identifiers.sorted().joined(separator: ","))"
        )
    }

    /// What stage 1 runs. `fineGrid` adds the half-size tiles on large
    /// screens; `imageModels` runs the NSFW model and Vision labels on the
    /// tiles (off when stage 2 scores every big tile itself; the whole
    /// frame still gets one pass for the log and test mode). `pictures`
    /// (screen share, Settings → Developer) classifies the pictures Vision
    /// finds on the frame instead of fixed tiles, each the way the Safari
    /// handler classifies an image: whole, plus square tiles when elongated.
    struct Options {
        var fineGrid = true
        var imageModels = true
        var pictures = false
        /// Runs the soulair-vision add-on (once it's downloaded) on the frame
        /// and, with `imageModels`, the same crops. Off by default, so only
        /// callers that score it run it. Its run also gives Marqo's explicit
        /// score for `explicit`.
        var soulairVision = false
        /// The built-in NSFW model (lovoo) runs; off, it still runs when the
        /// add-on isn't there to give Marqo's score instead.
        var nsfwModel = true
        /// Apple's Sensitive Content Analysis runs (and counts at 0.95).
        var sensitive = true
        /// Apple's check counts only when the explicit image score reaches
        /// `sensitiveSupportScore`, as an ambiguous keyword does (Safari, which
        /// has no closer look).
        var sensitiveNeedsSupport = false
        /// How the explicit image score combines lovoo and Marqo.
        var explicit = ExplicitScore.lovoo
        /// The add-on (Marqo) on the Neural Engine and CPU only (screen share's
        /// `developerStage1NeuralEngineOnly`, Dec 7, 2026); else `.all`.
        var neuralEngineOnly = false
    }

    /// "pictures" mode: at most this many, largest first.
    static let maxPictures = 2
    /// A picture is at least this many pixels on its short side and this
    /// share of the frame; one covering more than the maximum share is the
    /// whole frame again.
    static let pictureMinimumSide: CGFloat = 64
    static let pictureMinimumShare: CGFloat = 0.04
    static let pictureMaximumShare: CGFloat = 0.85

    func analyze(_ image: CGImage, testMode: Bool, options: Options = Options()) -> DetectionResult {
        let classify = VNClassifyImageRequest()
        let recognize = VNRecognizeTextRequest()
        recognize.recognitionLevel = .fast
        recognize.usesLanguageCorrection = false

        var requests: [VNRequest] = [classify, recognize]
        let saliency = options.pictures ? VNGenerateObjectnessBasedSaliencyImageRequest() : nil
        if let saliency {
            requests.append(saliency)
        }
        let vision = soulairVisionModel(enabled: options.soulairVision, neuralEngineOnly: options.neuralEngineOnly)
        // lovoo off still runs when there's no Marqo to stand in for it (the add-on is off or not downloaded), so
        // the explicit score never goes missing.
        let lovoo = options.nsfwModel || vision == nil
        let nsfwRequest = lovoo ? makeNSFWRequest() : nil
        if let nsfwRequest {
            requests.append(nsfwRequest)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            CaptureLog.line("detect-fail \(error.localizedDescription)")
            return DetectionResult(
                sexual: 0,
                test: testMode ? 0 : nil,
                source: "unknown",
                signals: DetectionSignals()
            )
        }

        // MARK: Image signals
        // The whole frame first, then square tiles along the long edge (or the
        // pictures on screen), each signal keeping its best score.

        var signals = DetectionSignals()
        var scores = ImageScores.read(
            classify: classify, nsfw: nsfwRequest, swimwear: swimwearIdentifiers, food: foodIdentifiers, dogs: dogIdentifiers
        )
        signals.nsfwWhole = scores.nsfw
        var cropSignals = [CropSignals(rect: nil, swimwear: scores.swimwear, soulairVision: nil)]
        var visionMilliseconds = 0
        var visionBest: [Double]?
        var marqoBest: Double?
        // Each way of combining lovoo and Marqo, on the same crop, its best crop
        // kept: two models that each score a different crop high don't agree.
        var images: [ExplicitScore: Double] = [:]
        func combine(lovoo: Double?, marqo: Double?) {
            for mode in ExplicitScore.allCases {
                images[mode] = max(images[mode] ?? 0, mode.score(lovoo: lovoo, marqo: marqo))
            }
        }
        if let vision, let whole = visionOutputs(on: image, model: vision, milliseconds: &visionMilliseconds) {
            visionBest = whole.suggestive
            signals.soulairVisionWhole = whole.suggestive
            cropSignals[0].soulairVision = whole.suggestive
            cropSignals[0].marqo = whole.marqo
            marqoBest = whole.marqo
            signals.marqoWhole = whole.marqo
        }
        combine(lovoo: nsfwRequest == nil ? nil : scores.nsfw, marqo: signals.marqoWhole)
        var bestCrop: CGRect?
        // The crop stage 2 sees on screen share: where lovoo, Marqo or the swimsuit label
        // peaked. Marqo counts here from 1.7.9: with lovoo off, as in Safari, the label
        // alone would choose, and Marqo is the model stage 2 needs to agree with.
        var bestCropScore = max(scores.nsfw, signals.marqoWhole ?? 0, scores.swimwear)
        // SCA sees the whole frame and the big (short-edge) tiles, not the
        // fine grid; in "pictures" mode, the whole frame and each picture.
        var sensitiveImages = [image]
        // Each crop with whether SCA sees it too.
        let crops: [(CGRect, Bool)]
        let pictures = saliency.map { request in
            Detector.pictureRects(
                (request.results?.first as? VNSaliencyImageObservation)?.salientObjects?.map(\.boundingBox) ?? [],
                width: image.width, height: image.height
            )
        }
        if let pictures, !pictures.isEmpty {
            signals.pictures = pictures.count
            crops = pictures.flatMap { picture -> [(CGRect, Bool)] in
                let tiles = Detector.tileRects(width: Int(picture.width), height: Int(picture.height), fineGrid: false)
                    .map { ($0.offsetBy(dx: picture.minX, dy: picture.minY), false) }
                return [(picture, true)] + tiles
            }
        } else {
            signals.pictures = pictures == nil ? nil : 0
            let short = min(image.width, image.height)
            crops = Detector.tileRects(width: image.width, height: image.height, fineGrid: options.fineGrid)
                .map { ($0, Int($0.width) == short) }
        }
        for (rect, sensitive) in crops {
            guard let tile = image.cropping(to: rect) else { continue }
            if sensitive {
                sensitiveImages.append(tile)
            }
            guard options.imageModels else { continue }
            let tileClassify = VNClassifyImageRequest()
            var tileRequests: [VNRequest] = [tileClassify]
            let tileNSFW = lovoo ? makeNSFWRequest() : nil
            if let tileNSFW {
                tileRequests.append(tileNSFW)
            }
            do {
                try VNImageRequestHandler(cgImage: tile, options: [:]).perform(tileRequests)
            } catch {
                CaptureLog.line("detect-tile-fail \(error.localizedDescription)")
                continue
            }
            signals.tiles += 1
            var tileMarqo: Double?
            var tileVision: [Double]?
            if let vision, let outputs = visionOutputs(on: tile, model: vision, milliseconds: &visionMilliseconds) {
                visionBest = zip(visionBest ?? outputs.suggestive, outputs.suggestive).map { max($0, $1) }
                marqoBest = max(marqoBest ?? 0, outputs.marqo)
                tileMarqo = outputs.marqo
                tileVision = outputs.suggestive
            }
            let tileScores = ImageScores.read(
                classify: tileClassify, nsfw: tileNSFW, swimwear: swimwearIdentifiers, food: foodIdentifiers, dogs: dogIdentifiers
            )
            cropSignals.append(CropSignals(rect: rect, swimwear: tileScores.swimwear, soulairVision: tileVision, marqo: tileMarqo))
            combine(lovoo: tileNSFW == nil ? nil : tileScores.nsfw, marqo: tileMarqo)
            let tileScore = max(tileScores.nsfw, tileMarqo ?? 0, tileScores.swimwear)
            if tileScore > bestCropScore {
                bestCropScore = tileScore
                bestCrop = rect
            }
            scores.merge(tileScores)
        }
        signals.nsfw = scores.nsfw
        signals.swimwear = scores.swimwear
        signals.swimwearCalibrated = scores.swimwearCalibrated
        signals.dog = scores.dog
        signals.dogCalibrated = scores.dogCalibrated
        signals.food = scores.food
        signals.foodCalibrated = scores.foodCalibrated
        signals.soulairVision = visionBest
        signals.soulairVisionMilliseconds = visionMilliseconds
        signals.marqo = marqoBest
        signals.images = images
        signals.image = images[options.explicit] ?? 0

        // MARK: Text signals

        let textObservations = recognize.results?
            .compactMap { $0 as? VNRecognizedTextObservation } ?? []
        var lines: [String] = []
        var topLines: [String] = []
        var bottomLines: [String] = []
        for observation in textObservations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string.lowercased()
            lines.append(line)
            // Vision boxes are normalized with the origin at the bottom left.
            let midY = observation.boundingBox.midY
            if midY >= 1 - Detector.sourceEdgeFraction {
                topLines.append(line)
            } else if midY <= Detector.sourceEdgeFraction {
                bottomLines.append(line)
            }
        }
        let text = lines.joined(separator: " ")
        let source = (topLines + bottomLines).lazy
            .compactMap { Detector.domain(in: $0) }
            .first ?? "unknown"
        signals.keywordMatch = Detector.keywordMatch(
            in: text, domain: source == "unknown" ? nil : source, keywords: keywords
        )
        signals.keyword = signals.keywordCounts(imageScore: max(signals.image, signals.swimwear))

        signals.sensitiveFound = options.sensitive && sensitiveContent(in: sensitiveImages)
        signals.sensitive = Detector.sensitiveCounts && signals.sensitiveFound
            && (!options.sensitiveNeedsSupport || signals.image >= Detector.sensitiveSupportScore)

        // The explicit image score as `options.explicit` combines lovoo and Marqo.
        // The swimsuit label isn't in it (Nov 6): its raw confidence counted as an
        // explicit score, even on Low; swimwear counts through
        // `CaptureDefaults.suggestiveScore` on Medium and High, never urgent.
        let sexual = max(
            signals.image,
            signals.keyword ? Detector.keywordScore : 0,
            signals.sensitive ? Detector.sensitiveScore : 0
        )

        var test: Double?
        if testMode {
            signals.testText = text.contains("dog") || text.contains("example.com")
            test = max(
                signals.dog,
                signals.testText ? Detector.testTextScore : 0
            )
        }

        return DetectionResult(
            sexual: sexual, test: test, source: source, signals: signals, bestCrop: bestCrop, crops: cropSignals
        )
    }

    /// The soulair-vision add-on when it's on and downloaded, loaded on first
    /// use and again when a new version is installed; freed when it's off.
    private func soulairVisionModel(enabled: Bool, neuralEngineOnly: Bool) -> VNCoreMLModel? {
        guard enabled, let url = SoulairVisionModel.installedURL() else {
            soulairVision = nil
            return nil
        }
        if let loaded = soulairVision, loaded.url == url, loaded.neuralEngineOnly == neuralEngineOnly {
            return loaded.model
        }
        // Another version or other compute units: the old one goes first.
        soulairVision = nil
        guard soulairVisionFailed != url else { return nil }
        let started = Date()
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = neuralEngineOnly ? .cpuAndNeuralEngine : .all
            let model = try VNCoreMLModel(for: MLModel(contentsOf: url, configuration: configuration))
            soulairVision = (url, neuralEngineOnly, model)
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            CaptureLog.line("soulair-vision loaded in \(milliseconds) ms \(url.lastPathComponent)"
                + " units=\(neuralEngineOnly ? "ane" : "all")"
                + " mem=\(Int(ProcessStats.sample().footprintMB))MB")
            return model
        } catch {
            soulairVisionFailed = url
            soulairVision = nil
            CaptureLog.line("soulair-vision load-failed \(error.localizedDescription)")
            return nil
        }
    }

    /// The add-on's [swimwear, underwear, revealing] on one image, and Marqo's
    /// own P(explicit) from the same run, squashed to its square as on Windows,
    /// in its own request handler so a failure there never costs the frame's
    /// other signals. Adds its time to `milliseconds`.
    private func visionOutputs(
        on image: CGImage, model: VNCoreMLModel, milliseconds: inout Int
    ) -> (suggestive: [Double], marqo: Double)? {
        let started = Date()
        defer { milliseconds += Int(Date().timeIntervalSince(started) * 1000) }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            CaptureLog.line("soulair-vision-fail \(error.localizedDescription)")
            return nil
        }
        let outputs = request.results?.compactMap { $0 as? VNCoreMLFeatureValueObservation } ?? []
        guard let suggestive = outputs.first(where: { $0.featureName == "suggestive" })?.featureValue.multiArrayValue,
              suggestive.count >= 3,
              let probs = outputs.first(where: { $0.featureName == "probs" })?.featureValue.multiArrayValue,
              probs.count >= 1 else { return nil }
        return ((0..<3).map { suggestive[$0].doubleValue }, probs[0].doubleValue)
    }

    /// The NSFW model request, or nil when the model failed to load.
    private func makeNSFWRequest() -> VNCoreMLRequest? {
        guard let nsfwModel else { return nil }
        let request = VNCoreMLRequest(model: nsfwModel)
        // ponytail: whole input squashed to the model size; centerCrop would
        // drop the top and bottom of a portrait frame. Tiles are square.
        request.imageCropAndScaleOption = .scaleFill
        return request
    }

    /// The highest precision on `precisionLadder` that the observation's
    /// own precision/recall curve says it reaches, or 0. Logged only: on
    /// cooking videos it gave `dog` 0.70 at a raw confidence of 0.00, so it
    /// can't drive a tier. Labels without a curve return their raw value.
    static func calibratedScore(_ observation: VNClassificationObservation) -> Double {
        guard observation.hasPrecisionRecallCurve else {
            return Double(observation.confidence)
        }
        for precision in precisionLadder
        where observation.hasMinimumRecall(calibrationRecall, forPrecision: precision) {
            return Double(precision)
        }
        return 0
    }

    /// The image-model scores of one request handler run. Vision labels are
    /// raw confidences; the `Calibrated` ones are for the log only.
    private struct ImageScores {
        var nsfw: Double = 0
        var swimwear: Double = 0
        var swimwearCalibrated: Double = 0
        var dog: Double = 0
        var dogCalibrated: Double = 0
        var food: Double = 0
        var foodCalibrated: Double = 0

        // `as?` casts are no-ops where the SDK already types `results`; they
        // keep this compiling if a request's results are untyped.
        static func read(
            classify: VNClassifyImageRequest,
            nsfw: VNCoreMLRequest?,
            swimwear: Set<String>,
            food: Set<String>,
            dogs: Set<String>
        ) -> ImageScores {
            let nsfwScore = nsfw?.results?
                .compactMap { $0 as? VNClassificationObservation }
                .first { $0.identifier == "NSFW" }
                .map { Double($0.confidence) } ?? 0
            let classifications = classify.results?
                .compactMap { $0 as? VNClassificationObservation } ?? []
            let swimwearLabels = classifications.filter { swimwear.contains($0.identifier) }
            let dogLabels = classifications.filter { dogs.contains($0.identifier) }
            let foodLabels = classifications.filter { food.contains($0.identifier) }
            func raw(_ labels: [VNClassificationObservation]) -> Double {
                labels.map { Double($0.confidence) }.max() ?? 0
            }
            func curve(_ labels: [VNClassificationObservation]) -> Double {
                labels.map(Detector.calibratedScore).max() ?? 0
            }
            return ImageScores(
                nsfw: nsfwScore,
                swimwear: raw(swimwearLabels),
                swimwearCalibrated: curve(swimwearLabels),
                dog: raw(dogLabels),
                dogCalibrated: curve(dogLabels),
                food: raw(foodLabels),
                foodCalibrated: curve(foodLabels)
            )
        }

        mutating func merge(_ other: ImageScores) {
            nsfw = max(nsfw, other.nsfw)
            swimwear = max(swimwear, other.swimwear)
            swimwearCalibrated = max(swimwearCalibrated, other.swimwearCalibrated)
            dog = max(dog, other.dog)
            dogCalibrated = max(dogCalibrated, other.dogCalibrated)
            food = max(food, other.food)
            foodCalibrated = max(foodCalibrated, other.foodCalibrated)
        }
    }

    // MARK: - Tiles

    /// Square tiles of the short edge's size at the start, centre and end of
    /// the long edge, in pixel coordinates with the origin at the top left
    /// (`CGImage.cropping`). A frame flatter than `tileAspectMinimum` gets
    /// none: the whole-frame pass already sees it at nearly its own shape.
    static func tileRects(width: Int, height: Int, fineGrid: Bool = true) -> [CGRect] {
        let short = min(width, height)
        let long = max(width, height)
        guard short > 0, CGFloat(long) >= CGFloat(short) * tileAspectMinimum else {
            return []
        }
        let offsets = [0, (long - short) / 2, long - short]
        var rects = offsets.map { offset in
            width >= height
                ? CGRect(x: offset, y: 0, width: short, height: short)
                : CGRect(x: 0, y: offset, width: short, height: short)
        }
        let fine = short / 2
        if fineGrid, fine >= fineTileMinimumSide {
            for x in gridOffsets(length: width, side: fine) {
                for y in gridOffsets(length: height, side: fine) {
                    rects.append(CGRect(x: x, y: y, width: fine, height: fine))
                }
            }
        }
        return rects
    }

    /// "pictures" mode: Vision's salient objects (normalized, origin at the
    /// bottom left) as pixel rectangles with the origin at the top left,
    /// without the too small and the frame-sized, largest first.
    static func pictureRects(_ boxes: [CGRect], width: Int, height: Int) -> [CGRect] {
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let frameArea = frame.width * frame.height
        let rects = boxes.map { box in
            CGRect(
                x: box.minX * frame.width, y: (1 - box.maxY) * frame.height,
                width: box.width * frame.width, height: box.height * frame.height
            ).integral.intersection(frame)
        }
        let kept = rects.filter { rect in
            let area = rect.width * rect.height
            return min(rect.width, rect.height) >= pictureMinimumSide
                && area >= frameArea * pictureMinimumShare
                && area <= frameArea * pictureMaximumShare
        }
        return Array(kept.sorted { $0.width * $0.height > $1.width * $1.height }.prefix(maxPictures))
    }

    /// Evenly spaced offsets of `side`-long tiles that cover `length` end to
    /// end: as few as cover it, at least two, overlapping where needed.
    static func gridOffsets(length: Int, side: Int) -> [Int] {
        guard side > 0, length > side else { return [0] }
        let count = max(2, Int((Double(length) / Double(side)).rounded(.up)))
        let span = length - side
        return (0..<count).map { index in
            Int((Double(span) * Double(index) / Double(count - 1)).rounded())
        }
    }

    // MARK: - SensitiveContentAnalysis

    /// Apple's check counts only for nudity. From iOS 27 its yes also covers gore and
    /// violence, so a yes counts only when `detectedTypes` holds `sexuallyExplicit` (or
    /// names no type at all, as before iOS 27).
    static func countsAsNudity(_ analysis: SCSensitivityAnalysis?) -> Bool {
        guard let analysis, analysis.isSensitive else { return false }
        if #available(iOS 27.0, macOS 27.0, *) {
            let types = analysis.detectedTypes
            return types.isEmpty || types.contains(.sexuallyExplicit)
        }
        return true
    }

    /// Analyzes the images together and blocks up to 2 s in all for their
    /// callbacks; this runs on the serial detection queue. Any sensitive
    /// image counts. Errors count as not sensitive; on a timeout, whatever
    /// has answered so far counts.
    private func sensitiveContent(in images: [CGImage]) -> Bool {
        guard analyzer.analysisPolicy != .disabled else {
            noteSensitiveState("off")
            return false
        }
        let box = SensitiveBox()
        let group = DispatchGroup()
        for image in images {
            group.enter()
            analyzer.analyzeImage(image) { analysis, error in
                box.note(
                    sensitive: Detector.countsAsNudity(analysis),
                    failure: error.map { $0.localizedDescription }
                )
                group.leave()
            }
        }
        if group.wait(timeout: .now() + Detector.sensitiveTimeoutSeconds) == .timedOut {
            noteSensitiveState("timeout")
            return box.get().sensitive
        }
        let result = box.get()
        noteSensitiveState(result.failure.map { "error \($0)" } ?? "on")
        return result.sensitive
    }

    private func noteSensitiveState(_ state: String) {
        guard state != lastSensitiveState else { return }
        lastSensitiveState = state
        CaptureLog.line("sca \(state)")
    }

    // MARK: - Loading

    private static func loadNSFWModel() -> VNCoreMLModel? {
        do {
            // `NSFW` is generated by Xcode from Core/Detection/NSFW.mlmodel.
            let model = try NSFW(configuration: MLModelConfiguration()).model
            return try VNCoreMLModel(for: model)
        } catch {
            CaptureLog.line("nsfw-model-fail \(error.localizedDescription)")
            return nil
        }
    }

    private static func resolveSwimwearIdentifiers() -> Set<String> {
        do {
            let all = try VNClassifyImageRequest().supportedIdentifiers()
            return Set(all.filter { identifier in
                let lowered = identifier.lowercased()
                return swimwearSubstrings.contains { lowered.contains($0) }
            })
        } catch {
            CaptureLog.line("classifier-identifiers-fail \(error.localizedDescription)")
            return []
        }
    }

    /// Dog and breed labels, without hot dogs.
    private static func resolveDogIdentifiers() -> Set<String> {
        guard let all = try? VNClassifyImageRequest().supportedIdentifiers() else { return ["dog"] }
        return Set(all.filter { identifier in
            let lowered = identifier.lowercased()
            return !lowered.contains("hot") && dogSubstrings.contains { lowered.contains($0) }
        })
    }

    private static func resolveFoodIdentifiers() -> Set<String> {
        guard let all = try? VNClassifyImageRequest().supportedIdentifiers() else { return [] }
        return foodLabelNames.intersection(all)
    }

    /// The server's lists (`RemoteTuning.keywords`) where it sends them, else the bundled files.
    static func loadKeywords() -> KeywordLists {
        let remote = CaptureDefaults.remoteTuning.keywords
        return KeywordLists(
            explicit: remote?.explicit ?? loadWords("keywords"),
            context: remote?.context ?? loadWords("keywords-context")
        )
    }

    private static func loadWords(_ resource: String) -> [String] {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            CaptureLog.line("keywords-missing \(resource)")
            return []
        }
        return contents
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    // MARK: - Text matching

    /// The best listed word in `text` or `domain` (`KeywordSupport.match`):
    /// one in the domain first, so a word in the text never hides it.
    static func keywordMatch(in text: String, domain: String?, keywords: KeywordLists) -> KeywordMatch? {
        KeywordSupport.match(text: text, domain: domain, lists: keywords)
    }

    static func domain(in line: String) -> String? {
        guard let range = line.range(of: domainPattern, options: .regularExpression) else {
            return nil
        }
        return String(line[range])
    }
}
