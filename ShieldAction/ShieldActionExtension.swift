import Foundation
import ManagedSettings

/// Primary button: opens Sunshine, which shows the share prompt when it finds the
/// press (`ShieldStart.takePress`), and learns which app it was (`CoveredApps`).
/// Secondary: closes the blocked app.
final class ShieldActionExtension: ShieldActionDelegate {
    override func handle(
        action: ShieldAction,
        for application: ApplicationToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, app: (try? JSONEncoder().encode(application)) ?? Data(), completionHandler)
    }

    override func handle(
        action: ShieldAction,
        for webDomain: WebDomainToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, app: nil, completionHandler)
    }

    override func handle(
        action: ShieldAction,
        for category: ActivityCategoryToken,
        completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        respond(to: action, app: Data(), completionHandler)
    }

    private func respond(
        to action: ShieldAction,
        app: Data?,
        _ completionHandler: @escaping (ShieldActionResponse) -> Void
    ) {
        guard case .primaryButtonPressed = action else {
            completionHandler(.close)
            return
        }
        ShieldStart.press(app: app)
        completionHandler(.openParentalControlsApp)
    }
}
