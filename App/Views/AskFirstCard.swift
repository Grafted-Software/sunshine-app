import SwiftUI

/// Developer → Fewer steps to share (Dec 22): ask first (`AskFirst`) with its live
/// state, and the switch that puts Apple's share card away. For the on-device tests;
/// every change and event is logged (`scripts/lock-log-summary.py`).
struct AskFirstCard: View {
    @Environment(ScreenCaptureManager.self) private var manager

    @State private var askFirst = AskFirst.isOn
    @State private var blockMinutes = AskFirst.blockMinutes
    @State private var closePicker = CaptureDefaults.developerClosePicker

    var body: some View {
        DevCard(title: "Fewer steps to share", systemImage: "hand.tap") {
            DevSetting(note: "The apps with a ✓ in Quick-Start Sunshine are blocked only after a skipped or ended share, as the shortcut asks when one opens. The others are blocked whenever you don't share, and so are all of them after a minute or less of use it didn't ask about, until it asks again. Default: on.") {
                Toggle("Ask first, block if skipped", isOn: $askFirst)
                    .tint(Theme.sage)
            }
            if askFirst {
                DevSetting(note: "How long the apps stay blocked after a skipped or ended share, from the next one on. Sharing opens them sooner. Once this iPhone has counted time on a block screen, a block lasts while you're on one and ends 90 s after you leave it. Default: 5 min.") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Blocked for")
                        Picker("Blocked for", selection: $blockMinutes) {
                            ForEach(AskFirst.blockChoices, id: \.self) { minutes in
                                Text("\(minutes) min").tag(minutes)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                statusSection
            }
            Divider()
            DevSetting(note: "Closes Apple's share card as soon as sharing is on, so there's nothing to tap away. Turn it off if sharing stops right after it starts. Default: on.") {
                Toggle("Put Apple's share card away", isOn: $closePicker)
                    .tint(Theme.sage)
            }
        }
        .onChange(of: askFirst) { _, on in
            AskFirst.setOn(on)
            AppBlocker.shared.apply(sharingActive: manager.isCapturing)
        }
        .onChange(of: blockMinutes) { _, minutes in
            AskFirst.blockMinutes = minutes
        }
        .onChange(of: closePicker) { _, on in
            CaptureDefaults.developerClosePicker = on
        }
    }

    private var statusSection: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            VStack(alignment: .leading, spacing: 10) {
                DevReadout(title: "Monitored apps", text: Self.stateText)
                DevReadout(
                    title: "The shortcut last asked",
                    text: AskFirst.shortcutSeenAt?.formatted(date: .abbreviated, time: .standard) ?? "not yet"
                )
                DevReadout(title: "Time on a block screen", text: AskFirst.countsBlockScreen ? "counted" : "not counted yet")
                DevReadout(title: "Last event", text: AskFirst.lastLine ?? "none yet")
            }
        }
    }

    private static var stateText: String {
        if LockGrace.sharing { return "open, sharing" }
        if AskFirst.isResting { return "open, \(CoveredApps.tokens.count) of \(AppBlocker.shared.count)" }
        if LockGrace.isActive { return "open while locked" }
        if let end = AskFirst.blockEndsAt {
            return "blocked until \(end.formatted(date: .omitted, time: .shortened))"
        }
        return AskFirst.shortcutSeenAt == nil ? "blocked until the shortcut asks" : "blocked"
    }
}
