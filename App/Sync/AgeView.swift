import SwiftUI

/// Before Sign in, on iPhone, iPad and Mac: the age group. Someone under 13 stops here, and so does a teen where
/// Sunshine isn't open to teens yet. Nothing is sent until they sign in.
struct AgeView: View {
    @Environment(AuthSession.self) private var auth
    /// The server the sign-in will go to: it says whether teens can join from this country.
    let server: ServerConfig

    @State private var choice: AgeGroup?
    @State private var noTeens = false
    @State private var busy = false
    @State private var error: String?

    private static let options: [(AgeGroup, String)] = [
        (.child, "Under 13"), (.teen, "13 to 17"), (.adult, "18 or older")
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if auth.age == .child {
                        if auth.isSignedIn {
                            message("Your account can't be used. Delete it to erase what's stored on the server.")
                        }
                    } else if !noTeens {
                        picker
                    }
                    if let error {
                        ErrorText(error)
                    }
                }
                .padding(32)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            footer
                .frame(maxWidth: 420)
                .padding(24)
        }
        .sunScreen()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private var title: String {
        if auth.age == .child { return "Sunshine is for ages 13 and up" }
        return noTeens ? "Sunshine isn't open to teens in your country yet" : "How old are you?"
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var picker: some View {
        VStack(spacing: 10) {
            ForEach(Self.options, id: \.0) { group, label in
                Button {
                    choice = group
                } label: {
                    HStack {
                        Text(label)
                        Spacer()
                        Image(systemName: choice == group ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(choice == group ? Theme.accent : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(16)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice == group ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if auth.age == .child {
            if auth.isSignedIn {
                Button("Delete account", role: .destructive, action: deleteAccount)
                    .buttonStyle(SunButtonStyle())
                    .disabled(busy)
            }
        } else if noTeens {
            Button("Back") { noTeens = false }
                .buttonStyle(SunButtonStyle(prominent: false))
        } else {
            Button("Continue", action: next)
                .buttonStyle(SunButtonStyle())
                .disabled(choice == nil || busy)
        }
    }

    private func next() {
        guard let choice, !busy else { return }
        error = nil
        guard choice == .teen else {
            auth.setAge(choice)
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                if try await SunshineAPI(baseURL: server.baseURL).teensCanJoin() {
                    auth.setAge(.teen)
                } else {
                    noTeens = true
                }
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }

    private func deleteAccount() {
        guard let api = auth.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.deleteAccount()
                auth.signOut()
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }
}

/// Above the sign-in buttons: the terms, and the way back to the age question.
struct SignInTerms: View {
    @Environment(AuthSession.self) private var auth

    var body: some View {
        VStack(spacing: 0) {
            terms
            if auth.age != nil, !auth.ageFromStore {
                Button {
                    auth.setAge(nil)
                } label: {
                    Text("Change your age")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var terms: some View {
        Text(LocalizedStringKey(
            "By signing in you agree to the [terms](\(ServerConfig.termsURL)) and [privacy policy](\(ServerConfig.privacyPolicyURL))." as String
        ))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .tint(Color.primary)
            .frame(maxWidth: .infinity)
    }
}

/// In the partners card while a teen's reports are held (`ServerSettings.guardian`).
struct GuardianNote: View {
    let guardian: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var text: String? {
        switch guardian {
        case "needed": return "Invite a parent or guardian first. Nothing is reported until they confirm."
        case "region": return "Sunshine isn't open to teens in your country yet, so nothing is reported."
        default: return nil
        }
    }
}
