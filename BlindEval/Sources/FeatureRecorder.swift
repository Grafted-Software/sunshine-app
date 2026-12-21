import CoreGraphics
import CoreML
import Foundation
import Vision

/// Eval only: Freepik's 768 pooled features (`FreepikFeatures.mlpackage`, made by
/// `scripts/export-freepik-features-coreml.py` from the shipped stage 2 model's weights) for each crop BlindEval's stage
/// 2 scores. Each call appends one row of 768 float16 numbers, little-endian, to the `--features` file and returns its
/// row number, which the result records carry (`fx`, `pf`). Numbers only: no image is written.
final class FeatureRecorder {
    static let width = 768
    private let model: VNCoreMLModel
    private let out: FileHandle
    private var rows = 0
    let status: String

    /// Nil without `FreepikFeatures.mlpackage` in the models folder or without an output path.
    init?(modelsDirectory: URL, outPath: String?, resume: Bool = false) {
        let package = modelsDirectory.appendingPathComponent("FreepikFeatures.mlpackage", isDirectory: true)
        guard FileManager.default.fileExists(atPath: package.path) else { return nil }
        let path = outPath ?? "/dev/null"
        do {
            let compiled = try MLModel.compileModel(at: package)
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all
            model = try VNCoreMLModel(for: MLModel(contentsOf: compiled, configuration: configuration))
        } catch {
            FileHandle.standardError.write(Data("features: can't load the model: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        if !resume || !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else {
            FileHandle.standardError.write(Data("features: can't write \(path)\n".utf8))
            exit(1)
        }
        out = handle
        status = "recording to \(outPath == nil ? "nowhere" : URL(fileURLWithPath: path).lastPathComponent)"
    }

    /// The features of one picture, as the shipped stage 2 model sees it (`Stage2Classifier.classify`: Vision, squashed).
    func features(_ image: CGImage) -> [Float]? {
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let observations = request.results?.compactMap { $0 as? VNCoreMLFeatureValueObservation } ?? []
        guard let array = observations.first(where: { $0.featureName == "features" })?.featureValue.multiArrayValue,
              array.count == Self.width else { return nil }
        return (0..<Self.width).map { array[$0].floatValue }
    }

    /// Records one picture's features; its row number, or -1 when the model failed.
    func record(_ image: CGImage?) -> Int {
        guard let image, let values = features(image) else { return -1 }
        var halves = values.map { Float16($0).bitPattern.littleEndian }
        out.write(Data(bytes: &halves, count: halves.count * 2))
        rows += 1
        return rows - 1
    }

    /// The rows written so far.
    var count: Int { rows }

    /// Carries on after a stopped run: keeps the first `rows` rows, drops any half-written tail, appends after them.
    func resume(rows kept: Int) {
        try? out.truncate(atOffset: UInt64(kept * Self.width * 2))
        try? out.seekToEnd()
        rows = kept
    }

    func close() {
        try? out.close()
    }
}

/// A reference preprocessing (the Windows scan's 384 model input, enlarged to 448), up to the model's 448 input: at most 672 px on the long edge (Core
/// Graphics' high-quality scaling stands in for PIL's bilinear thumbnail), then 2x2 averaging while the long edge
/// halved is still at least 384, a 384 x 384 bilinear squash (half-pixel centres, edges clamped, no antialias), then
/// bilinear to 448, rounded to 8 bits.
func referenceInput(_ image: CGImage) -> CGImage? {
    var width = image.width, height = image.height
    let long = max(width, height)
    if long > 672 {
        let scale = 672.0 / Double(long)
        width = max(1, Int((Double(width) * scale).rounded()))
        height = max(1, Int((Double(height) * scale).rounded()))
    }
    guard var pixels = rgb(image, width: width, height: height) else { return nil }
    while max(width, height) / 2 >= 384, min(width, height) >= 2 {
        let w = width / 2, h = height / 2
        var half = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let a = pixels[((2 * y) * width + 2 * x) * 3 + c], b = pixels[((2 * y) * width + 2 * x + 1) * 3 + c]
                    let d = pixels[((2 * y + 1) * width + 2 * x) * 3 + c]
                    let e = pixels[((2 * y + 1) * width + 2 * x + 1) * 3 + c]
                    half[(y * w + x) * 3 + c] = (a + b + d + e) / 4
                }
            }
        }
        pixels = half
        width = w
        height = h
    }
    let squashed = bilinear(pixels, width: width, height: height, to: 384, 384)
    let input = bilinear(squashed, width: 384, height: 384, to: 448, 448)
    var bytes = [UInt8](repeating: 255, count: 448 * 448 * 4)
    for i in 0..<(448 * 448) {
        for c in 0..<3 {
            bytes[i * 4 + c] = UInt8(max(0, min(255, input[i * 3 + c].rounded())))
        }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(
        width: 448, height: 448, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 448 * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent
    )
}

/// The image's RGB at `width` x `height`, 0...255, row by row from the top.
private func rgb(_ image: CGImage, width: Int, height: Int) -> [Float]? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          ) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return nil }
    let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
    var out = [Float](repeating: 0, count: width * height * 3)
    for i in 0..<(width * height) {
        for c in 0..<3 {
            out[i * 3 + c] = Float(bytes[i * 4 + c])
        }
    }
    return out
}

/// PyTorch's `interpolate(mode="bilinear", align_corners=False, antialias=False)` on [H, W, 3] floats.
private func bilinear(_ pixels: [Float], width: Int, height: Int, to outWidth: Int, _ outHeight: Int) -> [Float] {
    func taps(_ count: Int, _ outCount: Int) -> [(Int, Int, Float)] {
        let scale = Float(count) / Float(outCount)
        return (0..<outCount).map { i in
            let source = max(scale * (Float(i) + 0.5) - 0.5, 0)
            let low = min(Int(source), count - 1)
            let high = min(low + 1, count - 1)
            return (low, high, source - Float(low))
        }
    }
    let xs = taps(width, outWidth), ys = taps(height, outHeight)
    var out = [Float](repeating: 0, count: outWidth * outHeight * 3)
    for (oy, (y0, y1, fy)) in ys.enumerated() {
        for (ox, (x0, x1, fx)) in xs.enumerated() {
            for c in 0..<3 {
                let top = pixels[(y0 * width + x0) * 3 + c] * (1 - fx) + pixels[(y0 * width + x1) * 3 + c] * fx
                let bottom = pixels[(y1 * width + x0) * 3 + c] * (1 - fx) + pixels[(y1 * width + x1) * 3 + c] * fx
                out[(oy * outWidth + ox) * 3 + c] = top * (1 - fy) + bottom * fy
            }
        }
    }
    return out
}
