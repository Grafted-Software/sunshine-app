import Observation
import SwiftUI
import UIKit
import UserNotifications

/// Gathers the inputs for `OnboardingChecks`. ContentView owns one; pages read
/// `checks` and call `refresh()` after acting. The Safari step has its own
/// (`SafariSetup`), which Settings' "Check setup" sheet shares.
@MainActor @Observable
final class OnboardingFlow {
    private(set) var checks = OnboardingChecks()
    private(set) var safari = SafariSetup()
    /// iOS didn't open Safari's extensions the last time, so the step says the way there.
    private(set) var safariByHand = false
    /// Shortcuts was opened on the ready-made shortcut, so its automation may be there to turn on (`ShareAutomationSteps`).
    var shortcutOpened = false
    @ObservationIgnored private var timesLeft = 0
    /// Developer → See onboarding again: ContentView shows the pages from the first, and nothing is undone.
    var showsAgain = false

    init() {
        reload()
    }

    /// Notification permission, then everything else.
    func refresh() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        var next = checks
        next.notification = Self.notif(status)
        update(next)
        reload()
    }

    /// Re-reads the inputs that answer instantly.
    func reload() {
        let blocker = AppBlocker.shared
        var next = checks
        next.screenTimeApproved = blocker.approved
        next.blockedCount = blocker.count
        next.blockingEnabled = blocker.enabled
        update(next)
    }

    // MARK: Safari (page 4)

    /// The Safari step appeared. In onboarding only the first time counts (kept
    /// in the App Group, so Back and forth or a relaunch doesn't undo a proof);
    /// Settings' check sheet `restart`s, so setup is proven again from now.
    func safariStepAppeared(restart: Bool) {
        guard restart || CaptureDefaults.safariSetupStartedAt == nil else { return }
        CaptureDefaults.safariSetupStartedAt = Date()
        safari = SafariSetup()
    }

    /// Off in Safari or its settings.
    var isAwayInSafari: Bool {
        safari.isAway(inFront: UIApplication.shared.applicationState == .active)
    }

    /// The app went to the background with the step up.
    func leftForSafari() {
        timesLeft += 1
        safari.trip?.hasLeft = true
    }

    /// What Safari and the extension say; the step reads it every second while it's up, and stays as it is while the
    /// user is away.
    func reloadSafari() async {
        let isOn = await SafariExtension.isOn()
        guard !isAwayInSafari else { return }
        var next = safari
        next.comeBack()
        next.isOn = isOn
        next.seenAt = CaptureDefaults.safariPageSeenAt
        next.inPrivate = CaptureDefaults.safariPrivateAllowed
        next.startedAt = CaptureDefaults.safariSetupStartedAt
        if next != safari {
            safari = next
        }
    }

    /// Safari's extensions in Settings. False if iOS didn't open them: it does so for an app twice a minute and refuses
    /// the third (field testing, Dec 23), so the next time can be fine again.
    func openSafariSettings() async -> Bool {
        safari.trip = SafariSetup.Trip(step: .turnOn, at: Date())
        let before = timesLeft
        var opened = false
        do {
            try await SafariExtension.openSettings()
            opened = true
        } catch {
            CaptureLog.line("safari-settings-failed \(error)")
            // It can throw with Settings open or about to be, and say so only once the user is back. Only an app that
            // never left has gone nowhere.
            for _ in 0..<10 where !opened {
                try? await Task.sleep(for: .milliseconds(100))
                opened = timesLeft != before || UIApplication.shared.applicationState != .active
            }
        }
        safariByHand = !opened
        return opened
    }

    /// One page in Safari, which says at once whether Safari is monitored.
    func openSafariCheck(_ config: ServerConfig?) {
        safari.trip = SafariSetup.Trip(step: .check, at: Date())
        UIApplication.shared.open(SafariExtension.checkPage(config))
    }

    /// Assigns only on a change, so a 1 s poll doesn't redraw the page.
    private func update(_ next: OnboardingChecks) {
        if next != checks {
            checks = next
        }
    }

    private static func notif(_ status: UNAuthorizationStatus) -> NotifState {
        switch status {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }
}

/// What a guided page (after sign-in) needs from ContentView.
struct OnboardingNav {
    static let pageCount = AppRoute.guided.count
    /// 0 for How it works through the last page, It's time for a change; the
    /// progress bar fills to here.
    let step: Int
    /// False on the first page: there's nothing before it once signed in (the intro is gone).
    var canGoBack = true
    let back: () -> Void
    let next: () -> Void
}

/// Guided page layout: back and progress on top, the scrolling page, a pinned
/// footer. With an `icon` (1.6.0) the page opens with it in an amber halo and
/// a centered title; `iconDone` turns the halo sage with a ✓. Re-runs the checks on appear and on every return to the app. On a
/// `LargeScreen` it sits in a centered column `width` wide, with a larger title,
/// roomier margins and footer buttons capped at `Theme.buttonColumn`.
struct OnboardingPage<Content: View, Footer: View>: View {
    @Environment(OnboardingFlow.self) private var flow
    @Environment(\.scenePhase) private var scenePhase
    private var large = LargeScreen()

    let nav: OnboardingNav
    let title: String
    var width: CGFloat = Theme.column
    var icon: String?
    var iconDone = false
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    @State private var moreBelow = false

    var body: some View {
        let regular = large.isOn
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BackButton(action: nav.back)
                    .opacity(nav.canGoBack ? 1 : 0)
                    .disabled(!nav.canGoBack)
                    .accessibilityHidden(!nav.canGoBack)
                ProgressSegments(filled: nav.step)
                    .padding(.trailing, regular ? 48 : 16)
            }
            .padding(.leading, regular ? 26 : 4)
            .padding(.top, regular ? 16 : 4)
            .readableColumn(width)

            ScrollView {
                VStack(alignment: .leading, spacing: regular ? 24 : 20) {
                    if let icon {
                        VStack(spacing: 10) {
                            PageHalo(icon: icon, done: iconDone)
                            Text(title)
                                .font(regular ? .largeTitle.bold() : .title.bold())
                                .multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text(title)
                            .font(regular ? .largeTitle.bold() : .title.bold())
                            .accessibilityAddTraits(.isHeader)
                    }
                    content
                }
                .padding(.horizontal, regular ? 48 : 24)
                .padding(.vertical, regular ? 24 : 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .readableColumn(width)
            }
            // While more of the page is below, a soft blur fades the bottom
            // edge so it reads as scrollable (How it works on most iPhones).
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY < geometry.contentSize.height - 4
            } action: { _, more in
                moreBelow = more
            }
            .overlay(alignment: .bottom) {
                ScrollFade()
                    .opacity(moreBelow ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: moreBelow)
            }

            VStack(spacing: 10) {
                footer
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, regular ? 32 : 16)
            .readableColumn(Theme.buttonColumn)
        }
        .sunScreen()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await flow.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await flow.refresh() }
            }
        }
    }
}

/// A page's icon in two soft amber rings; `done` turns it sage with a ✓
/// (springs in, like the step badges).
struct PageHalo: View {
    let icon: String
    var done = false

    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 72

    var body: some View {
        ZStack {
            Circle()
                .fill((done ? Theme.sage : Theme.accent).opacity(0.12))
            Circle()
                .fill(done ? Theme.sage : Theme.accent.opacity(0.18))
                .padding(size * 0.15)
            Image(systemName: done ? "checkmark" : icon)
                .font(.system(size: size * 0.32, weight: done ? .bold : .regular))
                .foregroundStyle(done ? Theme.ink : Theme.accent)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.45, bounce: 0.4), value: done)
        .accessibilityHidden(true)
    }
}

/// The bottom of a scroll view that has more below: a blur that eases in,
/// under a fade to the cream background. Touches pass through.
private struct ScrollFade: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                }
            LinearGradient(
                colors: [Theme.background.opacity(0), Theme.background.opacity(0.9)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(height: 80)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One thin capsule per guided page, amber up to the current one.
private struct ProgressSegments: View {
    let filled: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<OnboardingNav.pageCount, id: \.self) { index in
                Capsule()
                    .fill(index <= filled ? Theme.accent : Color.primary.opacity(0.12))
                    .frame(height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(filled + 1) of \(OnboardingNav.pageCount)")
    }
}

/// The chevron the onboarding pages use in place of the hidden navigation bar.
struct BackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.headline)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .contentShape(.hoverEffect, Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Back")
    }
}
