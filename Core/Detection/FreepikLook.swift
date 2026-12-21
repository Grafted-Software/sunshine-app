import CoreML
import Foundation
import Vision

/// The installed head (`FreepikHead`), read by the app and the Safari handler from the App Group, where
/// `Stage2ModelStore` puts it beside the models. Kept in memory for its version (about 1.6 MB).
enum FreepikHeadFile {
    private static let lock = NSLock()
    private static var loaded: (version: String, head: FreepikHead?)?

    static func current() -> FreepikHead? {
        lock.lock()
        defer { lock.unlock() }
        guard let version = CaptureDefaults.stage2ModelVersion(.freepikHead) else {
            loaded = nil
            return nil
        }
        if let loaded, loaded.version == version {
            return loaded.head
        }
        let url = SoulairVisionModel.directory()?.appendingPathComponent(name(version))
        let head = url.flatMap { try? Data(contentsOf: $0) }.flatMap(FreepikHead.init(data:))
        if head == nil {
            CaptureLog.line("head-load-failed \(version)")
        }
        loaded = (version: version, head: head)
        return head
    }

    static func name(_ version: String) -> String { "\(Stage2Model.freepikHead.modelName)-\(version).head" }
}

/// What one stage 2 prediction gave: the classes' probabilities and, from a Freepik that outputs its features, those.
enum Stage2Output {
    /// Freepik's classes, in the order its feature version outputs them.
    static let freepikLabels = ["neutral", "low", "medium", "high"]

    /// Reads either kind of model: a classifier (`VNClassificationObservation`), or the Freepik with a second output
    /// (`probs`, its four probabilities, and `features`; `scripts/export-freepik-features-coreml.py`).
    static func read(_ observations: [VNObservation]) -> (probabilities: [String: Double], features: [Float]?) {
        var probabilities: [String: Double] = [:]
        var features: [Float]?
        for observation in observations {
            if let label = observation as? VNClassificationObservation {
                probabilities[label.identifier] = Double(label.confidence)
            } else if let output = observation as? VNCoreMLFeatureValueObservation,
                      let array = output.featureValue.multiArrayValue {
                if output.featureName == "features" {
                    features = (0..<array.count).map { array[$0].floatValue }
                } else if output.featureName == "probs", array.count == freepikLabels.count {
                    for (index, label) in freepikLabels.enumerated() {
                        probabilities[label] = array[index].doubleValue
                    }
                }
            }
        }
        return (probabilities, features)
    }
}

/// The head's side of a scored capture, for the log and the upload: what Freepik said about the picture it judged.
struct FreepikLook {
    /// In pixel coordinates; nil for the whole picture.
    let crop: CGRect?
    /// Freepik's neutral, low, medium and high.
    let scale: [Double]
    /// The head's six probabilities; nil without a head or without features.
    let rungs: [Double]?

    /// The upload's fields, as Windows names them (`core::scan::looked_meta`).
    static func meta(marqo: Double?, look: FreepikLook?, verdict: FreepikHead.Verdict?) -> [String: FlaggedUploadValue] {
        var meta: [String: FlaggedUploadValue] = [:]
        if let marqo {
            meta["marqo"] = .number(marqo)
        }
        if let look {
            meta["stage2"] = .string(look.scale.map(FreepikHead.format).joined(separator: "/"))
        }
        if let verdict {
            meta["head_rungs"] = .string(verdict.rungsDescription)
            meta["head_score"] = .number(verdict.score)
            meta["head_cut"] = .number(verdict.cut)
            meta["head_says"] = .string(verdict.outcome.rawValue)
        }
        return meta
    }
}
