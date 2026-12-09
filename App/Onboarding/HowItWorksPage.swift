import SwiftUI

/// Page 1: one path from the phone to the partners: what's checked, checked on
/// the phone, what gets sent, partners hear about it. The lines are verbatim
/// from the spec; 1.6.0 regrouped them into steps joined by a rail. The two
/// badges match the Safari and App Monitoring pages that follow.
struct HowItWorksPage: View {
    let nav: OnboardingNav

    private struct Line {
        var icon: String?
        let text: String
        var chip: StatusChip?
    }

    private struct Step {
        let icon: String
        let title: String
        let lines: [Line]
    }

    private static let steps: [Step] = [
        Step(icon: "eye", title: "What we check", lines: [
            Line(icon: "safari", text: "Web browsing is always monitored by Sunshine",
                 chip: StatusChip(text: "Always", color: Theme.sage)),
            Line(icon: "square.grid.2x2", text: "Content in other apps is monitored when you start a screen share with Sunshine",
                 chip: StatusChip(text: "Sharing", color: Theme.accent)),
        ]),
        Step(icon: "lock.fill", title: "Checked on your phone", lines: [
            Line(text: "Everything is processed on your device"),
        ]),
        Step(icon: "paperplane", title: "What gets sent", lines: [
            Line(text: "If something is caught: only the time, the kind of content, and the website or app name (when known) go to our server"),
        ]),
        Step(icon: "envelope", title: "Your partners hear about it", lines: [
            Line(text: "Your accountability partners are emailed right away for anything serious, and get a regular summary"),
        ]),
    ]

    var body: some View {
        OnboardingPage(nav: nav, title: "How it works", width: 680) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.steps.indices, id: \.self) { index in
                    stepRow(Self.steps[index], last: index == Self.steps.count - 1)
                }
            }
        } footer: {
            Button("Continue", action: nav.next)
                .buttonStyle(SunButtonStyle())
        }
    }

    /// An icon in a soft amber circle, a rail down to the next step, then the
    /// title and its lines.
    private func stepRow(_ step: Step, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 4) {
                Image(systemName: step.icon)
                    .font(.headline)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 40, height: 40)
                    .background(Theme.accent.opacity(0.18), in: Circle())
                    .accessibilityHidden(true)
                if !last {
                    Capsule()
                        .fill(Theme.accent.opacity(0.3))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(step.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(step.lines.indices, id: \.self) { index in
                    line(step.lines[index])
                }
            }
            .padding(.top, 9)
            .padding(.bottom, last ? 0 : 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The row's own height, so the rail can stretch to it.
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func line(_ line: Line) -> some View {
        let text = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon = line.icon {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            }
            Text(line.text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let chip = line.chip {
            ChipRow(chip: chip) { text }
                .accessibilityElement(children: .combine)
        } else {
            text
        }
    }
}
