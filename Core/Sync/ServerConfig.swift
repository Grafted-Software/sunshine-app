import Foundation

enum ServerMode: String, Codable {
    case managed
    case selfHosted
}

/// The server this device signed in to. Persisted in App Group defaults
/// through `CaptureDefaults.serverConfig`.
struct ServerConfig: Codable, Equatable {
    var mode: ServerMode
    var baseURL: URL

    /// Managed server from the Info.plist key `SunshineManagedURL` (set in project.yml).
    static var managedURL: URL {
        if let string = Bundle.main.object(forInfoDictionaryKey: "SunshineManagedURL") as? String,
           let url = URL(string: string) {
            return url
        }
        return URL(string: "https://sunshine.graftedsoftware.com")!
    }

    /// What the apps show for the managed server: the website's address (Dec 14). The API stays on `managedURL`.
    static let managedDisplayHost = "freesunshine.app"

    /// The address to show for this server: the website for Sunshine's own, the URL for a self-hosted one.
    var displayAddress: String {
        mode == .managed ? Self.managedDisplayHost : baseURL.absoluteString
    }

    /// Where Safari's check page opens (`/safari-check`): the website for Sunshine's own server (Dec 23, the owner's),
    /// which is the same Worker, so Safari shows the address the apps do.
    var pagesURL: URL {
        mode == .managed ? Self.managedPagesURL : baseURL
    }

    static let managedPagesURL = URL(string: "https://freesunshine.app")!

    /// The landing page's policy and help (1.7.13), linked from Settings.
    /// Fixed to the managed site, whatever server is used. `from=app` (1.7.14)
    /// shows the app's view, without Donate or Pricing (App Store 3.1.1).
    static let privacyPolicyURL = URL(string: "https://freesunshine.app/privacy?from=app")!
    static let termsURL = URL(string: "https://freesunshine.app/terms?from=app")!
    static let supportURL = URL(string: "https://freesunshine.app/support?from=app")!

    /// The managed server's address until Nov 16. It still answers, but a
    /// device signed in then is moved to `managedURL` (`migrated`).
    static let oldManagedHost = "soulair.graftedsoftware.com"

    /// A stored managed config on the old address, moved to `managedURL`, so
    /// sync, sign-in and the Safari check page all use the new one. The same
    /// server and database answer both, so the device token still works.
    var migrated: ServerConfig {
        guard mode == .managed, baseURL.host?.lowercased() == Self.oldManagedHost else { return self }
        return ServerConfig(mode: .managed, baseURL: Self.managedURL)
    }
}
