import CoreGraphics

/// A small grayscale picture of the frame, used to skip classification of
/// unchanged screens.
struct FrameHash {
    /// Top share of the frame ignored, so the status-bar clock does not
    /// make every frame look new.
    static let cropTopFraction: CGFloat = 0.06
    /// The frame minus its top 6% is drawn as this many cells a side: about
    /// 13x26 px each on a phone's 414x900 stream.
    static let gridSide = 32

    /// The frame minus its top 6% as `gridSide` x `gridSide` grayscale cells,
    /// row by row. Until Nov 3 this was a 64-bit dHash of the whole screen,
    /// which one small photo appearing on a still page barely moved, so it
    /// waited for the still-screen recheck.
    static func cells(_ image: CGImage) -> [UInt8]? {
        let top = Int((CGFloat(image.height) * cropTopFraction).rounded())
        let cropRect = CGRect(
            x: 0,
            y: top,
            width: image.width,
            height: image.height - top
        )
        let side = gridSide
        guard cropRect.height > 0,
              let cropped = image.cropping(to: cropRect),
              let context = CGContext(
                  data: nil,
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bytesPerRow: side,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
        return Array(UnsafeBufferPointer(start: pixels, count: side * side))
    }

    /// How many cells' brightness moved by more than `delta` (0 to 255).
    static func changedCells(_ a: [UInt8], _ b: [UInt8], delta: Int) -> Int {
        guard a.count == b.count else { return max(a.count, b.count) }
        return zip(a, b).reduce(0) { count, pair in
            abs(Int(pair.0) - Int(pair.1)) > delta ? count + 1 : count
        }
    }
}
