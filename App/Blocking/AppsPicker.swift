import FamilyControls
import SwiftUI

extension View {
    /// Setting `isPresented` asks for Screen Time access, then opens Apple's app
    /// picker. Settings and onboarding share it.
    func appsPicker(isPresented: Binding<Bool>) -> some View {
        modifier(AppsPicker(isPresented: isPresented))
    }
}

/// Commits on close only, so a cancelled picker changes nothing. A changed
/// choice turns blocking on (`AppBlocker.choose`).
private struct AppsPicker: ViewModifier {
    @Binding var isPresented: Bool
    @State private var draft = FamilyActivitySelection()
    @State private var picking = false
    private var blocker: AppBlocker { AppBlocker.shared }

    func body(content: Content) -> some View {
        content
            .familyActivityPicker(isPresented: $picking, selection: $draft)
            .onChange(of: isPresented) { _, wanted in
                guard wanted else { return }
                Task {
                    guard await blocker.authorize() else {
                        isPresented = false
                        return
                    }
                    draft = blocker.selection
                    picking = true
                }
            }
            .onChange(of: picking) { _, open in
                guard !open else { return }
                isPresented = false
                blocker.choose(draft)
            }
    }
}
