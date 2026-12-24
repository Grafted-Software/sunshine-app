import FamilyControls
import ManagedSettings
import SwiftUI

/// Page 6 (Dec 23): the shortcut that asks to share when a monitored app opens, which is what lets the apps stay open
/// between shares (`AskFirst`). Skipped when no apps are chosen. Not now leaves them blocked until the user shares, and
/// Settings → Share automation adds it later. Onboarding counts as complete from here (ContentView), so the shortcut can
/// ask before Begin.
struct ShareAutomationPage: View {
    let nav: OnboardingNav
    @State private var shown = ShareAutomationSteps.Shown()

    var body: some View {
        OnboardingPage(nav: nav, title: "Share automation", width: 680) {
            Text("Sunshine asks to share your screen when you open one of your apps. Without this shortcut they stay blocked, out of search and without notifications, until you start sharing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ShareAutomationSteps(shown: $shown, choosesApps: false)
        } footer: {
            if shown.runs || shown.shortcut == .unnamed {
                Button("Continue", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: shown.runs))
            } else {
                Button("Not now", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
        }
    }
}

/// The steps, in onboarding and in Settings → Share automation, where the apps are chosen here too (`choosesApps`).
/// On iOS 27 a shared shortcut brings its automation along, switched off. Its setup page could ask for that switch, but
/// **Add Shortcut** sometimes does nothing there (docs/LEARNINGS.md), so the switch is a step of its own. Popular apps
/// are in the shortcut (`ShieldConfig/ShortcutApps.txt`), and any other is added there. Sunshine can't add the shortcut
/// itself, nor see it: that it's there shows once it runs, and which of the chosen apps it covers once each of them has
/// been opened from its block screen (`CoveredApps`). The steps don't float over Shortcuts, as Safari setup's do over
/// Settings: the window would lie on the very buttons to tap.
struct ShareAutomationSteps: View {
    /// The ready-made shortcut's iCloud link (docs/PROJECT.md, "The ready-made shortcut").
    private static let shortcut = URL(string: "https://www.icloud.com/shortcuts/4b669b95490a442988395178f328fe74")!
    /// Shortcuts' list of automations: a switch for each, and a tap on one leads to its apps. Not `open-shortcut?name=`,
    /// which fails when the shortcut is there twice, as Shortcuts' own Replace leaves it.
    private static let automations = URL(string: "shortcuts://automations")!

    /// What the shortcut has shown so far.
    struct Shown: Equatable {
        let shortcut = CoveredApps.shortcut
        let hasPairs = CoveredApps.hasPairs
        /// The chosen apps that it asks for as soon as they open.
        let apps = CoveredApps.tokens
        let startPressed = CoveredApps.startPressed

        /// It's there and its automation is on.
        var runs: Bool { shortcut == .runs }
        var asks: Bool { runs && hasPairs }
    }

    @Environment(OnboardingFlow.self) private var flow
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Read every second.
    @Binding var shown: Shown
    let choosesApps: Bool

    @State private var picking = false
    /// One app's column, wide enough for most names.
    @ScaledMetric private var appWidth: CGFloat = 120

    private var blocker: AppBlocker { AppBlocker.shared }

    var body: some View {
        let hasApps = blocker.hasApps
        let runs = shown.runs
        // It should be there, so what's left is its switch.
        let isAdded = flow.shortcutOpened || shown.shortcut == .missing
        // An app was opened and it didn't run.
        let isSilent = shown.shortcut == .missing || shown.shortcut == nil && flow.shortcutOpened && shown.startPressed
        // The switch and the try. In Settings the shortcut may have been there for long, so they wait for the apps alone.
        let canGoOn = hasApps && (runs || isAdded || choosesApps)
        let first = choosesApps ? 2 : 1
        VStack(spacing: 16) {
            if choosesApps {
                StepCard(number: 1, title: "Choose the apps to monitor", done: hasApps) {
                    if hasApps {
                        apps
                    }
                    Button(hasApps ? "Change apps" : "Choose apps") {
                        picking = true
                    }
                    .buttonStyle(SunButtonStyle(prominent: !hasApps, compact: true))
                }
            }
            StepCard(number: first, title: "Add the shortcut", done: runs, waits: !hasApps) {
                if runs {
                    detail("Before you add it again, delete the one you have. Shortcuts keeps both.")
                } else {
                    if shown.shortcut == .unnamed {
                        ErrorText("Your shortcut doesn't tell Sunshine which app was opened, so no app gets a ✓. Delete it in Shortcuts, then add this one.")
                    }
                    StepsList(steps: Self.adding)
                        .font(.subheadline)
                }
                Button("Add to Shortcuts") {
                    openURL(Self.shortcut)
                    flow.shortcutOpened = true
                    CoveredApps.startPressed = false
                }
                .buttonStyle(SunButtonStyle(prominent: hasApps && !runs && !isAdded, compact: runs))
                .disabled(!hasApps)
            }
            StepCard(number: first + 1, title: "Turn on its automation", done: runs, waits: !canGoOn) {
                if !runs {
                    if isSilent {
                        ErrorText("An app was opened and the shortcut didn't run. Is its switch on?")
                    }
                    StepsList(steps: Self.turningOn)
                        .font(.subheadline)
                }
                Button("Open automations") {
                    openURL(Self.automations)
                }
                .buttonStyle(SunButtonStyle(prominent: canGoOn && !runs && isAdded, compact: runs))
                .disabled(!canGoOn)
            }
            StepCard(number: first + 2, title: "Open one of your apps", done: shown.asks, waits: !canGoOn) {
                if !choosesApps {
                    apps
                }
                StepsList(steps: Self.trying)
                    .font(.subheadline)
                detail("Each app does this once, the first time you open it without sharing. After that it has a ✓ here, and Sunshine asks as soon as it opens.")
                if !blocker.selection.categoryTokens.isEmpty {
                    detail("An app chosen with its whole category stays blocked until you share. Choose it by itself to change that.")
                }
                DisclosureGroup("If an app gets no ✓") {
                    StepsList(steps: Self.addingAnApp)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                }
                .font(.subheadline)
            }
        }
        .animation(.smooth, value: shown)
        .animation(.smooth, value: hasApps)
        .sensoryFeedback(.success, trigger: shown) { old, new in new.apps.count > old.apps.count || new.asks && !old.asks }
        .appsPicker(isPresented: $picking)
        .task {
            while !Task.isCancelled {
                shown = Shown()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                shown = Shown()
            }
        }
    }

    /// Icons and names, which only iOS knows, and a ✓ on those the shortcut asks for. Not the websites: an automation
    /// can't cover them.
    private var apps: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: appWidth), alignment: .leading)],
            alignment: .leading,
            spacing: 10
        ) {
            ForEach(Array(blocker.selection.applicationTokens), id: \.self) { app in
                HStack(spacing: 6) {
                    Label(app)
                    if shown.apps.contains(app) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.ink, Theme.sage)
                            .accessibilityLabel("Asks to share")
                    }
                }
            }
            ForEach(Array(blocker.selection.categoryTokens), id: \.self) { category in
                Label(category)
            }
        }
        .lineLimit(1)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// In Shortcuts, from the shortcut's link.
    private static let adding: [StepsList.Step] = [
        .init(icon: "plus", words: "Tap **Add Shortcut**"),
        .init(icon: "arrow.uturn.backward", words: "Reopen **Sunshine**")
    ]
    /// In Shortcuts, in its list of automations. That iOS switches it off is what people miss (field testing).
    private static let turningOn: [StepsList.Step] = [
        .init(icon: "switch.2", words: "iOS adds it switched off. Turn on the switch next to **Start Sunshine**"),
        .init(icon: "arrow.uturn.backward", words: "Reopen **Sunshine**")
    ]
    /// From the Home Screen.
    private static let trying: [StepsList.Step] = [
        .init(icon: "hand.tap", words: "Open the app. If Shortcuts asks for permission, tap **Always Allow**"),
        .init(icon: "sun.max", words: "Tap **Start** on the block screen, and share your screen"),
        .init(icon: "arrow.uturn.backward", words: "Go back to the app")
    ]
    /// From the same list. The editor shows no apps at all right after one is added (iOS 27.2), though they're all there,
    /// and trying to put that right can remove them.
    private static let addingAnApp: [StepsList.Step] = [
        .init(icon: "switch.2", words: "Open automations: **Start Sunshine** should be on"),
        .init(icon: "plus", words: "It covers popular apps. To add yours, tap **Start Sunshine**, then **Edit** and the **+** after the last app"),
        .init(icon: "arrow.uturn.backward", words: "Then go back, even if the list looks empty")
    ]
}
