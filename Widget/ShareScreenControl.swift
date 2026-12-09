import AppIntents
import SwiftUI
import WidgetKit

struct ShareScreenControl: ControlWidget {
    static let kind = "com.graftedsoftware.sunshine.share"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ResumeSharingIntent()) {
                Label("Share Screen", systemImage: "circle.fill")
            }
        }
        .displayName("Share Screen")
        .description("Opens the system screen-share consent.")
    }
}
