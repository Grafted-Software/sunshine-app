import Combine
@_exported import Foundation
import ManagedSettings
public struct FamilyActivitySelection: Codable, Equatable {
    public var applicationTokens: Set<ApplicationToken> = []
    public var categoryTokens: Set<ActivityCategoryToken> = []
    public var webDomainTokens: Set<WebDomainToken> = []
    public init() {}
    public init(includeEntireCategory: Bool) {}
}
public enum AuthorizationStatus: Int { case notDetermined, denied, approved }
public enum FamilyControlsMember { case child, individual }
public final class AuthorizationCenter: ObservableObject {
    public static let shared = AuthorizationCenter()
    @Published public private(set) var authorizationStatus: AuthorizationStatus = .approved
    public func requestAuthorization(for member: FamilyControlsMember) async throws {}
}
