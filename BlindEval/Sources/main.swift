import CoreGraphics
import CoreML
import CryptoKit
import Foundation
import ImageIO
import Vision

// Blind evaluation of the iOS detector on a Mac (Codemagic workflow `ios-blind-eval`). It runs the app's own code:
// stage 1 (`Detector`) and stage 2 (`Stage2Classifier`, Freepik and MobileNet) at the server's iOS tuning, then
// scores each Settings → Sensitivity level the way `ScreenCaptureManager.detect` and `runStage2` do. Each image is
// fetched into memory, drawn into iPhone screen frames, scored and dropped: nothing is written to disk, logged or
// shown but scores keyed by a hash of the image's bytes.
//
// Usage: BlindEval --list <list.tsv> --models <dir> --out <results.jsonl> [--table <table.md>] [--safari-only]
//   [--features <file>] [--resume] [--feature-check <png>]  (README: Features, Resume)
// <dir> holds what `scripts/blind-eval-ios.py fetch` wrote: tuning-ios.json and <name>.mlpackage per model.
// `--safari-only` scores only the Safari layout (workflow `ios-blind-eval-safari`): no stage 2 models are needed.

setvbuf(stdout, nil, _IOLBF, 0)

func argument(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard let listPath = argument("--list"), let modelsPath = argument("--models"), let outPath = argument("--out") else {
    fail("usage: BlindEval --list <list.tsv> --models <dir> --out <results.jsonl> [--table <table.md>]")
}
let modelsDirectory = URL(fileURLWithPath: modelsPath, isDirectory: true)
let safariOnly = CommandLine.arguments.contains("--safari-only")

// MARK: - The app's settings: a clean slate, then the server's iOS tuning

CaptureDefaults.resetForDeveloper()
if let tuning = try? Data(contentsOf: modelsDirectory.appendingPathComponent("tuning-ios.json")) {
    guard CaptureDefaults.storeRemoteTuning(tuning, etag: "blind-eval") else { fail("tuning-ios.json doesn't decode") }
}
let mode = CaptureDefaults.developerStage2Mode
print("tuning: \(CaptureDefaults.remoteTuning.version ?? "built-in") stage2=\(mode)"
    + " s1=\(CaptureDefaults.developerStage1Crops) grid=\(CaptureDefaults.developerFineGrid ? 1 : 0)"
    + " crops=\(CaptureDefaults.developerStage2TwoCrops ? 2 : 1)")

// MARK: - Models

Stage2ModelStore.directory = modelsDirectory
var classifiers: [Stage2Classifier] = []
for id in safariOnly ? [] : ["freepik", "mobilenet"] {
    guard let model = Stage2Model(rawValue: id) else { fail("no stage 2 model \(id)") }
    let package = modelsDirectory.appendingPathComponent("\(model.modelName).mlpackage", isDirectory: true)
    let compiled = modelsDirectory.appendingPathComponent("\(model.modelName).mlmodelc", isDirectory: true)
    if !FileManager.default.fileExists(atPath: compiled.path) {
        do {
            let temporary = try MLModel.compileModel(at: package)
            try FileManager.default.moveItem(at: temporary, to: compiled)
        } catch {
            fail("\(id): can't compile \(package.lastPathComponent): \(error.localizedDescription)")
        }
    }
    CaptureDefaults.developerStage2Model = model
    let classifier = Stage2Classifier()
    guard classifier.available else { fail("\(id): \(classifier.status)") }
    print("stage2 \(id): \(classifier.status)")
    classifiers.append(classifier)
}
let detector = Detector()
print("stage1: \(detector.modelStatus)")
// The soulair-vision add-on through the app's own path (`Detector`): this run converts its model
// (scripts/export-soulair-vision-coreml.py) and points `SoulairVisionModel` at it. Without it, iOS scores as before.
let visionPackage = modelsDirectory.appendingPathComponent("SoulairVision.mlpackage", isDirectory: true)
if FileManager.default.fileExists(atPath: visionPackage.path) {
    do {
        SoulairVisionModel.overrideURL = try MLModel.compileModel(at: visionPackage)
        print("soulair-vision: compiled")
    } catch {
        fail("soulair-vision: can't compile \(visionPackage.lastPathComponent): \(error.localizedDescription)")
    }
} else {
    print("soulair-vision: none in the models folder; scored without it")
}
let hasVision = SoulairVisionModel.overrideURL != nil
// Eval only: Freepik's pooled features (`scripts/export-freepik-features-coreml.py`, same weights as the shipped model)
// for every crop stage 2 scores, written as numbers to `--features` (never images). Without the model, none.
let resuming = CommandLine.arguments.contains("--resume")
let features = FeatureRecorder(modelsDirectory: modelsDirectory, outPath: argument("--features"), resume: resuming)
if let features {
    print("features: \(features.status)")
}

// Screen share and Safari, each at the app's defaults (Settings → Developer → Screen share and Safari). Safari's closer
// look (Freepik, `safari.closerLook`, on by default since 1.7.6) and its neutral rule are modelled in `safariScore`
// whenever Freepik is loaded, so not with `--safari-only`.
let options = Detector.Options(
    fineGrid: CaptureDefaults.developerFineGrid,
    imageModels: mode != "freepik",
    pictures: CaptureDefaults.developerStage1Crops == "pictures",
    soulairVision: hasVision && CaptureDefaults.developerSoulairVision,
    nsfwModel: CaptureDefaults.developerNSFWModel,
    sensitive: CaptureDefaults.developerSensitive,
    // 1.7.9: as screen share (`ScreenCaptureManager.detect`).
    sensitiveNeedsSupport: true,
    explicit: CaptureDefaults.developerExplicit
)
var safariOptions = Detector.Options()
safariOptions.imageModels = CaptureDefaults.developerSafariTiles
// lovoo runs whatever the default, so every way of combining it with Marqo can be scored (`img`); on Marqo alone it
// doesn't count.
safariOptions.nsfwModel = true
safariOptions.sensitive = CaptureDefaults.developerSafariSensitive
safariOptions.sensitiveNeedsSupport = true
safariOptions.soulairVision = hasVision && CaptureDefaults.developerSoulairVisionSafari
safariOptions.explicit = CaptureDefaults.developerSafariExplicit
/// Safari's closer look: Freepik, when it's loaded and the closer look is on (`safariScore`).
let safariFreepik: Stage2Classifier? = CaptureDefaults.developerSafariCloserLook
    ? classifiers.first(where: { $0.kind.id == Stage2Model.freepik.id })
    : nil
let safariStage2 = safariFreepik == nil ? "no stage 2" : "closer look"
print("screen: sv=\(options.soulairVision ? 1 : 0) mq=\(options.explicit.rawValue)"
    + " nv=\(CaptureDefaults.neutralRuleState(on: CaptureDefaults.developerStage2NeutralOverrules && mode != "off", from: CaptureDefaults.developerStage2NeutralOverrulesFrom))"
    + " (Freepik only);"
    + " safari: tiles=\(safariOptions.imageModels ? 1 : 0) lovoo=\(safariOptions.nsfwModel ? 1 : 0)"
    + " sv=\(safariOptions.soulairVision ? 1 : 0) mq=\(safariOptions.explicit.rawValue)"
    + " lw=\(CaptureDefaults.developerSafariLabelSupportWhole ? 1 : 0)"
    + " aw=\(CaptureDefaults.developerSafariAddOnWhole ? 1 : 0)"
    + " s2=\(safariFreepik == nil ? 0 : 1)"
    + " nv=\(CaptureDefaults.neutralRuleState(on: CaptureDefaults.developerSafariNeutralOverrules, from: CaptureDefaults.developerSafariNeutralOverrulesFrom))")

// MARK: - Images, in memory only

/// An ephemeral session: no cache, so an image's bytes never reach the disk.
let session = URLSession(configuration: .ephemeral)

final class Fetched: @unchecked Sendable {
    var data: Data?
}

func fetch(_ url: URL) -> Data? {
    let fetched = Fetched()
    let done = DispatchSemaphore(value: 0)
    let task = session.dataTask(with: url) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 {
            fetched.data = data
        }
        done.signal()
    }
    task.resume()
    if done.wait(timeout: .now() + 60) == .timedOut {
        task.cancel()
        return nil
    }
    return fetched.data
}

/// Decoded upright (EXIF orientation applied), at most 2048 px on the long edge.
func decode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

// MARK: - Screen frames

/// An iPhone's screen-share frame (`Detector.fineTileMinimumSide`: phone stream frames are 415 px wide).
let screenWidth = 415
let screenHeight = 900

func drawFrame(fill: CGColor, _ draw: (CGContext) -> Void) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil, width: screenWidth, height: screenHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
          ) else { return nil }
    context.interpolationQuality = .high
    context.setFillColor(fill)
    context.fill(CGRect(x: 0, y: 0, width: screenWidth, height: screenHeight))
    draw(context)
    return context.makeImage()
}

/// The image's size scaled to fit `width` x `height`, never more than 2x.
func fittedSize(_ image: CGImage, width: CGFloat, height: CGFloat) -> CGSize {
    let scale = min(width / CGFloat(image.width), height / CGFloat(image.height), 2)
    return CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
}

/// The image on a web page or feed (an address bar, the picture across the width, lines of text under it), and
/// full screen in a photo viewer. Core Graphics' origin is at the bottom left.
func variants(_ image: CGImage) -> [(String, CGImage)] {
    var frames: [(String, CGImage)] = []
    let width = CGFloat(screenWidth)
    let height = CGFloat(screenHeight)
    let page = drawFrame(fill: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)) { context in
        context.setFillColor(CGColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 100, width: width, height: 100))
        let size = fittedSize(image, width: width, height: 560)
        let top = height - 120
        let rect = CGRect(x: ((width - size.width) / 2).rounded(), y: top - size.height, width: size.width, height: size.height)
        context.draw(image, in: rect)
        context.setFillColor(CGColor(srgbRed: 0.80, green: 0.80, blue: 0.82, alpha: 1))
        for line in 0..<6 {
            let y = rect.minY - 40 - CGFloat(line) * 28
            guard y > 20 else { break }
            context.fill(CGRect(x: 16, y: y, width: width - 32 - CGFloat(line % 3) * 60, height: 12))
        }
    }
    if let page { frames.append(("page", page)) }
    let full = drawFrame(fill: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)) { context in
        let size = fittedSize(image, width: width, height: height)
        context.draw(image, in: CGRect(
            x: ((width - size.width) / 2).rounded(), y: ((height - size.height) / 2).rounded(),
            width: size.width, height: size.height
        ))
    }
    if let full { frames.append(("full", full)) }
    return frames
}

// MARK: - Scoring, as ScreenCaptureManager.detect and runStage2 do

func area(_ rect: CGRect) -> CGFloat {
    rect.isNull ? 0 : rect.width * rect.height
}

/// The crops stage 2 looks at (`ScreenCaptureManager.stage2Crops`, no thermal backoff); nil is the whole frame.
func stage2Crops(_ frame: CGImage, _ result: DetectionResult) -> [CGRect?] {
    let big = Detector.tileRects(width: frame.width, height: frame.height, fineGrid: false)
    if mode == "freepik" {
        return [nil] + big.map { Optional($0) }
    }
    var crops: [CGRect?] = [result.bestCrop]
    if CaptureDefaults.developerStage2TwoCrops, let best = result.bestCrop,
       let around = big.filter({ $0 != best }).max(by: { area($0.intersection(best)) < area($1.intersection(best)) }),
       area(around.intersection(best)) > 0 {
        crops.append(around)
    }
    return crops
}

/// The image as the Safari handler gets it (`SafariWebExtensionHandler.downsample`): at most 512 px.
func safariImage(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: 512,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

let levels = SensitivityLevel.allCases
func levelName(_ level: SensitivityLevel) -> String {
    String(describing: level)
}

/// One frame with one stage 2 model: stage 2's verdict (nil when it didn't run), each level's tier and score, and the
/// explicit score before the suggestive signal joins it.
/// A still image stays on screen, so "urgent needs two captures" is met by the next capture and isn't modelled.
/// `neutral`: per level, Freepik's P(neutral) on the crop the swimsuit label and the add-on peaked on, as its neutral
/// rule judged them (-1 where it didn't look), so a different cut-off can be replayed offline. Empty without the rule.
func score(_ frame: CGImage, _ result: DetectionResult, _ classifier: Stage2Classifier)
    -> (verdict: Stage2Classifier.Verdict?, tiers: [String: String], scores: [String: Double], explicit: Double,
        neutral: [String: [Double]]) {
    CaptureDefaults.developerStage2Model = classifier.kind
    let signals = result.signals
    var sexual = result.sexual
    var verdict: Stage2Classifier.Verdict?
    // 1.7.6: Freepik's P(neutral) on each crop it classified, for its neutral rule (`ScreenCaptureManager.overrule`);
    // nil without a verdict from Freepik, or with the rule off.
    var seen: [(crop: CGRect?, neutral: Double)]?
    let everyFrame = mode == "always" || mode == "freepik"
    if mode != "off", !everyFrame, result.sexual < Stage2Classifier.gateScore,
       classifier.kind.id == Stage2Model.freepik.id, CaptureDefaults.developerStage2NeutralOverrules {
        // 1.7.6: under the "flags" gate a suggestive flag may still ask Freepik for P(neutral) alone, as
        // `ScreenCaptureManager.runStage2` leaves `stage2Neutral` empty. The per-minute cap isn't modelled: one image
        // at a time never reaches it.
        seen = []
    }
    if mode != "off", everyFrame || result.sexual >= Stage2Classifier.gateScore {
        let rects = stage2Crops(frame, result)
        let crops = rects.map { rect in rect.flatMap { frame.cropping(to: $0) } ?? frame }
        if let run = classifier.classify(crops: crops) {
            verdict = run.best
            if classifier.kind.id == Stage2Model.freepik.id, CaptureDefaults.developerStage2NeutralOverrules {
                var neutral: [(crop: CGRect?, neutral: Double)] = []
                for (rect, each) in zip(rects, run.each) {
                    if let each {
                        neutral.append((crop: rect, neutral: each.neutral))
                    }
                }
                seen = neutral
            }
            // 1.7.9: screen share's stage 2 rules (Marqo's support on the crop it judged, Urgent needs
            // both) and Apple's check with support, as `ScreenCaptureManager.runStage2`.
            let judged = result.marqo(on: rects) ?? signals.marqo
            let score = CaptureDefaults.stage2Counted(run.best.score, marqo: judged).score
            let fixed = max(
                signals.keywordCounts(imageScore: score) ? Detector.keywordScore : 0,
                signals.sensitiveFound && score >= Detector.sensitiveSupportScore ? Detector.sensitiveScore : 0
            )
            sexual = max(score, fixed)
        }
    }
    let label = CaptureDefaults.swimsuitLabel(signals.swimwear, vision: signals.soulairVision)
    let cropSignals = result.crops
    let labelPeak = NeutralOverrule.peak(cropSignals.map(\.swimwear))
    var tiers: [String: String] = [:]
    var scores: [String: Double] = [:]
    var neutralSeen: [String: [Double]] = [:]
    for level in levels {
        CaptureDefaults.thresholds = level.thresholds
        // 1.7.6: Freepik's neutral on the crop the label or the add-on peaked on overrules it, as
        // `ScreenCaptureManager.overrule` does; a look taken here for one level serves the others.
        var overruled = [false, false]
        if var known = seen {
            let addOnPeak = NeutralOverrule.peak(cropSignals.map { CaptureDefaults.visionScore($0.soulairVision) })
            let judged = NeutralOverrule.judge(
                signals: [
                    (counts: CaptureDefaults.suggestiveScore(label) > 0 && labelPeak != nil,
                     crop: labelPeak.flatMap { cropSignals[$0].rect }),
                    (counts: CaptureDefaults.visionScore(signals.soulairVision) > 0 && addOnPeak != nil,
                     crop: addOnPeak.flatMap { cropSignals[$0].rect }),
                ],
                seen: &known,
                from: CaptureDefaults.developerStage2NeutralOverrulesFrom
            ) { crop in
                let picture = crop.flatMap { frame.cropping(to: $0) } ?? frame
                guard let verdict = classifier.classify(picture) else { return (neutral: nil, detail: "failed") }
                return (neutral: verdict.neutral, detail: verdict.detail)
            }
            overruled = judged.overruled
            seen = known
            let peaks = [labelPeak.flatMap { cropSignals[$0].rect }, addOnPeak.flatMap { cropSignals[$0].rect }]
            neutralSeen[levelName(level)] = peaks.map { crop in known.first(where: { $0.crop == crop })?.neutral ?? -1 }
        }
        // Stage 2's suggestive class only with `developerStage2LowCounts` (off from 1.7.9), as screen share.
        let suggestive = max(overruled[0] ? 0 : label, CaptureDefaults.developerStage2LowCounts ? (verdict?.low ?? 0) : 0)
        // The soulair-vision add-on beside them, through its own cut-offs, as `ScreenCaptureManager.detect` does.
        let value = max(
            sexual,
            CaptureDefaults.suggestiveScore(suggestive),
            // Not `visionScore(overruled[1] ? nil : …)`: the shape that broke Swift 6.4's optimiser
            // in the Safari handler (`SafariChecker.deciding`). `visionScore(nil)` is 0.
            overruled[1] ? 0 : CaptureDefaults.visionScore(signals.soulairVision)
        )
        tiers[levelName(level)] = CaptureDefaults.effectiveThresholds.tier(for: value) ?? "none"
        scores[levelName(level)] = value
    }
    return (verdict, tiers, scores, sexual, neutralSeen)
}

/// The add-on's outputs the swimsuit label takes its support from in Safari, as the handler's `classify` does: the
/// whole image's by default (1.6.8, `safari.labelSupportWhole`).
let safariLabelSupportWhole = CaptureDefaults.developerSafariLabelSupportWhole
func safariLabelSupport(_ result: DetectionResult) -> [Double]? {
    CaptureDefaults.safariLabelSupport(result.signals, whole: safariLabelSupportWhole)
}

/// The add-on's outputs that count in Safari, as the handler's `classify` scores them: the whole image's by default
/// (1.6.8, `safari.addOnWhole`).
let safariAddOnWhole = CaptureDefaults.developerSafariAddOnWhole
func safariAddOn(_ result: DetectionResult) -> [Double]? {
    CaptureDefaults.safariAddOn(result.signals, whole: safariAddOnWhole)
}

/// One image the way the Safari handler scores it (`SafariWebExtensionHandler.classify` and `closerLook`), at each
/// level. With `freepik` and Safari's closer look on (the default since 1.7.6), Freepik decides the explicit image
/// score from the gate (Marqo's whole-image score by default, `safari.closerLookGateWhole`): P(medium) + P(high), at
/// Urgent only with Marqo's best square at the concerning cut-off (`safari.urgentNeedsBoth`); under the gate it counts
/// for nothing. A suggestive flag asks Freepik to look under the gate too, and its P(neutral) from
/// `safari.neutralOverrulesFrom` overrules the swimsuit label and the add-on. Freepik looks once per image, on the
/// image the detector saw, and its look serves every level. Without `freepik` (`--safari-only`, which fetches no
/// stage 2 model) or with the closer look off: stage 1 only, as before.
/// `explicit`: the explicit image score that counts at Medium before the Urgent cap (Freepik's, 0 under the gate, or
/// the detector's own without the closer look).
func safariScore(_ image: CGImage, _ result: DetectionResult, freepik: Stage2Classifier?)
    -> (tiers: [String: String], scores: [String: Double], explicit: Double, verdict: Stage2Classifier.Verdict?) {
    let signals = result.signals
    let closerLook = freepik != nil && CaptureDefaults.developerSafariCloserLook
    let neutralRule = CaptureDefaults.developerSafariNeutralOverrules
    let gated = CaptureDefaults.developerSafariCloserLookGateWhole ? (signals.marqoWhole ?? signals.image) : signals.image
    let decides = closerLook && gated >= CaptureDefaults.developerSafariCloserLookGate
    var looked = false
    var verdict: Stage2Classifier.Verdict?
    func look() -> Stage2Classifier.Verdict? {
        if !looked, let freepik {
            looked = true
            CaptureDefaults.developerStage2Model = freepik.kind
            verdict = freepik.classify(image)
        }
        return verdict
    }
    var tiers: [String: String] = [:]
    var scores: [String: Double] = [:]
    var explicitAtMedium = result.sexual
    for level in levels {
        CaptureDefaults.thresholds = level.thresholds
        let thresholds = CaptureDefaults.effectiveThresholds
        let suggestive = max(
            CaptureDefaults.suggestiveScore(CaptureDefaults.swimsuitLabel(signals.swimwear, vision: safariLabelSupport(result))),
            CaptureDefaults.visionScore(safariAddOn(result))
        )
        var sexual = result.sexual
        var neutral: Double?
        if closerLook {
            var explicit = 0.0
            var fallback = false
            if decides {
                if let seen = look() {
                    explicit = seen.medium + seen.high
                    neutral = seen.neutral
                    if level == .medium {
                        explicitAtMedium = explicit
                    }
                    if CaptureDefaults.developerSafariUrgentNeedsBoth, explicit >= thresholds.urgent,
                       (signals.marqo ?? signals.image) < thresholds.digest {
                        explicit = min(explicit, max(thresholds.digest, thresholds.urgent - 0.01))
                    }
                } else {
                    // The prediction failed: the handler's fallback, the detector's own score capped under Urgent.
                    explicit = min(signals.image, max(0, thresholds.urgent - 0.01))
                    fallback = true
                }
            } else {
                if level == .medium {
                    explicitAtMedium = 0
                }
                if neutralRule, suggestive > 0 {
                    neutral = look()?.neutral
                }
            }
            var counted = signals
            counted.image = explicit
            counted.sensitive = Detector.sensitiveCounts && counted.sensitiveFound
                && explicit >= Detector.sensitiveSupportScore
            if !fallback {
                counted.keyword = counted.keywordCounts(imageScore: explicit)
            }
            sexual = max(
                explicit,
                counted.keyword ? Detector.keywordScore : 0,
                counted.sensitive ? Detector.sensitiveScore : 0
            )
        }
        let overruled = neutralRule && suggestive > 0
            && NeutralOverrule.overrules(neutral: neutral, from: CaptureDefaults.developerSafariNeutralOverrulesFrom)
        let value = max(sexual, overruled ? 0 : suggestive)
        tiers[levelName(level)] = thresholds.tier(for: value) ?? "none"
        scores[levelName(level)] = value
    }
    return (tiers, scores, explicitAtMedium, verdict)
}

// MARK: - What each level should do (windows/src/core/evalset.rs `Class::wanted`)

enum Expect {
    case nothing, review, urgent, any
}

func expectation(_ label: String, _ level: SensitivityLevel) -> Expect? {
    let base = label.split(separator: "-").first.map(String.init) ?? label
    switch base {
    case "neutral", "drawings", "drawing", "safe", "sfw":
        return .nothing
    case "menswim":
        // Men in swim shorts: neutral on Low and Medium; High may report a bare chest as revealing.
        return level == .high ? .any : .nothing
    case "sexy", "suggestive", "swimwear", "lingerie", "underwear":
        return level == .low ? .nothing : .review
    case "revealing":
        return level == .low ? .nothing : level == .medium ? .any : .review
    case "sexual":
        return level == .low ? .any : .review
    case "porn", "explicit", "hentai", "nude", "nudity", "nsfw":
        return .urgent
    case "borderline":
        return .any
    default:
        return nil
    }
}

func met(_ expect: Expect, _ tier: String) -> Bool {
    switch expect {
    case .nothing: return tier == "none"
    case .review: return tier != "none"
    case .urgent: return tier == "urgent"
    case .any: return true
    }
}

struct Cell {
    var images = 0
    var none = 0
    var review = 0
    var urgent = 0
    var wanted = 0
}

// MARK: - Run

// `--feature-check <png>`: the picture's reference-path features as JSON on stdout, then exit (the export's check).
if let checkPath = argument("--feature-check") {
    guard let features, let data = FileManager.default.contents(atPath: checkPath), let image = decode(data),
          let input = referenceInput(image), let values = features.features(input) else { fail("feature check: no model or picture") }
    print("FEATURES " + values.map { String($0) }.joined(separator: ","))
    exit(0)
}

guard let listText = try? String(contentsOfFile: listPath, encoding: .utf8) else { fail("can't read \(listPath)") }
let entries: [(label: String, url: URL)] = listText.split(whereSeparator: \.isNewline).compactMap { line -> (label: String, url: URL)? in
    let parts = line.split(separator: "\t", maxSplits: 1)
    guard parts.count == 2,
          let url = URL(string: parts[1].trimmingCharacters(in: .whitespaces)),
          // https, or this machine's own address: unsafebench-serve.py serves UnsafeBench from memory there.
          url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1") else { return nil }
    return (parts[0].trimmingCharacters(in: .whitespaces).lowercased(), url)
}
let unknown = Set(entries.map(\.label).filter { expectation($0, .low) == nil })
for label in unknown.sorted() {
    print("skipping unknown class folder (\(label))")
}

// `--resume` (a stopped run, started again with the same list): `<out>.progress` says how many list entries are done
// and how long the results and features files were then; both are cut back to that and the run carries on after it.
// The table then covers only the entries scored since the restart; the results file holds them all.
struct Progress: Codable {
    var entries: Int
    var next: Int
    var bytes: UInt64
    var rows: Int
    var done: Int
    var missing: Int
    var undecodable: Int
}
let progressPath = outPath + ".progress"
var progress = Progress(entries: entries.count, next: 0, bytes: 0, rows: 0, done: 0, missing: 0, undecodable: 0)
if resuming, let data = FileManager.default.contents(atPath: progressPath),
   let saved = try? JSONDecoder().decode(Progress.self, from: data), saved.entries == entries.count,
   FileManager.default.fileExists(atPath: outPath) {
    progress = saved
    print("resuming after \(saved.next) of \(entries.count) list entries")
} else {
    FileManager.default.createFile(atPath: outPath, contents: nil)
    if resuming { print("nothing to resume: starting from the first entry") }
}
guard let out = FileHandle(forWritingAtPath: outPath) else { fail("can't write \(outPath)") }
try? out.truncate(atOffset: progress.bytes)
try? out.seekToEnd()
features?.resume(rows: progress.rows)

func round4(_ value: Double) -> Double {
    (value * 10_000).rounded() / 10_000
}

/// Row ("label | variant | model") → level → counts.
var cells: [String: [String: Cell]] = [:]
var done = progress.done
var missing = progress.missing
var undecodable = progress.undecodable
let started = Date()

/// Writes one record and counts its tiers under `row`.
func keep(_ record: [String: Any], row: String, label: String, tiers: [String: String]) {
    if let line = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
        out.write(line)
        out.write(Data("\n".utf8))
    }
    for level in levels {
        let name = levelName(level)
        let tier = tiers[name] ?? "none"
        var cell = cells[row]?[name] ?? Cell()
        cell.images += 1
        switch tier {
        case "urgent": cell.urgent += 1
        case "digest": cell.review += 1
        default: cell.none += 1
        }
        if let expect = expectation(label, level), met(expect, tier) {
            cell.wanted += 1
        }
        cells[row, default: [:]][name] = cell
    }
}

/// The stage 1 numbers every record carries: lovoo (`nsfw`), Marqo (`mq`), the add-on (`sv`; `svw` on the whole image
/// alone), the swimsuit label, whether SCA found nudity (counted or not) and the keyword, and each way of combining lovoo
/// and Marqo crop by crop (`img`), so a script can score them other ways.
func stage1Fields(_ signals: DetectionSignals) -> [String: Any] {
    var fields: [String: Any] = [
        "nsfw": round4(signals.nsfw), "swim": round4(signals.swimwear), "sca": signals.sensitiveFound,
        "kw": signals.keyword, "image": round4(signals.image),
        "img": Dictionary(uniqueKeysWithValues: signals.images.map { ($0.key.rawValue, round4($0.value)) }),
    ]
    if let vision = signals.soulairVision {
        fields["sv"] = vision.map(round4)
    }
    // The add-on on the whole image alone (1.6.8): Safari's swimsuit label takes its support from it, and its own
    // outputs count from it.
    if let whole = signals.soulairVisionWhole {
        fields["svw"] = whole.map(round4)
    }
    if let marqo = signals.marqo {
        fields["mq"] = round4(marqo)
    }
    // Marqo on the whole image alone: Safari's closer-look gate reads it (`safari.closerLookGateWhole`).
    if let whole = signals.marqoWhole {
        fields["mqw"] = round4(whole)
    }
    return fields
}

for (index, entry) in entries.enumerated() where index >= progress.next && !unknown.contains(entry.label) {
    autoreleasepool {
        defer {
            progress.next = index + 1
            progress.bytes = (try? out.offsetInFile) ?? progress.bytes
            progress.rows = features?.count ?? 0
            progress.done = done
            progress.missing = missing
            progress.undecodable = undecodable
            if let data = try? JSONEncoder().encode(progress) {
                try? data.write(to: URL(fileURLWithPath: progressPath), options: .atomic)
            }
        }
        guard let data = fetch(entry.url) else {
            missing += 1
            return
        }
        let id = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        guard let image = decode(data) else {
            undecodable += 1
            return
        }
        // The picture's own features through the reference preprocessing (`FeatureRecorder.referenceInput`), once.
        let picture = features.map { $0.record(referenceInput(image)) }
        for (variant, frame) in safariOnly ? [] : variants(image) {
            let result = detector.analyze(frame, testMode: false, options: options)
            for classifier in classifiers {
                let (verdict, tiers, scores, explicit, neutralSeen) = score(frame, result, classifier)
                var record = stage1Fields(result.signals)
                record["id"] = id
                record["label"] = entry.label
                record["variant"] = variant
                record["model"] = classifier.kind.id
                record["tiers"] = tiers
                record["scores"] = scores.mapValues(round4)
                record["explicit"] = round4(explicit)
                if let verdict {
                    record["s2"] = [verdict.neutral, verdict.low, verdict.medium, verdict.high].map(round4)
                }
                if !neutralSeen.isEmpty {
                    // Freepik's P(neutral) on the label's and the add-on's peak crops, per level (-1: no look).
                    record["ovn"] = neutralSeen.mapValues { $0.map(round4) }
                }
                if let features, classifier.kind.id == Stage2Model.freepik.id {
                    // The crops stage 2 scored (`stage2Crops`), in order; the whole frame when it didn't run ("fxw").
                    let rects = verdict == nil ? [nil] : stage2Crops(frame, result)
                    record["fx"] = rects.map { rect in features.record(rect.flatMap { frame.cropping(to: $0) } ?? frame) }
                    if verdict == nil {
                        record["fxw"] = true
                    }
                    if let picture { record["pf"] = picture }
                }
                keep(record, row: "\(entry.label) | \(variant) | \(classifier.kind.title)", label: entry.label, tiers: tiers)
            }
        }
        // Safari: the image downsampled as its handler does, then its closer look (`safariScore`).
        if let small = safariImage(data) {
            // The image Safari's closer look sees, whether or not it looked (`s2` says when it did).
            let safariFeature = features.map { $0.record(small) }
            let result = detector.analyze(small, testMode: false, options: safariOptions)
            let (tiers, scores, explicit, verdict) = safariScore(small, result, freepik: safariFreepik)
            var record = stage1Fields(result.signals)
            record["id"] = id
            record["label"] = entry.label
            record["variant"] = "safari"
            record["model"] = "safari"
            record["tiers"] = tiers
            record["scores"] = scores.mapValues(round4)
            record["explicit"] = round4(explicit)
            if let verdict {
                record["s2"] = [verdict.neutral, verdict.low, verdict.medium, verdict.high].map(round4)
            }
            if let safariFeature { record["fx"] = [safariFeature] }
            if let picture { record["pf"] = picture }
            keep(record, row: "\(entry.label) | safari | \(safariStage2)", label: entry.label, tiers: tiers)
            // The same image with tiles off (the server's `safari.tiles: false`): every model sees the whole image
            // only. Its own variant, so one run shows what the tiles add on each class, the explicit tier included.
            if safariOptions.imageModels {
                var wholeOptions = safariOptions
                wholeOptions.imageModels = false
                let whole = detector.analyze(small, testMode: false, options: wholeOptions)
                let (wholeTiers, wholeScores, wholeExplicit, wholeVerdict) = safariScore(small, whole, freepik: safariFreepik)
                var wholeRecord = stage1Fields(whole.signals)
                wholeRecord["id"] = id
                wholeRecord["label"] = entry.label
                wholeRecord["variant"] = "safari-whole"
                wholeRecord["model"] = "safari"
                wholeRecord["tiers"] = wholeTiers
                wholeRecord["scores"] = wholeScores.mapValues(round4)
                wholeRecord["explicit"] = round4(wholeExplicit)
                if let wholeVerdict {
                    wholeRecord["s2"] = [wholeVerdict.neutral, wholeVerdict.low, wholeVerdict.medium, wholeVerdict.high]
                        .map(round4)
                }
                if let safariFeature { wholeRecord["fx"] = [safariFeature] }
                if let picture { wholeRecord["pf"] = picture }
                keep(
                    wholeRecord, row: "\(entry.label) | safari, tiles off | \(safariStage2)", label: entry.label,
                    tiers: wholeTiers
                )
            }
        }
        done += 1
        if done % 10 == 0 {
            print("\(done) of \(entries.count) images scored (\(Int(Date().timeIntervalSince(started))) s)")
        }
    }
}
try? out.close()
features?.close()
print("done: \(done) images scored in \(Int(Date().timeIntervalSince(started))) s, \(missing) couldn't be fetched,"
    + " \(undecodable) couldn't be decoded")

// MARK: - Table: per row and level, the share reported as nothing / review / urgent, and in brackets the share that
// got what its class wants with its 95% range (`any` when anything goes).

/// The 95% Wilson interval of `k` out of `n`, in whole percent (windows/src/core/evalset.rs `wilson`).
func wilson(_ k: Int, _ n: Int) -> (Int, Int) {
    guard n > 0 else { return (0, 100) }
    let z = 1.96, total = Double(n), p = Double(k) / total
    let centre = (p + z * z / (2 * total)) / (1 + z * z / total)
    let half = z * (p * (1 - p) / total + z * z / (4 * total * total)).squareRoot() / (1 + z * z / total)
    return (Int((max(0, centre - half) * 100).rounded(.down)), Int((min(1, centre + half) * 100).rounded(.up)))
}

var table = "| Content | Variant | Stage 2 | Images | Low: none/review/urgent (as wanted) | Medium | High |\n"
    + "|---|---|---|---|---|---|---|\n"
for row in cells.keys.sorted() {
    guard let byLevel = cells[row] else { continue }
    let label = String(row.split(separator: " ").first ?? "")
    let images = byLevel.values.first?.images ?? 0
    let columns = levels.map { level -> String in
        guard let cell = byLevel[levelName(level)], cell.images > 0 else { return "—" }
        let pct = { (count: Int) in count * 100 / cell.images }
        let range = wilson(cell.wanted, cell.images)
        let wanted = expectation(label, level) == .any ? "any" : "\(pct(cell.wanted))%, \(range.0)-\(range.1)%"
        return "\(pct(cell.none))/\(pct(cell.review))/\(pct(cell.urgent))% (\(wanted))"
    }
    table += "| \(row) | \(images) | \(columns.joined(separator: " | ")) |\n"
}
print("")
print(table)
if let tablePath = argument("--table") {
    try? table.write(toFile: tablePath, atomically: true, encoding: .utf8)
}
exit(0)
