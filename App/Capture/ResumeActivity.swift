import ActivityKit
import Foundation

// ponytail: 1.7.4 cleanup. Delete with Shared/MonitoringActivity.swift and
// NSSupportsLiveActivities once no phone runs 1.7.2 or 1.7.3.
/// 1.7.2's "tap to share again" Live Activity is gone (1.7.4): it kept a
/// second bubble beside the Dynamic Island for as long as the share ran. On
/// every launch this ends any activity a 1.7.2 or 1.7.3 build left behind, and
/// drops its Developer setting. `NSSupportsLiveActivities` stays on for now,
/// since `Activity.activities` may come back empty without it (LEARNINGS).
enum ResumeActivity {
    private static let enabledKey = "resumeLiveActivity"

    static func endLeftovers() {
        UserDefaults(suiteName: CaptureIDs.defaultsSuite)?.removeObject(forKey: enabledKey)
        let activities = Activity<MonitoringActivityAttributes>.activities
        guard !activities.isEmpty else { return }
        CaptureLog.line("resume-activity end reason=removed count=\(activities.count)")
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
