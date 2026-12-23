import Foundation

/// Whether Safari is monitored, and what its setup asks for next. The iPhone's and the Mac's Safari step share it.
/// Safari says whether the extension is on (iOS 26.2), and the extension says the rest from any page it sees: that it
/// may read pages, and whether it may in Private tabs. So one page is all the proof to ask for (Dec 23): until then it
/// took one in a regular and one in a Private tab, and no app can open a Private tab.
struct SafariSetup: Equatable {
    enum Step {
        /// Sunshine's page in Safari's settings, where the three switches are.
        case turnOn
        /// A page in Safari, for the extension to see.
        case check
        case done
    }

    /// One switch, as far as it's known.
    enum Mark {
        case unknown, on, off
    }

    /// Safari's own answer: the extension is on. Nil when Safari can't say.
    var isOn: Bool?
    /// The extension's last page, in any tab.
    var seenAt: Date?
    /// Allow in Private Browsing, as the extension last said. Nil until it has.
    var inPrivate: Bool?
    /// When this setup began: only a page seen since proves anything.
    var startedAt: Date?
    /// When the user was last sent to Safari's settings, and to the check page.
    var settingsAt: Date?
    var checkedAt: Date?

    private var seesPages: Bool {
        guard let seenAt, let startedAt else { return false }
        return seenAt > startedAt
    }

    /// Settings has been open since something was last found off, so it may be on now.
    private var mayBeOn: Bool {
        guard let settingsAt else { return false }
        return settingsAt > (foundOffAt ?? .distantPast)
    }

    /// The last page seen with Private Browsing off, or the last check that saw none.
    private var foundOffAt: Date? {
        [seesPages ? seenAt : nil, checkedAt].compactMap { $0 }.max()
    }

    var next: Step {
        if seesPages && inPrivate != false { return .done }
        if isOn == false { return .turnOn }
        if mayBeOn { return .check }
        return isOn == true && foundOffAt == nil ? .check : .turnOn
    }

    // MARK: The three switches, in Settings' order and words

    var allowExtension: Mark {
        isOn == true || seesPages ? .on : .unknown
    }

    var allowInPrivate: Mark {
        guard seesPages, let inPrivate else { return .unknown }
        if inPrivate { return .on }
        return mayBeOn ? .unknown : .off
    }

    var allWebsites: Mark {
        if seesPages { return .on }
        return checkedAt != nil && isOn != false && !mayBeOn ? .off : .unknown
    }

    // MARK: The check page

    /// `/safari-check` on the signed-in server, from its origin as the page says it (content.js). The extension answers
    /// that page alone, so no other can tell that Sunshine is there.
    static func isCheckPage(origin: String, server: URL) -> Bool {
        guard let page = URL(string: origin), let scheme = page.scheme, let host = page.host else { return false }
        return scheme.lowercased() == server.scheme?.lowercased() && host.lowercased() == server.host?.lowercased()
            && port(page) == port(server)
    }

    private static func port(_ url: URL) -> Int? {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }
}
