// Shims for scripts/linux-typecheck: what the checked files use from files that can't be built on Linux, and what
// Foundation lacks there. Not part of any build.
import CoreML
import Foundation

/// `App/Detection/Stage2ModelStore.swift` (background URLSession downloads).
enum Stage2ModelStore {
    static var directory: URL?
    static func installedModelURL(_ model: Stage2Model) -> URL? { nil }
}

/// Foundation on Linux has no App Groups.
extension FileManager {
    func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? { nil }
}

/// `Core/Capture/ProcessStats.swift` (mach task info, thermal state).
enum ProcessStats {
    struct Sample {
        let cpuSeconds: Double
        let wall: Date
        let footprintMB: Double
    }
    static func sample() -> Sample { Sample(cpuSeconds: 0, wall: Date(), footprintMB: 0) }
    static func cpuPercent(from start: Sample, to end: Sample) -> Int { 0 }
    static var thermalState: String { "nominal" }
    static var lowPowerMode: Bool { false }
}

/// The class Xcode generates from `Core/Detection/NSFW.mlmodel`.
final class NSFW {
    let model = MLModel()
    init(configuration: MLModelConfiguration) throws {}
}

/// Foundation on Linux has no file coordination.
final class NSFileCoordinator {
    struct WritingOptions: OptionSet {
        let rawValue: UInt
        static let forMerging = WritingOptions(rawValue: 1)
        static let forReplacing = WritingOptions(rawValue: 2)
    }
    init(filePresenter: Any?) {}
    func coordinate(writingItemAt url: URL, options: WritingOptions = [], error outError: NSErrorPointer,
                    byAccessor writer: (URL) -> Void) {}
}
typealias NSErrorPointer = UnsafeMutablePointer<NSError?>?

/// Foundation on Linux has no `URLSession.bytes(from:)`.
struct ShimAsyncBytes: AsyncSequence {
    typealias Element = UInt8
    struct AsyncIterator: AsyncIteratorProtocol {
        mutating func next() async throws -> UInt8? { nil }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator() }
}
extension URLSession {
    func bytes(from url: URL) async throws -> (ShimAsyncBytes, URLResponse) {
        (ShimAsyncBytes(), URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
    }
}
