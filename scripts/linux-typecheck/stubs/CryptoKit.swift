@_exported import Foundation
public struct SHA256Digest: Sequence, Hashable, CustomStringConvertible {
    public func makeIterator() -> Array<UInt8>.Iterator { [UInt8]().makeIterator() }
    public var description: String { "" }
}
public enum SHA256 {
    public static func hash<D: DataProtocol>(data: D) -> SHA256Digest { SHA256Digest() }
}
