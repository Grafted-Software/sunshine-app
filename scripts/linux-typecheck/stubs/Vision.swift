@_exported import CoreGraphics
import CoreML

public struct VNImageOption: Hashable, RawRepresentable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}
public enum VNImageCropAndScaleOption: UInt { case centerCrop, scaleFit, scaleFill }
public enum VNRequestTextRecognitionLevel: Int { case accurate, fast }

open class VNObservation: NSObject {
    open var confidence: Float { 0 }
}
open class VNDetectedObjectObservation: VNObservation {
    open var boundingBox: CGRect { .zero }
}
open class VNRectangleObservation: VNDetectedObjectObservation {}
public final class VNClassificationObservation: VNObservation {
    public var identifier: String { "" }
    public var hasPrecisionRecallCurve: Bool { false }
    public func hasMinimumRecall(_ minimumRecall: Float, forPrecision precision: Float) -> Bool { false }
    public func hasMinimumPrecision(_ minimumPrecision: Float, forRecall recall: Float) -> Bool { false }
}
public final class VNRecognizedText: NSObject {
    public var string: String { "" }
    public var confidence: Float { 0 }
}
public final class VNRecognizedTextObservation: VNRectangleObservation {
    public func topCandidates(_ maxCandidateCount: Int) -> [VNRecognizedText] { [] }
}
public final class VNSaliencyImageObservation: VNObservation {
    public var salientObjects: [VNRectangleObservation]? { nil }
}
public final class VNCoreMLFeatureValueObservation: VNObservation {
    public var featureName: String { "" }
    public var featureValue: MLFeatureValue { MLFeatureValue() }
}

open class VNRequest: NSObject {}
open class VNImageBasedRequest: VNRequest {}
public final class VNClassifyImageRequest: VNImageBasedRequest {
    public override init() { super.init() }
    public func supportedIdentifiers() throws -> [String] { [] }
    public var results: [VNClassificationObservation]? { nil }
}
public final class VNRecognizeTextRequest: VNImageBasedRequest {
    public override init() { super.init() }
    public var recognitionLevel: VNRequestTextRecognitionLevel = .accurate
    public var usesLanguageCorrection = true
    public var recognitionLanguages: [String] = []
    public var results: [VNRecognizedTextObservation]? { nil }
}
public final class VNGenerateObjectnessBasedSaliencyImageRequest: VNImageBasedRequest {
    public override init() { super.init() }
    public var results: [VNSaliencyImageObservation]? { nil }
}
public final class VNCoreMLModel: NSObject {
    public init(for model: MLModel) throws { super.init() }
}
public final class VNCoreMLRequest: VNImageBasedRequest {
    public init(model: VNCoreMLModel) { super.init() }
    public var imageCropAndScaleOption: VNImageCropAndScaleOption = .centerCrop
    public var results: [VNObservation]? { nil }
}
public final class VNImageRequestHandler: NSObject {
    public init(cgImage: CGImage, options: [VNImageOption: Any]) { super.init() }
    public func perform(_ requests: [VNRequest]) throws {}
}
