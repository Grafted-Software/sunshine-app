import FamilyControls
import ManagedSettings
import SwiftUI
import UIKit

/// Page 6 (Dec 23): the shortcut that asks to share when a monitored app opens, which is what lets the apps stay open
/// between shares (`AskFirst`). Skipped when no apps are chosen. Not now leaves them blocked until the user shares, and
/// Settings → Quick-Start Sunshine sets it up later. Onboarding counts as complete from here (ContentView), so the shortcut
/// can ask before Begin.
struct QuickStartPage: View {
    let nav: OnboardingNav
    @State private var shown = QuickStartSteps.Shown()

    var body: some View {
        OnboardingPage(nav: nav, title: "Quick-Start Sunshine", width: 680) {
            Text("This shortcut asks to share your screen as soon as you open a monitored app. Without it, your apps stay blocked, out of search and without notifications, until you start sharing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            QuickStartSteps(shown: $shown, choosesApps: false)
        } footer: {
            if shown.isOn {
                Button("Continue", action: nav.next)
                    .buttonStyle(SunButtonStyle())
            } else {
                Button("Not now", action: nav.next)
                    .buttonStyle(SunButtonStyle(prominent: false))
            }
        }
    }
}

/// The shortcut's two steps, each with its button (Dec 24, the owner's): Shortcuts on the ready-made shortcut, and then on
/// its automation, which iOS adds switched off. A film of what to tap plays here, and the steps float there. In onboarding
/// and in Settings → Quick-Start Sunshine, where the apps are chosen here too (`choosesApps`).
///
/// Sunshine can't add the shortcut itself, nor see it or its switch. So a step is done once the user is back from Shortcuts,
/// and the block screen says so if the shortcut hasn't run by the time they've started from there (`CoveredApps`).
struct QuickStartSteps: View {
    /// The ready-made shortcut's iCloud link (docs/PROJECT.md, "The ready-made shortcut").
    private static let shortcut = URL(string: "https://www.icloud.com/shortcuts/4b669b95490a442988395178f328fe74")!
    /// Shortcuts' list of automations: a switch for each, and a tap on one leads to its apps. Not `open-shortcut?name=`,
    /// which fails when the shortcut is there twice, as Shortcuts' own Replace leaves it.
    private static let automations = URL(string: "shortcuts://automations")!

    /// What Sunshine knows of the shortcut.
    struct Shown: Equatable {
        let shortcut = CoveredApps.shortcut
        /// The chosen apps that it asks for as soon as they open.
        let apps = CoveredApps.tokens

        var isAdded: Bool { isOn || shortcut == .added || shortcut == .missing }
        var isOn: Bool { shortcut == .turnedOn || shortcut == .runs }
    }

    /// The way out to Shortcuts, until the user is back.
    private struct Trip {
        let floating: FloatingSteps
        /// What they went there to do.
        let done: CoveredApps.Shortcut
        let at = Date()
        var hasLeft = false
    }

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Read every second.
    @Binding var shown: Shown
    let choosesApps: Bool

    @State private var picking = false
    @State private var trip: Trip?
    @State private var adding = FloatingSteps([.add, .added])
    @State private var turningOn = FloatingSteps([.automation, .switched])
    /// One app's column, wide enough for most names.
    @ScaledMetric private var appWidth: CGFloat = 120

    private var blocker: AppBlocker { AppBlocker.shared }

    var body: some View {
        let hasApps = blocker.hasApps
        let isAdded = shown.isAdded
        let isOn = shown.isOn
        let first = choosesApps ? 2 : 1
        VStack(spacing: 16) {
            if choosesApps {
                StepCard(number: 1, title: "Choose the apps to monitor", done: hasApps) {
                    if hasApps {
                        apps
                        if isOn {
                            aboutTheTicks
                        }
                    }
                    Button(hasApps ? "Change apps" : "Choose apps") {
                        picking = true
                    }
                    .buttonStyle(SunButtonStyle(prominent: !hasApps, compact: true))
                }
            }
            StepCard(number: first, title: "Add the shortcut", done: isAdded, waits: !hasApps) {
                if isAdded {
                    if choosesApps {
                        detail("Before you add it again, delete the one you have. Shortcuts keeps both.")
                    }
                } else if hasApps {
                    if shown.shortcut == .unnamed {
                        ErrorText("Your shortcut doesn't tell Sunshine which app was opened, so your apps stay blocked until you share. Delete it in Shortcuts, then add this one.")
                    }
                    SetupGuide(film: .shortcut, floating: adding)
                }
                Button("Add to Shortcuts") {
                    go(to: Self.shortcut, with: adding, for: .added)
                }
                .buttonStyle(SunButtonStyle(prominent: !isAdded, compact: isAdded))
                .disabled(!hasApps)
            }
            StepCard(number: first + 1, title: "Turn on its automation", done: isOn, waits: !hasApps || !isAdded) {
                if hasApps && isAdded && !isOn {
                    if shown.shortcut == .missing {
                        ErrorText("An app was opened and the shortcut didn't run. Is its switch on?")
                    }
                    SetupGuide(film: .automation, floating: turningOn)
                }
                Button("Open automations") {
                    go(to: Self.automations, with: turningOn, for: .turnedOn)
                }
                .buttonStyle(SunButtonStyle(prominent: !isOn, compact: isOn))
                .disabled(!hasApps || !isAdded)
            }
        }
        .animation(.smooth, value: shown)
        .animation(.smooth, value: hasApps)
        .sensoryFeedback(.success, trigger: shown) { old, new in
            new.isAdded && !old.isAdded || new.isOn && !old.isOn || new.apps.count > old.apps.count
        }
        .appsPicker(isPresented: $picking)
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await reload() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            trip?.hasLeft = true
        }
    }

    /// The steps go up to float over Shortcuts, then Shortcuts opens.
    private func go(to url: URL, with floating: FloatingSteps, for step: CoveredApps.Shortcut) {
        guard trip == nil else { return }
        trip = Trip(floating: floating, done: step)
        Task {
            await floating.start()
            openURL(url)
        }
    }

    /// Nothing changes while the user is away, so what changed is seen to change.
    private func reload() async {
        if let trip {
            // Shortcuts can take seconds to open, with the app still in front.
            guard UIApplication.shared.applicationState == .active,
                  trip.hasLeft || Date().timeIntervalSince(trip.at) > 10 else { return }
            await trip.floating.stop()
            // What it has shown itself counts for more than a look at its switch. One just added is switched off.
            if self.trip != nil, trip.done == .added || CoveredApps.shortcut != .runs {
                CoveredApps.shortcut = trip.done
            }
            self.trip = nil
        }
        shown = Shown()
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

    @ViewBuilder
    private var aboutTheTicks: some View {
        detail("The first time you open an app without sharing, tap Start on its block screen and share. Then it has a ✓ here, and Sunshine asks as soon as it opens.")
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

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// In Shortcuts' list of automations. The editor shows no apps at all right after one is added (iOS 27.2), though
    /// they're all there, and trying to put that right can remove them.
    private static let addingAnApp: [StepsList.Step] = [
        .init(icon: "switch.2", words: "Open automations: **Start Sunshine** should be on"),
        .init(icon: "plus", words: "It covers popular apps. To add yours, tap **Start Sunshine**, then **Edit** and the **+** after the last app"),
        .init(icon: "arrow.uturn.backward", words: "Then go back, even if the list looks empty")
    ]
}
