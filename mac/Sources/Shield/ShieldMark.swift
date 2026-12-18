import AppKit
import SwiftUI

/// The owner's Shield mark in the dune colours (Dec 18): sand-amber shield, cream outline, white sun of 16 rays, each
/// shape's left half a shade lighter than its right. The same shapes as Windows' `core::shield::mark` and
/// `windows/ui/shield.svg`, on a 1000-unit square. `off` greys it out, as the Windows Home card does.
struct ShieldMark: View {
    var off = false

    var body: some View {
        Canvas { context, size in
            // The shield's own box (187.5…812.5 × 125…875), fitted and centred.
            let box = CGRect(x: 187.5, y: 125, width: 625, height: 750)
            let k = min(size.width / box.width, size.height / box.height)
            context.translateBy(x: (size.width - box.width * k) / 2 - box.minX * k, y: (size.height - box.height * k) / 2 - box.minY * k)
            context.scaleBy(x: k, y: k)
            let left = Path(CGRect(x: 0, y: 0, width: 500, height: 1000))
            let outer = SVGPath.parse(ShieldShapes.outer)
            let outline = SVGPath.parse(ShieldShapes.outline)
            let inner = SVGPath.parse(ShieldShapes.inner)
            let top = CGPoint(x: 500, y: 125), bottom = CGPoint(x: 500, y: 875)
            // The whole shield in the right half's colours, then the left half laid over it: two clipped halves side
            // by side leave a hairline seam where their antialiased edges meet (the owner spotted it, Dec 18).
            let layers: [(Path?, (Int, Int), Int, Int)] = [
                (nil, (0xEFB264, 0xC9742A), 0xFBE7C6, 0xEFB869),
                (left, (0xF6C27A, 0xD98636), 0xFFF3DD, 0xF7CB86),
            ]
            for (clip, sand, stroke, fill) in layers {
                var half = context
                if let clip { half.clip(to: clip) }
                half.fill(outer, with: .linearGradient(
                    Gradient(colors: [Color(hex: sand.0), Color(hex: sand.1)]), startPoint: top, endPoint: bottom
                ))
                half.stroke(outline, with: .color(Color(hex: stroke)), style: StrokeStyle(lineWidth: 7, lineJoin: .round))
                half.fill(inner, with: .color(Color(hex: fill)))
            }
            var sun = Path(ellipseIn: CGRect(x: 403, y: 403, width: 194, height: 194))
            for i in 0..<16 {
                let ray = Path(roundedRect: CGRect(x: 490.5, y: 325, width: 19, height: 56), cornerRadius: 9.5)
                let turn = CGAffineTransform(translationX: 500, y: 500)
                    .rotated(by: Double(i) * .pi / 8)
                    .translatedBy(x: -500, y: -500)
                sun.addPath(ray.applying(turn))
            }
            context.fill(sun, with: .color(Color(hex: 0xFFFAF0)))
        }
        .aspectRatio(640.0 / 764.0, contentMode: .fit)
        .saturation(off ? 0 : 1)
        .opacity(off ? 0.5 : 1)
        .animation(.easeOut(duration: 0.2), value: off)
        .accessibilityHidden(true)
    }
}

/// The mark's outlines, as Windows has them (`core::shield::mark`).
enum ShieldShapes {
    static let outer = "M 500 125 C 514 125, 526 135, 548 150 C 618 196, 706 213, 778 216 C 799 217, 812.5 231, 812.5 252 L 812.5 505 C 812.5 676, 682 798, 522 869 C 508 875, 492 875, 478 869 C 318 798, 187.5 676, 187.5 505 L 187.5 252 C 187.5 231, 201 217, 222 216 C 294 213, 382 196, 452 150 C 474 135, 486 125, 500 125 Z"
    static let outline = "M 500 190 C 511 190, 522 197, 540 209 C 600 247, 675 262, 735 266 C 747 267, 754 275, 754 287 L 754 503 C 754 643, 646 745, 514 806 C 505 810, 495 810, 486 806 C 354 745, 246 643, 246 503 L 246 287 C 246 275, 253 267, 265 266 C 325 262, 400 247, 460 209 C 478 197, 489 190, 500 190 Z"
    static let inner = "M 500 222 C 509 222, 519 228, 535 238 C 589 272, 656 286, 710 290 C 720 291, 726 298, 726 308 L 726 502 C 726 626, 629 717, 512 772 C 504 776, 496 776, 488 772 C 371 717, 274 626, 274 502 L 274 308 C 274 298, 280 291, 290 290 C 344 286, 411 272, 465 238 C 481 228, 491 222, 500 222 Z"
}

/// The absolute `M`, `L`, `C` and `Z` commands of an SVG path: what the mark uses.
enum SVGPath {
    static func parse(_ d: String) -> Path {
        var path = Path()
        var command: Character = " "
        var numbers: [CGFloat] = []
        func flush() {
            switch command {
            case "M":
                for (i, p) in stride(from: 0, to: numbers.count - 1, by: 2).enumerated() {
                    let point = CGPoint(x: numbers[p], y: numbers[p + 1])
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            case "L":
                for p in stride(from: 0, to: numbers.count - 1, by: 2) {
                    path.addLine(to: CGPoint(x: numbers[p], y: numbers[p + 1]))
                }
            case "C":
                for p in stride(from: 0, to: numbers.count - 5, by: 6) {
                    path.addCurve(
                        to: CGPoint(x: numbers[p + 4], y: numbers[p + 5]),
                        control1: CGPoint(x: numbers[p], y: numbers[p + 1]),
                        control2: CGPoint(x: numbers[p + 2], y: numbers[p + 3])
                    )
                }
            case "Z", "z":
                path.closeSubpath()
            default:
                break
            }
            numbers = []
        }
        for token in d.replacingOccurrences(of: ",", with: " ").split(separator: " ") {
            if let first = token.first, first.isLetter {
                flush()
                command = first
                if let n = Double(token.dropFirst()) { numbers.append(n) }
            } else if let n = Double(token) {
                numbers.append(n)
            }
        }
        flush()
        return path
    }
}

extension Color {
    /// 0xRRGGBB.
    init(hex: Int, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// The menu bar's Shield (Dec 18, as Windows' tray): the shield with a sun of 8 rays cut out of it, a template image so
/// macOS colours it for the menu bar. Filled while monitoring runs, an outline when it doesn't.
enum MenuBarShield {
    static func image(active: Bool) -> NSImage {
        let size = NSSize(width: 15, height: 18)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // The shield's box (187.5…812.5 × 125…875) to the image, flipped so y runs down as in the SVG.
            let k = min(rect.width / 625, rect.height / 750)
            context.translateBy(x: (rect.width - 625 * k) / 2 - 187.5 * k, y: (rect.height - 750 * k) / 2 - 125 * k)
            context.scaleBy(x: k, y: k)
            let shield = SVGPath.parse(ShieldShapes.outer).cgPath
            var sun = Path(ellipseIn: CGRect(x: 400, y: 395, width: 200, height: 200))
            for i in 0..<8 {
                let ray = Path(roundedRect: CGRect(x: 477, y: 495 - 210, width: 46, height: 88), cornerRadius: 23)
                let turn = CGAffineTransform(translationX: 500, y: 495).rotated(by: Double(i) * .pi / 4)
                    .translatedBy(x: -500, y: -495)
                sun.addPath(ray.applying(turn))
            }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            if active {
                // The sun cut out of the filled shield.
                context.addPath(shield)
                context.fillPath()
                context.setBlendMode(.clear)
                context.addPath(sun.cgPath)
                context.fillPath()
            } else {
                context.setLineWidth(56)
                context.setLineJoin(.round)
                context.addPath(shield)
                context.strokePath()
                context.addPath(sun.cgPath)
                context.fillPath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
