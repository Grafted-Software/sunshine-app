import SwiftUI

/// "Sunshine saw something concerning" was tapped: Home opens Reports.
@Observable
final class ReportsLaunch {
    static let shared = ReportsLaunch()
    var open = false
}

/// Every alert the user's partners were sent (or will be, in the next report),
/// the last 30 days, worded by the server exactly as the emails word it, so a
/// false alarm reaches the user first. Each one can be marked as a false
/// alarm, which the partners see in a report.
struct ReportsView: View {
    @Environment(AuthSession.self) private var auth

    @State private var items: [AlertReport] = []
    @State private var days = 30
    @State private var loaded = false
    @State private var failed = false
    /// Alerts whose false-alarm mark is being saved.
    @State private var saving: Set<String> = []
    @State private var saveFailed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // The user's own copy (CLAUDE.md).
                Text("These were captured by Sunshine and will be in your next report to your accountability partners. If you think one was flagged incorrectly, press “False alarm” and your partners will see that. As always, we recommend talking to your partners first about anything even potentially concerning, so they can help you find victory.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !loaded {
                    ProgressView()
                        .padding(.top, 40)
                } else if waiting.isEmpty {
                    Text(failed ? "Couldn't load your flagged events." : "Nothing is waiting for your next report.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                }
                ForEach(waiting) { item in
                    ReportRow(item: item, saving: saving.contains(item.id)) { falseAlarm in
                        Task { await setFalseAlarm(item, falseAlarm) }
                    }
                }
            }
            .padding(24)
            .readableColumn(Theme.column)
        }
        .sunScreen()
        .navigationTitle("Flagged events")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .alert("Couldn't save that", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
    }

    /// Only what the next report will carry: an alert a report has already
    /// sent isn't shown (an urgent one emailed at once is, until its report).
    private var waiting: [AlertReport] {
        items.filter { $0.status != "reported" }
    }

    private func setFalseAlarm(_ item: AlertReport, _ falseAlarm: Bool) async {
        guard let api = auth.api, !saving.contains(item.id) else { return }
        saving.insert(item.id)
        defer { saving.remove(item.id) }
        do {
            try await api.setFalseAlarm(id: item.id, falseAlarm)
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].falseAlarm = falseAlarm
            }
        } catch APIError.http(status: 409, code: _) {
            // A report already showed the mark: show it as it stands.
            await load()
        } catch {
            saveFailed = true
        }
    }

    private func load() async {
        guard let api = auth.api else { return }
        do {
            let result = try await api.reports()
            items = result.items
            days = result.days
            failed = false
        } catch {
            failed = true
        }
        loaded = true
    }
}

/// One alert: where, what, how strong the evidence was, when, what became of
/// it, and its false-alarm mark.
private struct ReportRow: View {
    let item: AlertReport
    let saving: Bool
    let setFalseAlarm: (Bool) -> Void

    private var marked: Bool { item.falseAlarm == true }
    private var locked: Bool { item.falseAlarmLocked == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.place)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 8)
                chip
            }
            Text(item.what.prefix(1).uppercased() + item.what.dropFirst())
            if !details.isEmpty {
                Text(details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text("\(item.at.formatted(date: .abbreviated, time: .shortened)) · \(status)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            // Test events aren't reported as alerts; a server before Nov 5 sends no mark.
            if !item.test, item.falseAlarm != nil {
                falseAlarmRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sunCard()
    }

    /// The mark and its button. Partners see a mark once a report shows it;
    /// from then on it stays.
    @ViewBuilder
    private var falseAlarmRow: some View {
        HStack(spacing: 10) {
            if marked {
                StatusChip(text: "False alarm", color: Theme.sage)
            }
            Spacer(minLength: 0)
            if saving {
                ProgressView()
            } else if !locked {
                Button(marked ? "Undo false alarm" : "False alarm") {
                    setFalseAlarm(!marked)
                }
                .buttonStyle(SunButtonStyle(prominent: false, compact: true))
            }
        }
        .padding(.top, 4)
        if marked {
            Text(locked ? "Your partners saw this in a report." : "Your partners will see this in your next report.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// The badges the emails use.
    private var chip: StatusChip {
        if item.test { return StatusChip(text: "Test", color: Theme.sage) }
        return item.tier == "urgent" ? StatusChip(text: "Urgent", color: Theme.coral) : StatusChip(text: "Concerning", color: Theme.accent)
    }

    private var details: String {
        [item.evidence, item.confidence].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var status: String {
        switch item.status {
        case "emailed": return "Sent to your partners"
        case "reported":
            let when = item.reportedAt.map { " · \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            return "Sent in your report\(when)"
        default: return "In your next report"
        }
    }
}
