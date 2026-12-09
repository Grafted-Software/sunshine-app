import ActivityKit
import Foundation

// ponytail: 1.7.4 cleanup. Delete with App/Capture/ResumeActivity.swift.
/// 1.7.2's "tap to share again" Live Activity, removed in 1.7.4. The type
/// stays only so `ResumeActivity.endLeftovers` can find and end an activity
/// an older build started: ActivityKit needs the same attributes type.
struct MonitoringActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var paused: Bool
        var since: Date
    }
}
