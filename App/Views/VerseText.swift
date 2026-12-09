import SwiftUI

/// Home, under the cards: one Bible verse in quiet centered text, a new one
/// each time the app opens.
struct VerseText: View {
    private struct Verse: Hashable {
        let text: String
        let reference: String
    }

    private static let verses = [
        Verse(
            text: "And the peace of God, which passeth all understanding, shall keep your hearts and minds through Christ Jesus.",
            reference: "Philippians 4:7"
        ),
        Verse(
            text: "Now the God of hope fill you with all joy and peace in believing, that ye may abound in hope, through the power of the Holy Ghost.",
            reference: "Romans 15:13"
        ),
        Verse(
            text: "For God so loved the world, that he gave his only begotten Son, that whosoever believeth in him should not perish, but have everlasting life.",
            reference: "John 3:16 (KJV)"
        ),
    ]

    /// Standard defaults: which verse shows, moved on by `advance()`.
    private static let indexKey = "verseIndex"

    @AppStorage(VerseText.indexKey) private var index = 0

    /// The next verse. Called at launch and on each return from the background,
    /// so every open of the app shows a new one.
    static func advance() {
        let defaults = UserDefaults.standard
        defaults.set((defaults.integer(forKey: indexKey) + 1) % verses.count, forKey: indexKey)
    }

    var body: some View {
        let verse = Self.verses[index % Self.verses.count]
        VStack(spacing: 6) {
            Text(verse.text)
                .font(.system(.footnote, design: .serif).italic())
                .fixedSize(horizontal: false, vertical: true)
            Text("~ \(verse.reference)")
                .font(.caption)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .accessibilityElement(children: .combine)
    }
}
