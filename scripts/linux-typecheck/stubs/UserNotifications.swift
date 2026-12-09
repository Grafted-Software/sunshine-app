@_exported import Foundation
open class UNNotificationContent: NSObject {}
public final class UNNotificationSound: NSObject { public static var `default`: UNNotificationSound { UNNotificationSound() } }
public enum UNNotificationInterruptionLevel: UInt { case passive, active, timeSensitive, critical }
public final class UNMutableNotificationContent: UNNotificationContent {
    public var title = ""
    public var subtitle = ""
    public var body = ""
    public var threadIdentifier = ""
    public var categoryIdentifier = ""
    public var userInfo: [AnyHashable: Any] = [:]
    public var sound: UNNotificationSound?
    public var interruptionLevel: UNNotificationInterruptionLevel = .active
}
open class UNNotificationTrigger: NSObject {}
public final class UNNotificationRequest: NSObject {
    public init(identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?) { super.init() }
}
public final class UNUserNotificationCenter: NSObject {
    public class func current() -> UNUserNotificationCenter { UNUserNotificationCenter() }
    public func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: ((Error?) -> Void)? = nil) {}
}
