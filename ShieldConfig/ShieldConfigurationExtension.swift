import ManagedSettings
import ManagedSettingsUI
import UIKit

/// The block screen for every shielded app, category and web domain, in
/// Sunshine's cream and amber. Literal dynamic colors: the extension has no asset catalog.
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {
    override func configuration(shielding application: Application) -> ShieldConfiguration {
        Self.sunshine
    }

    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
        Self.sunshine
    }

    // 1.7.15: logged, because iOS is reported to shield an app's own website along with
    // the app, which Sunshine can't turn off. The domain shows which website was shielded.
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        ShieldStart.log("shield-web category=0 domain=\(webDomain.domain ?? "?")")
        return Self.sunshine
    }

    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration {
        ShieldStart.log("shield-web category=1 domain=\(webDomain.domain ?? "?")")
        return Self.sunshine
    }

    /// Dynamic colors (light, dark) so the text reads in both modes.
    private static func dynamic(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    static var sunshine: ShieldConfiguration {
        let ink = hex(0x1C1A17)
        let background = dynamic(hex(0xFBF7F0), ink)
        let title = dynamic(ink, hex(0xF3EDE3))
        let subtitle = dynamic(hex(0x6E655A), hex(0xA99F92))
        let amber = UIColor(red: 0.910, green: 0.639, blue: 0.239, alpha: 1)
        return ShieldConfiguration(
            backgroundBlurStyle: nil,
            backgroundColor: background,
            icon: UIImage(systemName: "sun.max")?.withTintColor(amber, renderingMode: .alwaysOriginal),
            title: ShieldConfiguration.Label(text: "Monitoring is off", color: title),
            // Start needs a notification; without them, say where to start instead.
            subtitle: ShieldConfiguration.Label(
                text: ShieldStart.notificationsAllowed
                    ? "Start monitoring to open this app."
                    : "Open Sunshine and start monitoring to open this app.",
                color: subtitle
            ),
            primaryButtonLabel: ShieldConfiguration.Label(text: "Start", color: ink),
            primaryButtonBackgroundColor: amber,
            secondaryButtonLabel: ShieldConfiguration.Label(text: "Close", color: title)
        )
    }
}
