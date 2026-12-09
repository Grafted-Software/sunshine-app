import SwiftUI

/// The Mac's copy of the iOS look (`App/Theme/Theme.swift`): the same asset colors, cards and buttons, without
/// UIKit. Calm sunshine: cream `SunBackground`, amber `SunAccent`; text on amber uses `ink`.
enum Theme {
    static let background = Color("SunBackground")
    static let card = Color("SunCard")
    static let accent = Color("SunAccent")
    static let sage = Color("SunSage")
    static let coral = Color("SunCoral")
    static let ink = Color("SunInk")
}

private struct CardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0 : 0.06), radius: 10, x: 0, y: 3)
    }
}

extension View {
    func sunCard() -> some View {
        modifier(CardModifier())
    }

    /// Cream behind a whole page.
    func sunScreen() -> some View {
        background { Theme.background.ignoresSafeArea() }
    }

    /// A text field inside a card.
    func sunField() -> some View {
        textFieldStyle(.plain)
            .padding(10)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Amber capsule with dark ink text (prominent), or a quiet card capsule.
struct SunButtonStyle: ButtonStyle {
    var prominent = true
    var compact = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: compact ? nil : .infinity)
            .padding(.vertical, compact ? 7 : 11)
            .padding(.horizontal, compact ? 14 : 18)
            .foregroundStyle(prominent ? Theme.ink : Color.primary)
            .background(
                Capsule().fill(prominent ? Theme.accent : Theme.card)
            )
            .overlay {
                if !prominent {
                    Capsule().strokeBorder(Color.primary.opacity(0.12))
                }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// A status chip: colored dot and short text (Active, Pending, Not Active).
struct StatusChip: Equatable {
    let text: String
    let color: Color
}

struct ChipView: View {
    let chip: StatusChip

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(chip.color).frame(width: 7, height: 7)
            Text(chip.text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(chip.color.opacity(0.15), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A title on the left and a chip on the right.
struct ChipRow<Title: View>: View {
    let chip: StatusChip?
    @ViewBuilder let title: () -> Title

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            title()
                .frame(maxWidth: .infinity, alignment: .leading)
            if let chip {
                ChipView(chip: chip)
            }
        }
    }
}

extension Partner {
    /// Every partner has a badge, as on iOS: Active once confirmed.
    var chip: StatusChip {
        switch status {
        case "active": return StatusChip(text: "Active", color: Theme.sage)
        case "stopped": return StatusChip(text: "Stopped", color: Theme.coral)
        default: return StatusChip(text: "Pending", color: Theme.accent)
        }
    }
}

/// Inline error: coral icon plus plain text.
struct ErrorText: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.coral)
        }
        .font(.callout)
    }
}

/// A titled card.
struct SunSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .sunCard()
    }
}
