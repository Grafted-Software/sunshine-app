@_exported import Foundation
public enum MLComputeUnits: Int { case cpuOnly, cpuAndGPU, all, cpuAndNeuralEngine }
public final class MLModelConfiguration: NSObject {
    public var computeUnits: MLComputeUnits = .all
}
public final class MLMultiArray: NSObject {
    public var count: Int { 0 }
    public subscript(index: Int) -> NSNumber { NSNumber(value: 0) }
}
public final class MLFeatureValue: NSObject {
    public var multiArrayValue: MLMultiArray? { nil }
}
public final class MLModel: NSObject {
    public convenience init(contentsOf url: URL, configuration: MLModelConfiguration) throws { self.init() }
    public convenience init(contentsOf url: URL) throws { self.init() }
    public class func compileModel(at modelURL: URL) throws -> URL { modelURL }
}
