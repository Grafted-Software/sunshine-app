@_exported import Foundation
// Tokens are opaque on the phone. Here one holds a name, so a test can make it.
public struct Token<T>: Codable, Hashable {
    private let name: String
    public init(test name: String) { self.name = name }
}
public struct Application: Hashable {
    public var bundleIdentifier: String?
    public var localizedDisplayName: String?
    public var token: ApplicationToken?
}
public struct ActivityCategory: Hashable {
    public var localizedDisplayName: String?
    public var token: ActivityCategoryToken?
}
public struct WebDomain: Hashable {
    public var domain: String?
    public var token: WebDomainToken?
}
public typealias ApplicationToken = Token<Application>
public typealias ActivityCategoryToken = Token<ActivityCategory>
public typealias WebDomainToken = Token<WebDomain>

public struct ShieldSettings {
    public enum ActivityCategoryPolicy<Activity>: Equatable {
        case none
        case specific(Set<ActivityCategoryToken>, except: Set<Token<Activity>> = Set())
        case all(except: Set<Token<Activity>> = Set())
    }
    public var applications: Set<ApplicationToken>?
    public var applicationCategories: ActivityCategoryPolicy<Application>?
    public var webDomains: Set<WebDomainToken>?
    public var webDomainCategories: ActivityCategoryPolicy<WebDomain>?
}
/// Every store of a name is the same one, as it is between the app and its extensions.
public final class ManagedSettingsStore {
    public struct Name: RawRepresentable, Hashable {
        public let rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }
    }
    private static var shields: [Name: ShieldSettings] = [:]
    private let name: Name
    public init(named name: Name) { self.name = name }
    public var shield: ShieldSettings {
        get { Self.shields[name] ?? ShieldSettings() }
        set { Self.shields[name] = newValue }
    }
}

public enum ShieldAction: Int { case primaryButtonPressed, secondaryButtonPressed }
/// `openParentalControlsApp`: iOS 26.5.
public enum ShieldActionResponse: Int { case none, close, `defer`, openParentalControlsApp }
open class ShieldActionDelegate: NSObject {
    open func handle(action: ShieldAction, for application: ApplicationToken,
                     completionHandler: @escaping (ShieldActionResponse) -> Void) {}
    open func handle(action: ShieldAction, for webDomain: WebDomainToken,
                     completionHandler: @escaping (ShieldActionResponse) -> Void) {}
    open func handle(action: ShieldAction, for category: ActivityCategoryToken,
                     completionHandler: @escaping (ShieldActionResponse) -> Void) {}
}
