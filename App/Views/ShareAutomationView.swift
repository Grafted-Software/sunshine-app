import FamilyControls
import SwiftUI

/// Settings → Share automation (iOS 1.7.10, idea S2 = SB2): the shortcut that asks to
/// share when a monitored app opens, ready made since Dec 23. On iOS 27 a shared shortcut
/// brings its automation along, switched off, and asks for its apps as it's added.
/// Sunshine can't add it itself, nor tell Shortcuts which apps are monitored, so this
/// draws them (`Label` with a Screen Time token) for the user to choose the same ones.
/// Every line says how to use it (CLAUDE.md: no static prose).
struct ShareAutomationView: View {
    /// The ready-made shortcut's iCloud link (docs/PROJECT.md, "The ready-made shortcut").
    private static let shortcut = URL(string: "https://www.icloud.com/shortcuts/9ead8924314747da98eb279af6219e77")!

    @Environment(\.openURL) private var openURL
    @State private var picking = false
    /// When the shortcut last asked; nil until it has.
    @State private var askedAt: Date?
    /// One app's column, wide enough for most names.
    @ScaledMetric private var appWidth: CGFloat = 120

    private var large = LargeScreen()
    private var blocker: AppBlocker { AppBlocker.shared }

    var body: some View {
        let picked = blocker.selection
        let chosen = blocker.approved && !(picked.applicationTokens.isEmpty && picked.categoryTokens.isEmpty)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Choose the apps to monitor", done: chosen) {
                    if chosen {
                        apps(picked)
                    }
                    Button(chosen ? "Change apps" : "Choose apps") {
                        picking = true
                    }
                    .buttonStyle(SunButtonStyle(prominent: !chosen, compact: true))
                }
                step(2, "Add the shortcut", done: askedAt != nil) {
                    detail("When Shortcuts asks for apps, choose the ones above. Turn on the automation, then tap Add Shortcut.")
                    if !picked.categoryTokens.isEmpty {
                        detail("For a category, choose each of its apps.")
                    }
                    Button("Add to Shortcuts") {
                        openURL(Self.shortcut)
                    }
                    .buttonStyle(SunButtonStyle(prominent: chosen && askedAt == nil, compact: true))
                }
                step(3, "Open one of these apps", done: askedAt != nil) {
                    detail("Sunshine asks to share your screen, then takes you back.")
                    if let askedAt {
                        detail("Last asked \(askedAt.formatted(.relative(presentation: .named)))")
                    }
                }
            }
            .padding(large.isOn ? 40 : 24)
            .readableColumn(680)
        }
        .sunScreen()
        .navigationTitle("Share automation")
        .navigationBarTitleDisplayMode(.inline)
        .appsPicker(isPresented: $picking)
        .task {
            while !Task.isCancelled {
                askedAt = AskFirst.isOn ? AskFirst.shortcutSeenAt : CaptureDefaults.shortcutAskedAt
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func step<Content: View>(
        _ number: Int,
        _ title: String,
        done: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            StepBadge(number: number, done: done)
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                    .accessibilityValue(done ? "Done" : "Not done")
                content()
            }
            .padding(.top, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sunCard()
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Icons and names, which only iOS knows. Not the websites: an automation can't cover them.
    private func apps(_ picked: FamilyActivitySelection) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: appWidth), alignment: .leading)],
            alignment: .leading,
            spacing: 10
        ) {
            ForEach(Array(picked.applicationTokens), id: \.self) { app in
                Label(app)
            }
            ForEach(Array(picked.categoryTokens), id: \.self) { category in
                Label(category)
            }
        }
        .lineLimit(1)
    }
}
