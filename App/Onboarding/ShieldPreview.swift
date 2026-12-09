import SwiftUI
import UIKit

/// The block screen as ShieldConfig draws it, scaled down: a full page that fills
/// whatever frame it's given. Its literal dynamic colors match the extension's.
struct ShieldPreview: View {
    var scale: CGFloat = 0.6
    /// The widest the text and Start get (an iPad's page centers them); nil is the full width.
    var contentWidth: CGFloat? = nil

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        // Resolved outside the provider, which may run off the main actor.
        let lightColor = hex(light), darkColor = hex(dark)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor })
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static let backdrop = dynamic(0xFBF7F0, 0x1C1A17)
    private static let title = dynamic(0x1C1A17, 0xF3EDE3)
    private static let subtitle = dynamic(0x6E655A, 0xA99F92)
    private static let amber = Color(red: 0.910, green: 0.639, blue: 0.239)
    private static let ink = Color(red: 0.110, green: 0.102, blue: 0.090)

    var body: some View {
        VStack(spacing: 12 * scale) {
            Spacer(minLength: 0)
            Image(systemName: "sun.max")
                .font(.system(size: 60 * scale))
                .foregroundStyle(Self.amber)
                .padding(.bottom, 8 * scale)
            Text("Monitoring is off")
                .font(.system(size: 24 * scale, weight: .bold))
                .foregroundStyle(Self.title)
            Text("Start monitoring to open this app.")
                .font(.system(size: 16 * scale))
                .foregroundStyle(Self.subtitle)
            Spacer(minLength: 0)
            Text("Start")
                .font(.system(size: 17 * scale, weight: .semibold))
                .foregroundStyle(Self.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15 * scale)
                .background(Self.amber, in: RoundedRectangle(cornerRadius: 14 * scale, style: .continuous))
            Text("Close")
                .font(.system(size: 17 * scale))
                .foregroundStyle(Self.title)
                .padding(.vertical, 8 * scale)
        }
        .frame(maxWidth: contentWidth)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28 * scale)
        .padding(.vertical, 32 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.backdrop)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Block screen preview: Monitoring is off. Start.")
    }
}
