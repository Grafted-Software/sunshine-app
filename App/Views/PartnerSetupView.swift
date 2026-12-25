import SwiftUI

/// Page 2: invite a partner. Continue needs one invited or active.
struct PartnerSetupView: View {
    let nav: OnboardingNav

    @State private var partners: [Partner] = []

    var body: some View {
        OnboardingPage(nav: nav, title: "Accountability partners", width: 680, icon: "person.2") {
            Text("We'll email them an invite. Reports start once they confirm.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            PartnersEditor(partners: $partners, allowsRemove: false)
                .sunCard()
        } footer: {
            Button("Continue", action: nav.next)
                .buttonStyle(SunButtonStyle())
                .disabled(!partners.contains { $0.status != "stopped" })
        }
    }
}

// MARK: - Shared partner pieces

struct PartnerRow: View {
    let partner: Partner

    var body: some View {
        // VoiceOver reads the full address as one element.
        Group {
            if let chip = partner.chip {
                ChipRow(chip: chip) { email }
            } else {
                email
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var email: some View {
        Text(partner.email.breakable)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Partner list, invite field and (in Settings) remove with confirmation.
/// Loads the list from the server when it appears.
struct PartnersEditor: View {
    @Environment(AuthSession.self) private var auth

    @Binding var partners: [Partner]
    let allowsRemove: Bool

    @State private var draft = ""
    @State private var busy = false
    @State private var error: String?
    @State private var toRemove: Partner?
    /// `ServerSettings.guardian`: a teen's reports are held.
    @State private var guardian: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GuardianNote(guardian: guardian)
            HStack(spacing: 8) {
                TextField("name@example.com", text: $draft)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .submitLabel(.send)
                    .onSubmit(invite)
                    .sunField()
                    .accessibilityLabel("Partner's email")
                Button("Invite", action: invite)
                    .buttonStyle(SunButtonStyle(compact: true))
                    .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let error {
                ErrorText(error)
            }

            // The invite field leads, so the keyboard never covers it and new
            // invites appear right under it.
            if !partners.isEmpty {
                Divider()
            }
            ForEach(partners) { partner in
                HStack(spacing: 8) {
                    PartnerRow(partner: partner)
                    if allowsRemove {
                        Button {
                            toRemove = partner
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                                .contentShape(.hoverEffect, Circle())
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .disabled(busy)
                        .accessibilityLabel("Remove \(partner.email)")
                    }
                }
            }
        }
        .task {
            await reload()
        }
        .confirmationDialog(
            "Remove \(toRemove?.email ?? "this partner")?",
            isPresented: Binding(
                get: { toRemove != nil },
                set: { if !$0 { toRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: toRemove
        ) { partner in
            Button("Remove", role: .destructive) {
                remove(partner)
            }
            Button("Cancel", role: .cancel) {}
        } message: { partner in
            Text(partner.status == "active"
                ? "We'll email them to let them know they won't get your reports anymore."
                : "Their invite will be canceled.")
        }
    }

    private func reload() async {
        guard let api = auth.api else { return }
        do {
            partners = try await api.partners()
            guardian = try await api.settings().guardian
        } catch {
            self.error = ErrorCopy.message(for: error)
        }
    }

    private func invite() {
        let address = draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard address.range(of: "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", options: .regularExpression) != nil else {
            error = "That email doesn't look quite right. Please check it."
            return
        }
        guard let api = auth.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                let added = try await api.addPartner(email: address)
                partners.removeAll { $0.id == added.id }
                partners.append(added)
                partners.sort { $0.email < $1.email }
                draft = ""
            } catch {
                self.error = ErrorCopy.message(for: error)
                // The server keeps the pending row even when the email fails.
                await reload()
            }
        }
    }

    private func remove(_ partner: Partner) {
        guard let api = auth.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.removePartner(id: partner.id)
            } catch APIError.http(404, _) {
                // Already gone; the reload below shows that.
            } catch APIError.http(502, _) {
                error = "We couldn't email them, so they're still on your list. Please try again later."
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
            await reload()
        }
    }
}
