import SwiftUI
import UIKit

/// Calm, warm palette. Every color is an asset color set with light and dark
/// variants. Sage and coral are only ever paired with text or an icon, never
/// the sole signal. Text on amber uses `ink`, which stays dark in both modes.
enum Theme {
    static let background = Color("SunBackground")
    static let card = Color("SunCard")
    static let accent = Color("SunAccent")
    static let sage = Color("SunSage")
    static let coral = Color("SunCoral")
    static let ink = Color("SunInk")

    /// `LargeScreen` only: the widest a screen's content runs,
    /// and the widest a full-width button gets.
    static let column: CGFloat = 760
    static let buttonColumn: CGFloat = 420
}

// MARK: - Surfaces

/// 20 pt card with a soft shadow in light mode only.
private struct CardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0 : 0.06),
                radius: 12,
                x: 0,
                y: 4
            )
    }
}

extension View {
    func sunCard() -> some View {
        modifier(CardModifier())
    }

    /// Cream background behind a whole screen.
    func sunScreen() -> some View {
        background {
            Theme.background.ignoresSafeArea()
        }
    }

    /// `LargeScreen` only: centers the content in a column at most `maxWidth`
    /// wide, so a cream `sunScreen()` behind it stays full-bleed. iPhone and
    /// narrow Split View are untouched.
    func readableColumn(_ maxWidth: CGFloat = Theme.column) -> some View {
        modifier(ReadableColumn(maxWidth: maxWidth))
    }

    /// `LargeScreen` only: text one Dynamic Type step larger (the user's own
    /// size, not a fixed one), stopping short of the accessibility sizes.
    func largeScreenType() -> some View {
        modifier(LargeScreenType())
    }

    /// Text field look inside a card.
    func sunField() -> some View {
        padding(12)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// iPad-sized space: regular width and regular height. Every iPhone, in either
/// orientation (a Pro Max in landscape is regular width but compact height), and
/// a narrow iPad Split View or Slide Over window are not, so they keep the phone
/// layout. Read `isOn` in `body`.
struct LargeScreen: DynamicProperty {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height

    var isOn: Bool { width == .regular && height == .regular }
}

private struct ReadableColumn: ViewModifier {
    private var large = LargeScreen()
    let maxWidth: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if large.isOn {
            content
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}

private struct LargeScreenType: ViewModifier {
    private var large = LargeScreen()

    func body(content: Content) -> some View {
        let regular = large.isOn
        return content.transformEnvironment(\.dynamicTypeSize) { size in
            let sizes = DynamicTypeSize.allCases
            guard regular, size < .xxxLarge, let index = sizes.firstIndex(of: size) else { return }
            size = sizes[index + 1]
        }
    }
}

// MARK: - Buttons

/// Amber capsule with dark ink text (prominent), or a quiet card capsule.
/// Presses scale to 0.97 so the button feels like it heard you.
struct SunButtonStyle: ButtonStyle {
    var prominent = true
    var compact = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: compact ? nil : .infinity)
            .padding(.vertical, compact ? 10 : 14)
            .padding(.horizontal, compact ? 16 : 20)
            .foregroundStyle(prominent ? Theme.ink : Color.primary)
            .background(prominent ? Theme.accent : Theme.card, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(prominent ? 0 : 0.15), lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.5)
            // Pointer only (iPad); touch never shows it.
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.highlight)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// Press feedback for custom shapes like the status ring. A pointer lifts it
/// (iPad); give the label a `.hoverEffect` content shape to match its outline.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .hoverEffect(.lift)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

// MARK: - Small pieces

/// Colored capsule with a text label, so the state never relies on color alone.
/// Every chip is at least `minWidth` wide (scaled with Dynamic Type) with its
/// text centered, so "Active", "Not Active", "Pending" and the rest line up as
/// one size wherever they sit. Longer text (the Home test chip) just grows.
struct StatusChip: View {
    let text: String
    let color: Color

    @ScaledMetric(relativeTo: .caption) private var minWidth: CGFloat = 84

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minWidth: minWidth)
            .background(color.opacity(0.25), in: Capsule())
            .fixedSize()
    }
}

/// User text beside a status chip. At accessibility text sizes the chip moves below the text.
struct ChipRow<Label: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let chip: StatusChip
    @ViewBuilder let label: Label

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                label
                chip
            }
        } else {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 8)
                chip
            }
        }
    }
}

extension Partner {
    /// Every partner has a badge (1.6.0): Active once confirmed.
    var chip: StatusChip? {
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
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.coral)
        }
        .font(.footnote)
        .foregroundStyle(.primary)
    }
}

/// Shown in Settings while Sensitive Content Warning is off.
/// The parent owns the flag via `tracksSensitiveAnalysis(_:)`.
struct SensitiveContentCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Stronger detection", systemImage: "eye.slash")
                .font(.headline)
            Text("Open Settings, then turn on Sensitive Content Warning.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings", action: openAppSettings)
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
        }
        .sunCard()
    }
}

/// Lets a long address wrap at any '@' or '.' (zero-width spaces) as well as at
/// any character, instead of truncating.
extension String {
    var breakable: String {
        replacingOccurrences(of: "@", with: "\u{200B}@").replacingOccurrences(of: ".", with: ".\u{200B}")
    }
}

/// Opens this app's page in Settings (Settings → Apps → Sunshine).
@MainActor
func openAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
    }
}

/// Home and Settings: Safari monitoring is always on, so this is status only:
/// whether the extension has reported lately, when it last did, and the setup
/// checklist in a sheet. Home offers Check setup only while it's not active;
/// Settings (`alwaysShowsSetup`) always does.
struct SafariMonitoringCard: View {
    @Environment(OnboardingFlow.self) private var flow
    @Environment(AuthSession.self) private var auth
    var alwaysShowsSetup = false
    @State private var showsChecklist = false

    /// The extension can't be asked whether it's on, so it counts as
    /// monitoring while it has run in the last day.
    private static let monitoringWindow: TimeInterval = 24 * 60 * 60

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.everyMinute) { context in
                let seen = Self.lastSeen
                let active = seen.map { context.date.timeIntervalSince($0) < Self.monitoringWindow } ?? false
                VStack(alignment: .leading, spacing: 12) {
                    ChipRow(chip: active
                        ? StatusChip(text: "Active", color: Theme.sage)
                        : StatusChip(text: "Not Active", color: Theme.coral)
                    ) {
                        Label("Safari monitoring", systemImage: "safari")
                            .font(.headline)
                    }
                    Text(Self.status(seen))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if alwaysShowsSetup || !active {
                        Button("Check setup") {
                            showsChecklist = true
                        }
                        .buttonStyle(SunButtonStyle(prominent: false, compact: true))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sunCard()
        .sheet(isPresented: $showsChecklist) {
            NavigationStack {
                ScrollView {
                    SafariChecklist(restart: true)
                        .padding(24)
                        .environment(flow)
                        .environment(auth)
                }
                .sunScreen()
                .navigationTitle("Safari monitoring")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            showsChecklist = false
                        }
                    }
                }
            }
            // A form sheet on iPad; iPhone sheets are full width either way.
            .presentationSizing(.form)
        }
    }

    /// The extension's latest page ping or setup message.
    private static var lastSeen: Date? {
        let active = CaptureDefaults.safariActiveUntil?.addingTimeInterval(-CaptureSampling.safariActiveSeconds)
        return [active, CaptureDefaults.safariExtensionSeenAt].compactMap { $0 }.max()
    }

    private static func status(_ seen: Date?) -> String {
        guard let seen else { return "Not seen yet" }
        let today = Calendar.current.isDateInToday(seen)
        return "Last active " + seen.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
    }
}

/// Reads `Detector.sensitiveAnalysisEnabled` on appear and whenever the app
/// comes back to the foreground (e.g. from Settings).
private struct SensitiveAnalysisTracker: ViewModifier {
    @Binding var enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task {
                enabled = Detector.sensitiveAnalysisEnabled
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    enabled = Detector.sensitiveAnalysisEnabled
                }
            }
    }
}

extension View {
    func tracksSensitiveAnalysis(_ enabled: Binding<Bool>) -> some View {
        modifier(SensitiveAnalysisTracker(enabled: enabled))
    }
}
