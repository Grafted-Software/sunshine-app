@_exported import Foundation
import ManagedSettings
public struct DeviceActivityName: RawRepresentable, Hashable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(rawValue: String) { self.rawValue = rawValue }
}
public struct DeviceActivitySchedule: Equatable {
    public let intervalStart: DateComponents
    public let intervalEnd: DateComponents
    public let repeats: Bool
    public let warningTime: DateComponents?
    public init(intervalStart: DateComponents, intervalEnd: DateComponents, repeats: Bool, warningTime: DateComponents? = nil) {
        self.intervalStart = intervalStart
        self.intervalEnd = intervalEnd
        self.repeats = repeats
        self.warningTime = warningTime
    }
}
public struct DeviceActivityEvent: Equatable {
    public struct Name: RawRepresentable, Hashable {
        public let rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }
    }
    public let applications: Set<ApplicationToken>
    public let categories: Set<ActivityCategoryToken>
    public let webDomains: Set<WebDomainToken>
    public let threshold: DateComponents
    public let includesPastActivity: Bool
    public init(applications: Set<ApplicationToken> = [], categories: Set<ActivityCategoryToken> = [],
                webDomains: Set<WebDomainToken> = [], threshold: DateComponents, includesPastActivity: Bool = false) {
        self.applications = applications
        self.categories = categories
        self.webDomains = webDomains
        self.threshold = threshold
        self.includesPastActivity = includesPastActivity
    }
}
open class DeviceActivityMonitor: NSObject {
    open func intervalDidStart(for activity: DeviceActivityName) {}
    open func intervalDidEnd(for activity: DeviceActivityName) {}
    open func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {}
}
/// Keeps what is monitored and refuses what iOS refuses. When an interval ends or an event is reached is up to the
/// test that runs (`tests/AskFirst`), which has the clock and follows the starts and stops.
public final class DeviceActivityCenter {
    public enum MonitoringError: Error {
        case excessiveActivities, intervalTooLong, intervalTooShort, invalidDateComponents, unauthorized
    }
    public private(set) static var schedules: [DeviceActivityName: DeviceActivitySchedule] = [:]
    public static var didStart: ((DeviceActivityName, DeviceActivitySchedule, [DeviceActivityEvent.Name: DeviceActivityEvent]) -> Void)?
    public static var didStop: ((DeviceActivityName) -> Void)?
    /// Activities the test wants refused, and whether events shorter than a minute are.
    public static var refused: Set<DeviceActivityName> = []
    public static var refusesShortEvents = false

    public init() {}
    public var activities: [DeviceActivityName] { Array(Self.schedules.keys) }

    public func startMonitoring(_ activity: DeviceActivityName, during schedule: DeviceActivitySchedule,
                                events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]) throws {
        func seconds(_ time: DateComponents) -> Int { (time.hour ?? 0) * 3600 + (time.minute ?? 0) * 60 + (time.second ?? 0) }
        var length = seconds(schedule.intervalEnd) - seconds(schedule.intervalStart)
        if length < 0 { length += 24 * 3600 }
        guard length >= 15 * 60 else { throw MonitoringError.intervalTooShort }
        stopMonitoring([activity])
        guard Self.schedules.count < 20, !Self.refused.contains(activity) else { throw MonitoringError.excessiveActivities }
        if Self.refusesShortEvents, events.values.contains(where: { seconds($0.threshold) < 60 }) { throw MonitoringError.invalidDateComponents }
        Self.schedules[activity] = schedule
        Self.didStart?(activity, schedule, events)
    }

    /// No names: every activity, as Apple's.
    public func stopMonitoring(_ activities: [DeviceActivityName] = []) {
        for activity in activities.isEmpty ? self.activities : activities where Self.schedules[activity] != nil {
            Self.schedules[activity] = nil
            Self.didStop?(activity)
        }
    }
}
