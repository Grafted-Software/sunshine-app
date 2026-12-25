import ManagedSettings
import ManagedSettingsUI
import UIKit

/// The block screen for every shielded app, category and web domain, in
/// Sunshine's cream and amber. Literal dynamic colors: the extension has no asset catalog.
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {
    // It can't tell the app that iOS asked for a block screen: Apple sandboxes it, and nothing
    // it wrote to the log or to the App Group's defaults ever arrived (field testing, Dec 22).
    override func configuration(shielding application: Application) -> ShieldConfiguration {
        Self.sunshine(Self.afterStart(application))
    }

    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
        Self.sunshine(Self.afterStart(application))
    }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        Self.sunshine()
    }

    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration {
        Self.sunshine()
    }

    /// What there is to say of the user's shortcut. It runs behind the block screen too, but Sunshine asks nothing until it
    /// has learned the app (`CoveredApps`), and that takes a Start: without a word of it the shortcut looks broken
    /// (field testing, Dec 24).
    private static func afterStart(_ app: Application) -> String {
        switch CoveredApps.shortcut {
        case .missing where isInShortcut(app) || isLearned(app):
            return " The Start Sunshine shortcut hasn't run: check its switch in Shortcuts, under Automation."
        case .turnedOn where isInShortcut(app):
            return " From then on, Sunshine asks right away. If Shortcuts asks for permission, tap Always Allow."
        case .runs where isInShortcut(app) && !isLearned(app):
            return " From then on, Sunshine asks right away."
        default:
            return ""
        }
    }

    /// In the ready-made shortcut. The user may have added the app to theirs, but nothing says so before it's learned.
    private static func isInShortcut(_ app: Application) -> Bool {
        guard let id = app.bundleIdentifier, let list = Bundle.main.url(forResource: "ShortcutApps", withExtension: "txt"),
              let apps = try? String(contentsOf: list, encoding: .utf8) else { return false }
        return apps.contains("\t\(id)\t")
    }

    /// By its name if iOS only gave Sunshine its category.
    private static func isLearned(_ app: Application) -> Bool {
        CoveredApps.apps.contains { name, known in
            known.isPaired && (name == app.localizedDisplayName || known.token != nil && known.token == app.token)
        }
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

    private static func sunshine(_ afterStart: String = "") -> ShieldConfiguration {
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
            subtitle: ShieldConfiguration.Label(text: "Start monitoring to open this app.\(afterStart)", color: subtitle),
            primaryButtonLabel: ShieldConfiguration.Label(text: "Start", color: ink),
            primaryButtonBackgroundColor: amber,
            secondaryButtonLabel: ShieldConfiguration.Label(text: "Close", color: title)
        )
    }
}
