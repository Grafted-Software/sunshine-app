// Stub modules for scripts/linux-typecheck: just enough of Apple's API surface, written from memory, for a Linux
// type-check of Core, the Safari handler and BlindEval. Not part of any build. They are permissive: a clean check
// here is not a clean Apple build.
@_exported import Foundation
@_exported import FoundationNetworking

public typealias CFData = Data
public typealias CFString = String
public typealias CFDictionary = [CFString: Any]
public typealias CFTypeRef = AnyObject
public typealias OSStatus = Int32

public final class CGColorSpace {
    public init() {}
    public init?(name: CFString) {}
    public static let sRGB: CFString = "sRGB"
}
public final class CGColor {
    public init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public init(gray: CGFloat, alpha: CGFloat) {}
}
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace() }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace() }

public enum CGImageAlphaInfo: UInt32 {
    case none = 0, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly
}
public struct CGBitmapInfo: OptionSet {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let byteOrder32Little = CGBitmapInfo(rawValue: 2 << 12)
    public static let byteOrder32Big = CGBitmapInfo(rawValue: 4 << 12)
}
public enum CGInterpolationQuality: Int32 { case `default`, none, low, medium, high }

public enum CGColorRenderingIntent: Int32 { case defaultIntent }
public final class CGDataProvider {
    public init?(data: CFData) {}
}

public final class CGImage {
    init() {}
    public init?(width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int, space: CGColorSpace,
                 bitmapInfo: CGBitmapInfo, provider: CGDataProvider, decode: UnsafePointer<CGFloat>?,
                 shouldInterpolate: Bool, intent: CGColorRenderingIntent) {}
    public var width: Int { 0 }
    public var height: Int { 0 }
    public func cropping(to rect: CGRect) -> CGImage? { nil }
}

public final class CGContext {
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
                 space: CGColorSpace, bitmapInfo: UInt32) {}
    public var data: UnsafeMutableRawPointer? { nil }
    public var interpolationQuality: CGInterpolationQuality = .default
    public func makeImage() -> CGImage? { nil }
    public func draw(_ image: CGImage, in rect: CGRect) {}
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public func setFillColor(gray: CGFloat, alpha: CGFloat) {}
    public func setFillColor(_ color: CGColor) {}
    public func fill(_ rect: CGRect) {}
}

/// Foundation on Linux has no autorelease pools.
public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result { try body() }
