import SwiftUI

/// Settings → Licenses: Sunshine's license and the notices of the models it ships or downloads
/// (Core/Licenses/ThirdPartyNotices.txt). LOVOO's BSD licence and Marqo's Apache licence require these notices to
/// travel with the app. The Mac has its own copy in mac/Sources/Views/LicensesView.swift.
struct LicensesView: View {
    private let notices: String = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    var body: some View {
        ScrollView {
            Text(notices)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: Theme.column, alignment: .leading)
                .padding()
                .frame(maxWidth: .infinity)
        }
        .sunScreen()
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}
