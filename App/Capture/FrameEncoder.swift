import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Turns a stream sample into a downscaled `CGImage` held only in memory.
final class FrameEncoder {
    private let context = CIContext(options: [
        .cacheIntermediates: false
    ])

    /// Returns the frame scaled to at most `CaptureSampling.longEdgePixels`
    /// on its long edge, or nil when the sample carries no image.
    func encode(_ sampleBuffer: CMSampleBuffer) -> CGImage? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }

        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let sourceWidth = source.extent.width
        let sourceHeight = source.extent.height
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }

        let scale = min(
            1,
            CaptureSampling.longEdgePixels / max(sourceWidth, sourceHeight)
        )
        let width = max(1, Int((sourceWidth * scale).rounded()))
        let height = max(1, Int((sourceHeight * scale).rounded()))
        let scaled = source.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale)
        )
        let outputRect = CGRect(x: 0, y: 0, width: width, height: height)

        return context.createCGImage(scaled, from: outputRect)
    }
}
