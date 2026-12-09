import SwiftUI

/// Settings → Licenses (iOS's `LicensesView`): Sunshine's license and the notices of the models it ships or
/// downloads (Core/Licenses/ThirdPartyNotices.txt), shown in a sheet.
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private let notices: String = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(notices)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 520)
    }
}
