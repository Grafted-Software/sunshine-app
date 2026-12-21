import CoreGraphics
import CoreML
import Foundation
import Vision

/// Stage 2 of screen-share detection: a graded NSFW model on one crop of
/// the frame, either Freepik's (EVA02-Base, 448 px, MIT) or GantMan's
/// MobileNetV2 (224 px, MIT), chosen in Settings → Developer. The model is
/// downloaded from the user's server by `Stage2ModelStore` (a copy in the
/// app bundle, if one is ever shipped, wins); without it `available` is
/// false. Screen share only; the Safari handler has its own optional closer
/// look with Freepik (`SafariStage2`, Nov 10).
final class Stage2Classifier {
    /// Stage 1 score from which the crop goes to stage 2 ("on flags" mode).
    static let gateScore = 0.30
    /// Runs allowed per minute in "on flags" mode. A run took about 100 ms
    /// on an iPad, so this is a cap for runaway video, not a tight budget.
    static let runsPerMinute = 20
    /// While the cap holds, the last verdict stands in for frames it can't
    /// look at, this long. A cooking video that stage 2 called neutral stays
    /// neutral; explicit content it called high stays urgent.
    static let verdictCarrySeconds: TimeInterval = 30

    /// The model's classes on Freepik's scale, as `Stage2Model.classes` maps
    /// them (MobileNet: neutral and drawings neutral, sexy low, porn and
    /// hentai high; it has no medium).
    struct Verdict {
        let neutral: Double
        let low: Double
        let medium: Double
        let high: Double
        let milliseconds: Int
        /// `CaptureDefaults.developerSuggestiveWeight` at the time of the run.
        let suggestiveWeight: Double
        /// The head's six probabilities on this crop (`FreepikHead`); nil without a head, or without the
        /// features it reads (MobileNet, a Freepik that doesn't output them).
        let rungs: [Double]?
        /// The model's own classes for the log: `n/l/m/h` for Freepik,
        /// `mn:n/d/s/p/he` for MobileNet.
        let detail: String

        /// Explicit is medium plus high; suggestive (low) counts at
        /// `suggestiveWeight` (0 by default since Oct 25, as on Windows: it
        /// counts on Medium and High through the suggestive cut-offs instead).
        var score: Double {
            max(medium + high, suggestiveWeight * (low + medium + high))
        }

        var logDescription: String {
            "s2=\(detail) s2score=\(DetectionSignals.format(score)) s2ms=\(milliseconds)"
        }
    }

    /// Which model this classifier runs.
    let kind: Stage2Model
    private let model: VNCoreMLModel?
    /// "loaded", "missing", "failed", or "compiling" states, for the Developer card.
    let status: String

    /// What a loaded classifier depends on: the chosen model, its installed
    /// version and the compute units. When it changes, the manager loads a new one.
    static var configurationKey: String {
        let model = CaptureDefaults.developerStage2Model
        let classes = model.classes.keys.sorted().map { "\($0)=\(model.classes[$0] ?? "")" }.joined(separator: ",")
        return "\(model.rawValue)/\(model.modelName)/\(classes)/\(CaptureDefaults.stage2ModelVersion(model) ?? "none")/\(unitsName)"
    }

    private static var unitsName: String {
        CaptureDefaults.developerStage2NeuralEngineOnly ? "ane" : "all"
    }

    /// Loads the model chosen in Settings → Developer.
    init() {
        let kind = CaptureDefaults.developerStage2Model
        let started = Date()
        let memoryBefore = ProcessStats.sample().footprintMB
        var loaded: VNCoreMLModel?
        var state = "not downloaded"
        do {
            if let url = try Self.compiledModelURL(kind) {
                let configuration = MLModelConfiguration()
                // "ane": Neural Engine and CPU only, to see whether leaving the
                // GPU out saves memory (Settings → Developer).
                configuration.computeUnits = CaptureDefaults.developerStage2NeuralEngineOnly
                    ? .cpuAndNeuralEngine : .all
                let model = try MLModel(contentsOf: url, configuration: configuration)
                let vision = try VNCoreMLModel(for: model)
                // The first prediction ran about 60 ms slower than the rest;
                // doing it here puts that, and the memory it takes, in the load.
                Self.warmUp(vision)
                loaded = vision
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                let memoryAfter = ProcessStats.sample().footprintMB
                state = "loaded in \(ms) ms model=\(kind.rawValue) units=\(Self.unitsName)"
                    + " mem=\(Int(memoryBefore))->\(Int(memoryAfter))MB"
            }
        } catch {
            state = "failed: \(error.localizedDescription)"
        }
        self.kind = kind
        model = loaded
        status = state
        // With no model on disk the store's own state ("downloading 40%", the
        // server's answer) says more; a load or failure replaces it.
        if loaded != nil || state.hasPrefix("failed") {
            CaptureDefaults.setStage2Status(state, kind)
        }
        CaptureLog.line("stage2 \(state)")
    }

    var available: Bool { model != nil }

    /// A model in the bundle (compiled by Xcode, or compiled here once if it
    /// was copied as a resource), else the downloaded one.
    private static func compiledModelURL(_ kind: Stage2Model) throws -> URL? {
        let resourceName = kind.modelName
        if let compiled = Bundle.main.url(forResource: resourceName, withExtension: "mlmodelc") {
            return compiled
        }
        if let downloaded = Stage2ModelStore.installedModelURL(kind) {
            return downloaded
        }
        guard let package = Bundle.main.url(forResource: resourceName, withExtension: "mlpackage") else {
            return nil
        }
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let cached = support.appendingPathComponent("\(resourceName).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        CaptureLog.line("stage2 compiling")
        let compiled = try MLModel.compileModel(at: package)
        try? FileManager.default.removeItem(at: cached)
        try FileManager.default.moveItem(at: compiled, to: cached)
        return cached
    }

    /// One prediction on a plain grey square, result ignored.
    private static func warmUp(_ model: VNCoreMLModel) {
        let side = 448
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else { return }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    }

    /// The best verdict over several crops, with the total time, and each crop's
    /// verdict in the order given (nil where it failed); nil when none ran.
    func classify(crops: [CGImage]) -> (best: Verdict, count: Int, milliseconds: Int, each: [Verdict?])? {
        var best: Verdict?
        var total = 0
        var count = 0
        var each: [Verdict?] = []
        for crop in crops {
            let result = classify(crop)
            each.append(result)
            guard let verdict = result else { continue }
            total += verdict.milliseconds
            count += 1
            if best == nil || verdict.score > best!.score {
                best = verdict
            }
        }
        guard let best else { return nil }
        return (best, count, total, each)
    }

    func classify(_ image: CGImage) -> Verdict? {
        guard let model else { return nil }
        let request = VNCoreMLRequest(model: model)
        // The model was trained with crop mode "squash": the whole crop, no centre cut.
        request.imageCropAndScaleOption = .scaleFill
        let started = Date()
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            CaptureLog.line("stage2-fail \(error.localizedDescription)")
            return nil
        }
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        let output = Stage2Output.read(request.results ?? [])
        let probabilities = output.probabilities
        let rungs = kind == .freepik ? output.features.flatMap { FreepikHeadFile.current()?.rungs($0) } : nil
        // The model's labels onto Freepik's scale, as its definition maps them.
        var scale: [String: Double] = [:]
        for (label, probability) in probabilities {
            if let target = kind.classes[label] {
                scale[target, default: 0] += probability
            }
        }
        let p = { (label: String) in probabilities[label] ?? 0 }
        let f = DetectionSignals.format
        let detail: String
        switch kind.id {
        case "freepik":
            detail = "n\(f(p("neutral")))/l\(f(p("low")))/m\(f(p("medium")))/h\(f(p("high")))"
        case "mobilenet":
            detail = "mn:n\(f(p("neutral")))/d\(f(p("drawings")))/s\(f(p("sexy")))"
                + "/p\(f(p("porn")))/he\(f(p("hentai")))"
        default:
            detail = "\(kind.id):" + probabilities.keys.sorted().map { "\($0)\(f(p($0)))" }.joined(separator: "/")
        }
        return Verdict(
            neutral: scale["neutral"] ?? 0, low: scale["low"] ?? 0,
            medium: scale["medium"] ?? 0, high: scale["high"] ?? 0,
            milliseconds: milliseconds, suggestiveWeight: CaptureDefaults.developerSuggestiveWeight,
            rungs: rungs, detail: detail
        )
    }
}
