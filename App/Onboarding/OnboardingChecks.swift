import Foundation

enum AppRoute: Hashable {
    case welcome
    case server
    case signIn
    // The guided pages, in `guided` order.
    case howItWorks
    case partner
    case permissions
    case safari
    case blockedApps
    /// Off the guided run since 1.6.0; kept (with `DemoPage`) for later use.
    case demo
    case change
    case home

    /// `.demo` (How to start monitoring) left the run in 1.6.0. Put it back
    /// before `.change` to show it again.
    static let guided: [AppRoute] = [.howItWorks, .partner, .permissions, .safari, .blockedApps, .change]

    /// Place in the onboarding run (Sign in, then `guided`), for the page
    /// slide. Server (Connect to a server) is a step off Sign in, so it slides
    /// in from the right and back out. Nil for the intro and Home, which fade.
    var flowIndex: Int? {
        switch self {
        case .welcome, .home: return nil
        case .signIn: return 0
        case .server: return 1
        default: return AppRoute.guided.firstIndex(of: self).map { $0 + 2 }
        }
    }
}

/// How ContentView swaps one root for the next: onboarding pages slide (forward
/// in from the right, back in from the left); anything touching the intro or
/// Home fades.
enum RouteMotion: Equatable {
    case fade, forward, back

    static func between(_ from: AppRoute, _ to: AppRoute) -> RouteMotion {
        guard let a = from.flowIndex, let b = to.flowIndex, a != b else { return .fade }
        return b > a ? .forward : .back
    }
}

/// Notification permission, reduced to what onboarding shows.
enum NotifState: Equatable {
    case notDetermined, denied, allowed
}

/// One onboarding step's check.
enum StepState: Equatable {
    case done
    case missing
    /// Denied once; only Settings can change it now.
    case needsSettings
}

/// What onboarding verifies, from plain inputs. Pure (Foundation and Core's
/// constants only) so the Linux harness can assert it; `OnboardingFlow`
/// gathers the inputs.
struct OnboardingChecks: Equatable {
    var notification = NotifState.notDetermined
    var screenTimeApproved = false
    var blockedCount = 0
    var blockingEnabled = false
    var scaEnabled = false

    // Written by the Safari extension when it runs on the server's check page (App Group).
    var safariRegularCheckAt: Date?
    var safariPrivateCheckAt: Date?
    /// When this run's Safari page first appeared (App Group, survives relaunch).
    var safariSetupStartedAt: Date?

    // MARK: Permissions (page 3)

    var screenTime: StepState { done(screenTimeApproved) }

    var notifications: StepState {
        switch notification {
        case .allowed: return .done
        case .denied: return .needsSettings
        case .notDetermined: return .missing
        }
    }

    /// Optional.
    var sensitiveContent: StepState { done(scaEnabled) }

    /// Both asks answered yes. Not a gate since 1.7.14: every permission is
    /// optional (App Review 4.5.4, 5.1.1(iv)).
    var permissionsDone: Bool {
        screenTime == .done && notifications == .done
    }

    // MARK: Safari (page 4)

    /// The extension ran on the check page in a regular and a Private tab
    /// after the Safari page first appeared. Until then the page offers Not now.
    var safariDone: Bool { safariProven(since: safariSetupStartedAt) }

    /// Both tab types seen after `since`. Nil never proves anything.
    func safariProven(since start: Date?) -> Bool {
        guard let start, let regular = safariRegularCheckAt, let inPrivate = safariPrivateCheckAt else { return false }
        return regular > start && inPrivate > start
    }

    // MARK: Blocked apps (page 5)

    /// Screen Time access is Permissions' gate, not this page's.
    var apps: StepState {
        done(blockedCount > 0 && blockingEnabled)
    }

    /// At least one app chosen and blocking on. Until then the page offers Not now.
    var blockedAppsDone: Bool { apps == .done }

    private func done(_ ok: Bool) -> StepState {
        ok ? .done : .missing
    }
}
