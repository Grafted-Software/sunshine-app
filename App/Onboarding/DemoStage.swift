import SwiftUI

/// The demo page's mini device, drawn from one `DemoFrame`: the iPhone, or (on an
/// iPad with room) a landscape iPad. Each layer is a static view with constant
/// inputs, so a frame tick only moves and fades layers; it never rebuilds them.
/// Layer positions match the finger spots in `DemoDevice.targets`.
struct DemoStage: View {
    let frame: DemoFrame
    var device: DemoDevice = .phone

    private static let bezel = Color(red: 0.09, green: 0.085, blue: 0.08)

    /// The stage's size with its bezel, for fitting it to the page.
    static func outerWidth(_ device: DemoDevice) -> CGFloat {
        CGFloat(device.width) + 2 * bezelWidth(device)
    }

    private static func bezelWidth(_ device: DemoDevice) -> CGFloat {
        device == .phone ? 6 : 10
    }

    var body: some View {
        let f = frame
        let w = CGFloat(device.width)
        let h = CGFloat(device.height)
        let pad = device == .pad
        let spot = device.targets
        // The blocked app's icon, where its block screen grows from.
        let blockedIcon = UnitPoint(x: spot.blockedApp.x / device.width, y: spot.blockedApp.y / device.height)
        // ShieldConfig's page is laid out for a 390 pt iPhone or a 1366 pt iPad.
        let shieldScale = w / (pad ? 1366 : 390)
        ZStack(alignment: .topLeading) {
            if pad {
                PadSpringboard()
            } else {
                Springboard()
            }
            BlockedApp(pad: pad)
                .offset(x: (f.swipe - 1) * w)
            ShieldPreview(scale: shieldScale, contentWidth: pad ? 380 * shieldScale : nil)
                .opacity(f.shield)
                .scaleEffect(0.9 + 0.1 * f.shield, anchor: blockedIcon)
            ZStack(alignment: .bottom) {
                OwnApp(pad: pad)
                Image(systemName: "arrow.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.bottom, 16)
                    .opacity(f.rec)
            }
            .opacity(f.ownApp)
            .scaleEffect(0.92 + 0.08 * f.ownApp, anchor: .top)
            .offset(x: f.swipe * w)
            Color.black.opacity(0.3 * f.prompt)
            SharePrompt(pad: pad)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(0.94 + 0.06 * f.prompt)
                .opacity(f.prompt)
            Banner(pad: pad)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .offset(y: (f.banner - 1) * 60)
                .opacity(f.banner)
            ZStack(alignment: .top) {
                MiniHome(off: f.off, pad: pad)
                StatusChip(text: "Partners are told", color: Theme.coral)
                    .padding(.top, pad ? 248 : 214)
                    .opacity(f.chip)
                    .scaleEffect(0.9 + 0.1 * f.chip)
            }
            .opacity(f.home)
            .scaleEffect(0.94 + 0.06 * f.home)
            ZStack {
                Color.black
                Image(systemName: "lock.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .opacity(f.lock)
            Group {
                if pad {
                    PadStatusBar(rec: f.rec)
                } else {
                    Island(rec: f.rec)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Capsule()
                .fill(Color.primary.opacity(0.3))
                .frame(width: pad ? 120 : 52, height: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 4)
            FingerDot(press: f.press, ripple: f.ripple)
                .offset(x: f.fingerX - 11, y: f.fingerY - 11)
                .opacity(f.finger)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: pad ? 18 : 26, style: .continuous))
        .padding(Self.bezelWidth(device))
        .background {
            // The shadow sits on the static bezel, so it isn't redrawn per frame.
            RoundedRectangle(cornerRadius: pad ? 28 : 32, style: .continuous)
                .fill(Self.bezel)
                .shadow(color: .black.opacity(0.16), radius: 22, x: 0, y: 12)
        }
        .overlay {
            RoundedRectangle(cornerRadius: pad ? 28 : 32, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .overlay(alignment: .top) {
            // The iPad's front camera, on the long edge in landscape.
            if pad {
                Circle()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 5, height: 5)
                    .padding(.top, 2.5)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Dawn wallpaper, three rows of icons and a dock. The blocked app is the coral
/// one in row 2, column 3, centered at (98, 97).
private struct Springboard: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(red: 0.984, green: 0.969, blue: 0.941), Color(red: 0.965, green: 0.78, blue: 0.5)],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(0..<4, id: \.self) { column in
                            icon(blocked: row == 1 && column == 2)
                        }
                    }
                }
            }
            .padding(.top, 44)
            HStack(spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in icon(blocked: false) }
            }
            .frame(width: 146, height: 44)
            .background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 10)
        }
    }

    private func icon(blocked: Bool) -> some View {
        DemoIcon(blocked: blocked, size: 26)
    }
}

/// The iPad's home screen in landscape: a 6 × 3 grid and a dock. The blocked app
/// is row 2, column 3, centered at (240, 150).
private struct PadSpringboard: View {
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color(red: 0.984, green: 0.969, blue: 0.941), Color(red: 0.965, green: 0.78, blue: 0.5)],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(spacing: 28) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 36) {
                        ForEach(0..<6, id: \.self) { column in
                            DemoIcon(blocked: row == 1 && column == 2, size: 44)
                        }
                    }
                }
            }
            .padding(.top, 56)
            HStack(spacing: 16) {
                ForEach(0..<6, id: \.self) { _ in DemoIcon(blocked: false, size: 44) }
            }
            .frame(width: 364, height: 64)
            .background(Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 16)
        }
    }
}

/// A home-screen icon; the blocked one is coral with a play glyph.
private struct DemoIcon: View {
    let blocked: Bool
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 7 / 26, style: .continuous)
            .fill(blocked ? Theme.coral : Color.white.opacity(0.6))
            .frame(width: size, height: size)
            .overlay {
                if blocked {
                    Image(systemName: "play.fill")
                        .font(.system(size: size * 11 / 26))
                        .foregroundStyle(.white)
                }
            }
    }
}

/// The app the user blocked, once it opens: two video tiles, or (iPad) two rows of three.
private struct BlockedApp: View {
    let pad: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Theme.card
            VStack(alignment: .leading, spacing: pad ? 12 : 10) {
                Capsule()
                    .fill(Color.primary.opacity(0.15))
                    .frame(width: pad ? 100 : 60, height: pad ? 10 : 8)
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 12) {
                        ForEach(0..<(pad ? 3 : 1), id: \.self) { _ in
                            tile
                        }
                    }
                }
            }
            .padding(.top, 40)
            .padding(.horizontal, pad ? 20 : 10)
        }
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Theme.coral.opacity(0.18))
            .frame(height: pad ? 150 : 120)
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.coral)
            }
    }
}

/// This app's own screen: the sun, nothing else.
private struct OwnApp: View {
    let pad: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background
            Image(systemName: "sun.max.fill")
                .font(.system(size: pad ? 48 : 40))
                .foregroundStyle(Theme.accent)
                .padding(.top, pad ? 146 : 104)
        }
    }
}

/// The notification the block screen sends, dropping at the top center.
private struct Banner: View {
    let pad: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 22, height: 22)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(Color.primary.opacity(0.28)).frame(width: 56, height: 5)
                Capsule().fill(Color.primary.opacity(0.12)).frame(width: 84, height: 5)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(width: pad ? 200 : 146)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
        .padding(.top, pad ? 20 : 26)
    }
}

/// iOS 27's screen-share prompt: a card centered on the screen, 102 to 242 tall
/// (iPad: a 200 × 150 modal, 135 to 285). The dark capsule is Start Broadcast,
/// centered at (79, 206) (iPad: (280, 249)); the faint one is Cancel.
private struct SharePrompt: View {
    let pad: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "record.circle")
                .font(.system(size: 22))
                .foregroundStyle(.red)
            Capsule().fill(Color.primary.opacity(0.14)).frame(width: 84, height: 6)
            Capsule().fill(Color.primary.opacity(0.08)).frame(width: 60, height: 6)
            Spacer(minLength: 0)
            Capsule().fill(Color.primary).frame(height: 22)
            Capsule().fill(Color.primary.opacity(0.2)).frame(width: 40, height: 5)
        }
        .padding(12)
        .frame(width: pad ? 200 : 136, height: pad ? 150 : 140)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 4)
    }
}

/// Home's dashboard: the screen share card (active, with not-active faded
/// over it), Safari and partners. The share button's center is
/// `DemoDevice.targets.homeRing`.
private struct MiniHome: View {
    let off: Double
    let pad: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background
            VStack(spacing: 8) {
                shareCard
                card {
                    row(chip: Theme.sage)
                }
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        bar(width: 40)
                        bar(width: 70).opacity(0.6)
                    }
                }
            }
            .padding(.horizontal, pad ? 140 : 12)
            // Puts the share button's center on the finger's tap spot.
            .padding(.top, pad ? 131 : 109)
        }
    }

    /// 58 pt tall; the button's center is 39 pt down.
    private var shareCard: some View {
        card {
            VStack(spacing: 8) {
                ZStack {
                    row(chip: Theme.sage)
                    row(chip: Theme.coral).opacity(off)
                }
                ZStack {
                    Capsule().fill(Theme.background)
                    Capsule().fill(Theme.accent).opacity(off)
                }
                .frame(height: 18)
            }
        }
    }

    private func row(chip: Color) -> some View {
        HStack {
            bar(width: 36)
            Spacer(minLength: 0)
            Capsule().fill(chip.opacity(0.5)).frame(width: 24, height: 10)
        }
        .frame(height: 12)
        .background(Theme.card)
    }

    private func bar(width: CGFloat) -> some View {
        Capsule().fill(Color.primary.opacity(0.35)).frame(width: width, height: 5)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The Dynamic Island; the red pill shows while sharing.
private struct Island: View {
    let rec: Double

    var body: some View {
        Capsule()
            .fill(Color.black)
            .frame(width: 50, height: 15)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.red)
                    .frame(width: 9, height: 5)
                    .padding(.leading, 6)
                    .opacity(rec)
                    .scaleEffect(0.5 + 0.5 * rec)
            }
            .padding(.top, 7)
    }
}

/// iPadOS's status bar: the time on the left; on the right, the red recording
/// pill while sharing, then Wi-Fi and battery.
private struct PadStatusBar: View {
    let rec: Double

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(Color.primary.opacity(0.5)).frame(width: 22, height: 5)
            Capsule().fill(Color.primary.opacity(0.3)).frame(width: 30, height: 5)
            Spacer(minLength: 0)
            Capsule()
                .fill(Color.red)
                .frame(width: 16, height: 8)
                .opacity(rec)
                .scaleEffect(0.5 + 0.5 * rec)
            Capsule().fill(Color.primary.opacity(0.5)).frame(width: 10, height: 6)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.primary.opacity(0.5))
                .frame(width: 16, height: 7)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// A soft touch: it sinks a little while pressed, and a ring spreads on each tap.
private struct FingerDot: View {
    let press: Double
    let ripple: Double

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.black.opacity(0.25), lineWidth: 1.5)
                .scaleEffect(1 + 1.2 * ripple)
                .opacity(max(0, 1 - ripple))
            Circle()
                .fill(Color.black.opacity(0.18))
                .overlay { Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5) }
                .scaleEffect(1 - 0.18 * press)
        }
        .frame(width: 22, height: 22)
        .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
    }
}
