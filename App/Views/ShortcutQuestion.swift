import SwiftUI

/// Asked once for each app the ready-made shortcut runs for, before its first share prompt
/// (`ScreenCaptureManager.askIfMonitored`): the shortcut covers popular apps, and Screen Time never tells Sunshine which
/// were chosen in App Monitoring. Over the whole app, like the quiet cover it's part of. Settings → Share automation
/// changes the answer.
struct ShortcutQuestion: View {
    let app: String
    /// Whether they monitor it.
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "sun.max.fill")
                .font(.largeTitle)
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Do you monitor \(app)?")
                .font(.title3.weight(.semibold))
            Text("Sunshine then asks to share your screen when you open it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                Button("Yes") { answer(true) }
                    .buttonStyle(SunButtonStyle())
                Button("No") { answer(false) }
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
            .frame(maxWidth: 320)
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sunScreen()
    }
}
