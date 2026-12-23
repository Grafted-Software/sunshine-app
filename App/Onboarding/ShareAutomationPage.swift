import FamilyControls
import SwiftUI

/// Page 6 (Dec 23): the shortcut that asks to share when a monitored app opens, which is what lets the apps stay open
/// between shares (`AskFirst`). Skipped when no apps are chosen. Not now leaves them blocked until the user shares, and
/// Settings → Share automation adds it later. Onboarding counts as complete from here (ContentView), so the shortcut can
/// ask before Begin.
struct ShareAutomationPage: View {
    let nav: OnboardingNav
    @State private var askedAt = ShareAutomationSteps.lastAsked

    var body: some View {
        OnboardingPage(nav: nav, title: "Share automation", width: 680) {
            Text("Sunshine asks to share your screen when you open one of your apps. Without this shortcut they stay blocked, out of search and without notifications, until you start sharing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ShareAutomationSteps(askedAt: $askedAt, choosesApps: false)
        } footer: {
            if askedAt != nil {
                Button("Continue", action: nav.next)
                    .buttonStyle(SunButtonStyle())
            } else {
                Button("Not now", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
        }
    }
}

/// The steps, in onboarding and in Settings → Share automation, where the apps are chosen here too (`choosesApps`).
/// On iOS 27 a shared shortcut brings its automation along, switched off. Its setup page could ask for that switch, but
/// **Add Shortcut** sometimes does nothing there (docs/LEARNINGS.md), so the switch is a step of its own. The popular apps
/// are in the shortcut (`scripts/start-sunshine-shortcut.py`), and any other is added there. Sunshine can't add the
/// shortcut itself, nor see it: that it works shows once it has asked. The steps don't float over Shortcuts, as Safari
/// setup's do over Settings: the window would lie on the very buttons to tap.
struct ShareAutomationSteps: View {
    /// The ready-made shortcut's iCloud link (docs/PROJECT.md, "The ready-made shortcut").
    private static let shortcut = URL(string: "https://www.icloud.com/shortcuts/9ead8924314747da98eb279af6219e77")!
    /// Shortcuts' list of automations: a switch for each, and a tap on one leads to its apps. Not `open-shortcut?name=`,
    /// which fails when the shortcut is there twice, as Shortcuts' own Replace leaves it.
    private static let automations = URL(string: "shortcuts://automations")!

    /// When the shortcut last asked; nil until it has, and for ask first again once its automation is gone.
    static var lastAsked: Date? {
        AskFirst.isOn ? AskFirst.shortcutSeenAt : CaptureDefaults.shortcutAskedAt
    }

    @Environment(OnboardingFlow.self) private var flow
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// `lastAsked`, read every second.
    @Binding var askedAt: Date?
    let choosesApps: Bool

    @State private var picking = false
    /// One app's column, wide enough for most names.
    @ScaledMetric private var appWidth: CGFloat = 120

    private var blocker: AppBlocker { AppBlocker.shared }

    var body: some View {
        let hasApps = blocker.hasApps
        let asked = askedAt != nil
        let opened = flow.shortcutOpened
        // The switch and the try. In Settings the shortcut may have been there for long, so they wait for the apps alone.
        let canGoOn = hasApps && (asked || opened || choosesApps)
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
            StepCard(number: first, title: "Add the shortcut", done: asked, waits: !hasApps) {
                if !asked {
                    StepsList(steps: Self.adding)
                        .font(.subheadline)
                }
                Button("Add to Shortcuts") {
                    openURL(Self.shortcut)
                    flow.shortcutOpened = true
                }
                .buttonStyle(SunButtonStyle(prominent: hasApps && !asked && !opened, compact: asked))
                .disabled(!hasApps)
            }
            StepCard(number: first + 1, title: "Turn on its automation", done: asked, waits: !canGoOn) {
                if !asked {
                    StepsList(steps: Self.turningOn)
                        .font(.subheadline)
                }
                Button("Open automations") {
                    openURL(Self.automations)
                }
                .buttonStyle(SunButtonStyle(prominent: canGoOn && !asked && opened, compact: asked))
                .disabled(!canGoOn)
            }
            StepCard(number: first + 2, title: "Open one of your apps", done: asked, waits: !canGoOn) {
                if !choosesApps {
                    apps
                }
                detail("Sunshine asks to share your screen, then takes you back. The first time, Shortcuts asks for permission before that: tap Always Allow.")
                if let askedAt {
                    detail("Last asked \(askedAt.formatted(.relative(presentation: .named)))")
                }
                DisclosureGroup("If an app doesn't ask") {
                    StepsList(steps: Self.addingAnApp)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                }
                .font(.subheadline)
            }
        }
        .animation(.smooth, value: asked)
        .animation(.smooth, value: hasApps)
        .sensoryFeedback(.success, trigger: asked) { _, now in now }
        .appsPicker(isPresented: $picking)
        .task {
            while !Task.isCancelled {
                askedAt = Self.lastAsked
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                askedAt = Self.lastAsked
            }
        }
    }

    /// Icons and names, which only iOS knows. Not the websites: an automation can't cover them.
    private var apps: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: appWidth), alignment: .leading)],
            alignment: .leading,
            spacing: 10
        ) {
            ForEach(Array(blocker.selection.applicationTokens), id: \.self) { app in
                Label(app)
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
    /// In Shortcuts, in its list of automations.
    private static let turningOn: [StepsList.Step] = [
        .init(icon: "switch.2", words: "Turn on the switch next to **Start Sunshine**"),
        .init(icon: "arrow.uturn.backward", words: "Reopen **Sunshine**")
    ]
    /// From the same list. The editor shows no apps at all right after one is added (iOS 27.2), though they're all there,
    /// and trying to put that right can remove them.
    private static let addingAnApp: [StepsList.Step] = [
        .init(icon: "switch.2", words: "Open automations: **Start Sunshine** should be on"),
        .init(icon: "plus", words: "To add an app, tap **Start Sunshine**, then **Edit** and the **+** after the last app"),
        .init(icon: "arrow.uturn.backward", words: "Then go back, even if the list looks empty")
    ]
}
