import AppKit
import SwiftUI

/// The cover on each screen (the owner's design, Dec 17–18, as Windows draws it): a centred card on the page colour
/// with the Shield mark, what Sunshine is doing, the seconds counter, the choices, and the open apps (always listed,
/// at most `listRows` rows, scrolling past that). Light or dark follows macOS.
struct ShieldCoverView: View {
    @Bindable var shield: SunshineShield
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = ShieldPalette(dark: scheme == .dark)
        ZStack {
            // A hair short of opaque, so macOS keeps drawing the windows behind (`ShieldWindow`).
            p.bg.opacity(0.995).ignoresSafeArea()
            card(p)
                .frame(maxWidth: 680)
                .padding(24)
        }
    }

    private func card(_ p: ShieldPalette) -> some View {
        VStack(spacing: 0) {
            ShieldMark()
                .frame(height: 132)
                .padding(.bottom, 28)
            // The owner's words (Dec 17), the last three on the second line (Dec 18).
            Text("Sunshine is blocking the content\non your screen")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(p.ink)
                .multilineTextAlignment(.center)
                .padding(.bottom, 12)
            status(p)
                .padding(.bottom, 32)
            buttons(p)
            Rectangle().fill(p.line).frame(height: 1)
                .padding(.top, 24)
                .padding(.bottom, 20)
            appList(p)
            Button("Open Activity Monitor") { shield.openActivityMonitor() }
                .buttonStyle(CoverButtonStyle(palette: p))
                .padding(.top, 8)
        }
        .padding(44)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(p.card)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(p.line))
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.06), radius: 14, y: 6)
        }
    }

    /// The seconds counter, or False Alarm's question in its place so nothing moves.
    @ViewBuilder private func status(_ p: ShieldPalette) -> some View {
        if shield.confirming {
            Text("Mark this as a false alarm and close the shield?")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(p.ink)
                .multilineTextAlignment(.center)
        } else {
            TimelineView(.periodic(from: shield.upAt, by: 1)) { context in
                let secs = max(0, Int(context.date.timeIntervalSince(shield.upAt)))
                Text(shield.passed
                    ? "\(secs)s · The content has passed. You can close this shield."
                    : "\(secs)s waiting for explicit content to pass, then you can close this shield")
                    .font(.system(size: 16))
                    .foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder private func buttons(_ p: ShieldPalette) -> some View {
        HStack(spacing: 12) {
            if shield.confirming {
                Button("Yes, a false alarm") { shield.confirmFalseAlarm() }
                    .buttonStyle(CoverButtonStyle(palette: p, primary: true))
                Button("Cancel") { shield.confirming = false }
                    .buttonStyle(CoverButtonStyle(palette: p))
            } else {
                if shield.passed || shield.closedApp {
                    Button("Close Shield") { shield.closeShield() }
                        .buttonStyle(CoverButtonStyle(palette: p, primary: true))
                }
                Button("False Alarm") { shield.confirming = true }
                    .buttonStyle(CoverButtonStyle(palette: p))
            }
        }
    }

    @ViewBuilder private func appList(_ p: ShieldPalette) -> some View {
        let rowHeight: CGFloat = 52, gap: CGFloat = 8
        let height = rowHeight * CGFloat(SunshineShield.listRows) + gap * CGFloat(SunshineShield.listRows - 1)
        Group {
            if shield.apps.isEmpty {
                Text("No other apps are open.")
                    .font(.system(size: 16))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(spacing: gap) {
                        ForEach(shield.apps) { app in
                            appRow(app, p).frame(height: rowHeight)
                        }
                    }
                }
                .scrollIndicators(shield.apps.count > SunshineShield.listRows ? .visible : .hidden)
            }
        }
        .frame(height: height)
        .padding(.bottom, 8)
    }

    private func appRow(_ app: ShieldApp, _ p: ShieldPalette) -> some View {
        HStack {
            Text(app.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(p.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 24)
            switch app.state {
            case .open:
                Button("Quit") { shield.close(app) }
                    .buttonStyle(CoverButtonStyle(palette: p, small: true))
            case .closing:
                // Where the Quit button was (the owner, Dec 18).
                Text("Closing…")
                    .font(.system(size: 14))
                    .foregroundStyle(p.muted)
                    .frame(minWidth: 104)
            case .stuck:
                Button("Force Quit (unsaved work is lost)") { shield.forceQuit(app) }
                    .buttonStyle(CoverButtonStyle(palette: p, small: true))
            case .refused:
                Text("Use Activity Monitor to quit it")
                    .font(.system(size: 14))
                    .foregroundStyle(p.muted)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
        .background(p.chip, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// The landing page's colours (as Windows' cover `LIGHT` / `DARK`).
struct ShieldPalette {
    let bg, card, ink, muted, line, amber, chip: Color

    init(dark: Bool) {
        if dark {
            (bg, card, ink, muted) = (Color(hex: 0x1F1F23), Color(hex: 0x2C2C31), Color(hex: 0xECE8E2), Color(hex: 0xA9A49E))
            (line, amber, chip) = (Color(hex: 0x3B3B41), Color(hex: 0xF0B457), Color(hex: 0x38383E))
        } else {
            (bg, card, ink, muted) = (Color(hex: 0xFBF7F0), Color(hex: 0xFFFFFF), Color(hex: 0x1C1A17), Color(hex: 0x6E655A))
            (line, amber, chip) = (Color(hex: 0xE9E0D2), Color(hex: 0xE8A33D), Color(hex: 0xF4ECDD))
        }
    }
}

/// An amber pill (primary) or an outlined one, shaded under the mouse with the pointing hand (the owner, Dec 18).
struct CoverButtonStyle: ButtonStyle {
    let palette: ShieldPalette
    var primary = false
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        CoverButton(configuration: configuration, palette: palette, primary: primary, small: small)
    }

    private struct CoverButton: View {
        let configuration: ButtonStyleConfiguration
        let palette: ShieldPalette
        let primary: Bool
        let small: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: small ? 14 : 16, weight: small ? .regular : .semibold))
                .foregroundStyle(primary ? Color(hex: 0x1C1A17) : palette.ink)
                .padding(.horizontal, small ? 18 : 26)
                .frame(minWidth: small ? 104 : nil, minHeight: small ? 36 : 46)
                .background {
                    Capsule().fill(primary ? palette.amber : (hovered ? palette.chip : palette.card))
                        .brightness(primary && hovered ? -0.06 : 0)
                }
                .overlay { if !primary { Capsule().strokeBorder(palette.line, lineWidth: 1.5) } }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { inside in
                    hovered = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
        }
    }
}
