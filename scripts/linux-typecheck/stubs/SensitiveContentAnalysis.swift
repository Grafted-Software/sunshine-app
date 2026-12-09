@_exported import CoreGraphics
public enum SCSensitivityAnalysisPolicy: Int { case disabled, simpleInterventions, descriptiveInterventions }
public final class SCSensitivityAnalysis: NSObject {
    public var isSensitive: Bool { false }
    public struct ContentType: Hashable, RawRepresentable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let sexuallyExplicit = ContentType(rawValue: "sexuallyExplicit")
        public static let goreOrViolence = ContentType(rawValue: "goreOrViolence")
    }
    public var detectedTypes: Set<ContentType> { [] }
}
public final class SCSensitivityAnalyzer: NSObject {
    public override init() { super.init() }
    public var analysisPolicy: SCSensitivityAnalysisPolicy { .disabled }
    public func analyzeImage(_ image: CGImage, completionHandler: @escaping (SCSensitivityAnalysis?, Error?) -> Void) {}
    public func analyzeImage(_ image: CGImage) async throws -> SCSensitivityAnalysis { SCSensitivityAnalysis() }
    public func analyzeImage(at fileURL: URL, completionHandler: @escaping (SCSensitivityAnalysis?, Error?) -> Void) {}
}
