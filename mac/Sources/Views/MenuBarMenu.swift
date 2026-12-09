import AppKit
import SwiftUI

/// The menu bar icon's menu: what's happening, the window, and Quit.
struct MenuBarMenu: View {
    @Environment(AuthSession.self) private var auth
    @Environment(ScreenCaptureManager.self) private var manager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Text(status)
            Divider()
            Button("Open Sunshine") {
                NSApp.activate()
                openWindow(id: MacWindow.main)
            }
            .keyboardShortcut("o")
            Divider()
            Button("Quit Sunshine") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .onAppear {
            let open = openWindow
            OpenWindowBridge.shared.open = { id in open(id: id) }
        }
    }

    private var status: String {
        guard auth.isSignedIn else { return "Signed out" }
        guard auth.onboardingComplete else { return "Setup isn't finished" }
        return manager.isCapturing ? "Monitoring on" : "Monitoring off"
    }
}
