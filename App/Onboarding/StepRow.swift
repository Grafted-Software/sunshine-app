import SwiftUI

/// One onboarding step: a number that springs into a ✓, a title, a one-line
/// description, and the action. A denied permission swaps the action for its
/// how-to line and Open Settings.
struct StepRow<Action: View>: View {
    let number: Int
    let title: String
    var detail: String?
    var status: String?
    let state: StepState
    /// How to allow it in Settings, shown once it's denied.
    var settingsHint: String?
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            StepBadge(number: number, done: state == .done)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                    .accessibilityValue(state == .done ? "Done" : "Not done")
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let status {
                    Text(status)
                        .font(.footnote.weight(.semibold))
                }
                switch state {
                case .done:
                    EmptyView()
                case .missing:
                    action
                        .padding(.top, 4)
                case .needsSettings:
                    if let settingsHint {
                        Text(settingsHint)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open Settings", action: openAppSettings)
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sunCard()
        .animation(.smooth, value: state)
        .sensoryFeedback(.success, trigger: state) { _, new in new == .done }
    }
}

/// A numbered step in a card of its own, grey while it waits for the one before: Safari setup's and Share automation's.
struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    var waits = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                StepBadge(number: number, done: done)
                Text(title)
                    .font(.headline)
                    .accessibilityValue(done ? "Done" : "Not done")
            }
            .opacity(waits ? 0.5 : 1)
            content
        }
        .saturation(waits ? 0 : 1)
        .sunCard()
    }
}

/// The step number, or a ✓ that pops in with a springy scale and a sage fill.
struct StepBadge: View {
    let number: Int
    let done: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(done ? Theme.sage : Theme.accent.opacity(0.2))
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            } else {
                Text("\(number)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .transition(.opacity)
            }
        }
        .frame(width: 32, height: 32)
        .animation(.spring(duration: 0.45, bounce: 0.5), value: done)
        .accessibilityHidden(true)
    }
}

/// A button that keeps its size and shows a spinner, disabled, while its
/// request is in flight (Screen Time's prompt takes a few seconds).
struct PendingButton: View {
    let title: String
    let pending: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title)
                    .opacity(pending ? 0 : 1)
                if pending {
                    ProgressView()
                        .tint(Theme.ink)
                }
            }
        }
        .buttonStyle(SunButtonStyle())
        .disabled(pending)
    }
}
