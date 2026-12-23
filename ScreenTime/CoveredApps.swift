import FamilyControls
import Foundation
import ManagedSettings

/// Which of the chosen apps the user's shortcut asks for (Dec 23, 2026): the ones `AskFirst` leaves open between shares.
///
/// App Monitoring is the only list to keep, but the shortcut can't read it. Screen Time gives a chosen app as a token
/// that never says its name, and the shortcut only gives the name of the app that was opened (Is Screen Shared's App).
/// So Sunshine pairs the two as the apps are used. A chosen app opens on its block screen, and the shortcut names it.
/// Start there leaves its token (`ShieldStart`). After the prompt the user goes back to the app, and the shortcut names
/// it again. From then on the shortcut asks as soon as the app opens. An app that the shortcut doesn't cover never gets
/// that far: it stays blocked until the user shares.
///
/// A wrong pair would leave an app open that nobody is asked about. So a name has to come twice, and a Start on a paired
/// app's block screen that the shortcut hasn't named puts the pair in doubt. `AskFirst.useReached` is behind all of it.
///
/// Compiled into the app, which pairs, and the activity monitor extension, which reads the pairs. They stay in the App
/// Group on this phone, and no log line has a name in it.
enum CoveredApps {
    /// Going back to an app runs the shortcut again, at most 1 s after Sunshine left the screen (field testing, 48
    /// times), and a little later by way of the Home Screen. After this it's another opening.
    private static let returnSeconds: TimeInterval = 10
    /// A name from before a press on a block screen is that app's if it's no older than this.
    private static let recentSeconds: TimeInterval = 20

    private enum Keys {
        static let apps = "coveredApps"
        static let ranAt = "coveredAppsRanAt"
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.com.graftedsoftware.sunshine") }

    private struct App: Codable {
        /// Nil when iOS only gave its category: the shortcut asks for it, but it can't be left open by itself.
        var token: ApplicationToken?
        /// False while the name has come once, or the pair is in doubt.
        var isPaired: Bool
    }

    /// By the name the shortcut gives.
    private static var apps: [String: App] {
        get { defaults?.data(forKey: Keys.apps).flatMap { try? JSONDecoder().decode([String: App].self, from: $0) } ?? [:] }
        set { defaults?.set(try? JSONEncoder().encode(newValue), forKey: Keys.apps) }
    }

    /// Start was pressed on an app's block screen, and the user hasn't been back to the app yet.
    private struct Press {
        let token: ApplicationToken?
        /// What the shortcut called the app that opened last before it, or since.
        var name: String?
        var leftAt: Date?
    }

    // In memory only: Sunshine keeps running from the app's opening to the way back.
    private static var press: Press?
    private static var last: (name: String, at: Date)?

    // MARK: - State

    /// The chosen apps that can be open between shares.
    static var tokens: Set<ApplicationToken> { Set(apps.values.filter(\.isPaired).compactMap(\.token)) }

    /// The shortcut asks for at least one app.
    static var hasPairs: Bool { apps.values.contains(where: \.isPaired) }

    /// When the shortcut last ran as an app opened, so it's there and its automation is on. Nil until then, and again
    /// once ask first finds it missing.
    static var ranAt: Date? {
        get { defaults?.object(forKey: Keys.ranAt) as? Date }
        set { defaults?.set(newValue, forKey: Keys.ranAt) }
    }

    // MARK: - The app

    /// Is Screen Shared: the shortcut ran as `name` was opened, sharing or not. Returns whether it's to ask. The name is
    /// empty if the shortcut found none, and Sunshine's own if Start on the block screen was quicker.
    static func opened(_ name: String) -> Bool {
        let now = Date()
        ranAt = now
        guard !name.isEmpty, name != "Sunshine" else { return false }
        last = (name, now)
        if apps[name]?.isPaired == true {
            // Found missing, and here it is: the block after this share ends by itself again.
            if LockGrace.sharing, AskFirst.shortcutSeenAt == nil { _ = AskFirst.checkIn(canAsk: true) }
            return LockGrace.blockingEnabled
        }
        guard let press, press.leftAt.map({ now.timeIntervalSince($0) < returnSeconds }) ?? true else { return false }
        let again = name == press.name || apps[name].map { $0.token == press.token } == true
        AskFirst.log("app named again=\(again ? 1 : 0) length=\(name.count) left=\(press.leftAt.map { seconds(since: $0) } ?? "no")")
        guard again else {
            // The app's own name, if Start was quicker than the shortcut.
            if press.leftAt == nil { self.press?.name = name }
            apps[name] = App(token: press.token, isPaired: false)
            return false
        }
        self.press = nil
        if let token = press.token { apps = apps.filter { $0.value.token != token } }
        apps[name] = App(token: press.token, isPaired: true)
        // As if it had asked: with no share on, the user has just skipped the prompt, and the block starts here.
        _ = AskFirst.checkIn(canAsk: true)
        AskFirst.applyShields()
        AskFirst.log("app paired open-between-shares=\(tokens.count)")
        return false
    }

    /// Start on an app's block screen has opened Sunshine. `app`: its token as JSON, or empty (`ShieldStart.press`).
    static func pressed(app: Data) {
        let given = try? JSONDecoder().decode(ApplicationToken.self, from: app)
        // Some phones are said to give another token here than in the picker: that one opens nothing.
        let token = given.flatMap { LockGrace.blockedSelection.applicationTokens.contains($0) ? $0 : nil }
        press = nil
        let named = last.flatMap { apps[$0.name]?.isPaired == true ? $0.name : nil }
        let holds = AskFirst.shortcutSeenAt != nil && named.map { apps[$0]?.token == token } == true
        let paired = apps.first { token != nil && $0.value.token == token && $0.value.isPaired }?.key
        AskFirst.log(
            "app pressed token=\(given == nil ? "none" : token == nil ? "unknown" : "chosen") paired=\(paired == nil ? 0 : 1)"
                + " holds=\(holds ? 1 : 0) named=\(last.map { seconds(since: $0.at) } ?? "no")"
        )
        guard !holds else { return }
        // Its automation didn't run, or isn't there for this app: blocked between shares until it's named again.
        if let paired { apps[paired]?.isPaired = false }
        let recent = last.flatMap { Date().timeIntervalSince($0.at) < recentSeconds && apps[$0.name]?.isPaired != true ? $0.name : nil }
        press = Press(token: token, name: recent)
    }

    /// Sunshine is off the screen.
    static func leftSunshine() {
        if press?.leftAt == nil { press?.leftAt = Date() }
    }

    /// Other apps are chosen: those no longer there are forgotten, and of the ones only known by category all, if the
    /// categories changed. Blocking applies the shields next.
    static func chose(_ new: FamilyActivitySelection, insteadOf old: FamilyActivitySelection) {
        apps = apps.filter { app in
            app.value.token.map(new.applicationTokens.contains) ?? (new.categoryTokens == old.categoryTokens)
        }
        press = nil
    }

    /// Developer's reset.
    static func reset() {
        for key in [Keys.apps, Keys.ranAt] { defaults?.removeObject(forKey: key) }
        press = nil
        last = nil
    }

    private static func seconds(since date: Date) -> String { "\(Int(Date().timeIntervalSince(date).rounded()))s" }
}
