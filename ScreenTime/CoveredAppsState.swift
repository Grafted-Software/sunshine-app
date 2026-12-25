import Foundation
import ManagedSettings

/// What Sunshine knows of the user's shortcut and of the apps it asks for, in the App Group on this phone. `CoveredApps.swift`
/// finds it out. Apart from that, because the block screen's extension (ShieldConfig) reads it too and has no use for the
/// other Screen Time frameworks. No log line has a name in it.
enum CoveredApps {
    /// How the user's shortcut has shown itself. Nil until its setup (`QuickStartSteps`), or until it has run.
    enum Shortcut: String {
        /// The user has been to Shortcuts to add it, and then to turn its automation on. Nothing says whether they did
        /// before an app opens.
        case added, turnedOn
        /// It says which app was opened, so it's there and its automation is on.
        case runs
        /// It asks and doesn't say for which app, so no app can be left open: one made by hand, or an older ready-made one.
        case unnamed
        /// It should have run and didn't, so its automation is off, or it's gone: not once since its setup, though an app
        /// was opened (`leftSunshine`), or an app that it asked for was used with nobody asked (`AskFirst.useReached`).
        case missing
    }

    struct App: Codable {
        /// Nil when iOS only gave its category: the shortcut asks for it, but it can't be left open by itself.
        var token: ApplicationToken?
        /// False while the name has come once, or the pair is in doubt.
        var isPaired: Bool
    }

    private static let appsKey = "coveredApps"
    private static let shortcutKey = "coveredAppsShortcut"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.graftedsoftware.sunshine") }

    static var shortcut: Shortcut? {
        get { defaults?.string(forKey: shortcutKey).flatMap(Shortcut.init) }
        set { defaults?.set(newValue?.rawValue, forKey: shortcutKey) }
    }

    /// By the name the shortcut gives.
    static var apps: [String: App] {
        get { defaults?.data(forKey: appsKey).flatMap { try? JSONDecoder().decode([String: App].self, from: $0) } ?? [:] }
        set { defaults?.set(try? JSONEncoder().encode(newValue), forKey: appsKey) }
    }

    /// The chosen apps that can be open between shares.
    static var tokens: Set<ApplicationToken> { Set(apps.values.filter(\.isPaired).compactMap(\.token)) }

    /// The shortcut asks for at least one app.
    static var hasPairs: Bool { apps.values.contains(where: \.isPaired) }
}
