import SwiftUI

struct ConsoleLogView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Log is empty." : text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Console log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ShareLink(item: CaptureLog.fileURL) {
                Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel("Share log")
            Button("Clear") {
                CaptureLog.clear()
                text = CaptureLog.contents()
            }
        }
        .onAppear {
            text = CaptureLog.contents()
        }
        .refreshable {
            text = CaptureLog.contents()
        }
    }
}

#Preview {
    NavigationStack {
        ConsoleLogView()
    }
}
