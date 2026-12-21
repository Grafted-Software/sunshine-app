import CoreGraphics
import CoreML
import Foundation
import os
import Vision

/// Where Freepik's compiled model is for the Safari handler: the App Group,
/// beside the soulair-vision add-on (`SoulairVisionModel.directory()`). The app
/// installs it there (`Stage2ModelStore`, which also copies an install from
/// before Nov 10 out of the app's own Application Support). The handler is a
/// separate process and reads only the App Group.
enum FreepikModel {
    /// Freepik as the server's tuning defines it, else the built-in one.
    static var definition: Stage2Model {
        Stage2Model(rawValue: Stage2Model.freepik.id) ?? .freepik
    }

    /// The installed version's compiled model in the App Group, when it's there.
    static func installedURL() -> URL? {
        let model = definition
        guard let version = CaptureDefaults.stage2ModelVersion(model), let directory = SoulairVisionModel.directory() else {
            return nil
        }
        let url = directory.appendingPathComponent("\(model.modelName)-\(version).mlmodelc", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// Safari's closer look (Nov 10; Settings → Developer → Safari, on by default from 1.7.6):
/// Freepik's graded model on the whole downsampled image, as screen share's
/// `Stage2Classifier` runs it on a crop (squashed to its square, the model's
/// labels mapped through `Stage2Model.classes`), its explicit score
/// P(medium) + P(high). Loaded on first use with the compute units asked
/// for; a model that failed to load isn't tried again until a new version is
/// installed. Not thread-safe: the handler calls it from its actor.
final class SafariStage2 {
    struct Verdict {
        let neutral: Double
        let low: Double
        let medium: Double
        let high: Double
        let milliseconds: Int
        /// The head's six probabilities (`FreepikHead`); nil without a head or its features.
        let rungs: [Double]?

        /// The explicit score that replaces the image models' (the low class
        /// is logged only; `neutral` can overrule the suggestive signals, 1.7.6).
        var explicit: Double { medium + high }

        var logDescription: String {
            let f = DetectionSignals.format
            return "s2=n\(f(neutral))/l\(f(low))/m\(f(medium))/h\(f(high)) s2score=\(f(explicit)) s2ms=\(milliseconds)"
        }
    }

    enum Outcome {
        case ran(Verdict)
        /// Not downloaded yet, or not in the App Group.
        case missing
        /// The model didn't load, or the prediction failed.
        case failed
    }

    private var loaded: (url: URL, units: String, model: VNCoreMLModel)?
    private var failedURL: URL?

    /// Whether a closer look can be had: the model is installed and hasn't
    /// failed to load.
    var usable: Bool {
        guard let url = FreepikModel.installedURL() else { return false }
        return url != failedURL
    }

    /// Why a closer look can't be had, for the log: "missing" or "failed".
    var unusableReason: String {
        FreepikModel.installedURL() == nil ? "missing" : "failed"
    }

    /// Freepik on `image`. `units` is "cpu" or "all"; `release` frees the
    /// model once the prediction is done.
    func look(at image: CGImage, units: String, release: Bool) -> Outcome {
        guard let url = FreepikModel.installedURL() else {
            self.release()
            return .missing
        }
        guard let model = loadedModel(at: url, units: units) else { return .failed }
        // Its own pool, so what the prediction autoreleased is gone before a release is measured.
        let verdict = autoreleasepool { classify(image, model: model) }
        if release {
            self.release()
        }
        guard let verdict else { return .failed }
        return .ran(verdict)
    }

    /// Frees the model, if one is loaded.
    func release() {
        guard loaded != nil else { return }
        let before = Self.footprint()
        loaded = nil
        CaptureLog.line("safari-stage2 released mem=\(before)->\(Self.footprint())MB")
    }

    /// The loaded model when it's this URL with these units, else a new load.
    private func loadedModel(at url: URL, units: String) -> VNCoreMLModel? {
        if let loaded, loaded.url == url, loaded.units == units {
            return loaded.model
        }
        // A new version or other units: the old model goes first.
        release()
        guard failedURL != url else { return nil }
        let started = Date()
        let before = Self.footprint()
        do {
            let configuration = MLModelConfiguration()
            // CPU by default: iOS 27 counts Neural Engine memory against the process.
            configuration.computeUnits = units == "all" ? .all : .cpuOnly
            let vision = try VNCoreMLModel(for: MLModel(contentsOf: url, configuration: configuration))
            loaded = (url: url, units: units, model: vision)
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            CaptureLog.line("safari-stage2 loaded in \(milliseconds) ms units=\(units)"
                + " mem=\(before)->\(Self.footprint())MB avail=\(Self.availableMB())MB")
            return vision
        } catch {
            failedURL = url
            loaded = nil
            CaptureLog.line("safari-stage2 load-failed \(error.localizedDescription)")
            return nil
        }
    }

    private func classify(_ image: CGImage, model: VNCoreMLModel) -> Verdict? {
        let request = VNCoreMLRequest(model: model)
        // Trained with crop mode "squash": the whole image, no centre cut.
        request.imageCropAndScaleOption = .scaleFill
        let started = Date()
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            CaptureLog.line("safari-stage2 failed \(error.localizedDescription)")
            return nil
        }
        let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
        let classes = FreepikModel.definition.classes
        var scale: [String: Double] = [:]
        let output = Stage2Output.read(request.results ?? [])
        for (label, probability) in output.probabilities {
            if let target = classes[label] {
                scale[target, default: 0] += probability
            }
        }
        guard !scale.isEmpty else {
            CaptureLog.line("safari-stage2 failed no classes")
            return nil
        }
        return Verdict(
            neutral: scale["neutral"] ?? 0, low: scale["low"] ?? 0,
            medium: scale["medium"] ?? 0, high: scale["high"] ?? 0,
            milliseconds: milliseconds, rungs: output.features.flatMap { FreepikHeadFile.current()?.rungs($0) }
        )
    }

    private static func footprint() -> Int {
        Int(ProcessStats.sample().footprintMB)
    }

    /// What iOS still allows this process, in MB; 0 where it can't say (a Mac).
    static func availableMB() -> Int {
        #if os(iOS)
        return Int(os_proc_available_memory() / 1_048_576)
        #else
        return 0
        #endif
    }
}
