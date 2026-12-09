import SwiftUI
import UIKit

struct SignInView: View {
    @Environment(AuthSession.self) private var auth

    let server: ServerConfig
    let onSignedIn: () -> Void
    let onChangeServer: () -> Void

    @State private var creating = false
    @State private var username = ""
    @State private var password = ""
    @State private var name = ""
    @State private var email = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case username, password, name, email
    }

    private var large = LargeScreen()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if server.mode == .managed {
                            managedHero
                        } else {
                            VStack(spacing: 6) {
                                Text(title)
                                    .font(large.isOn ? .largeTitle.bold() : .title.bold())
                                    .accessibilityAddTraits(.isHeader)
                                Text(server.baseURL.absoluteString)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            localForm
                        }

                        if let error {
                            ErrorText(error)
                        }

                        if large.isOn {
                            buttons
                        }
                    }
                    .padding(large.isOn ? 40 : 24)
                    .readableColumn(560)
                    // iPad hardware keyboards: Return in any field signs in.
                    .onSubmit {
                        if large.isOn && !busy && canSubmit {
                            submit()
                        }
                    }
                }
                // Short enough to sit centered above the buttons; with the keyboard
                // up it scrolls instead.
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollDismissesKeyboard(.interactively)
                // Keeps the focused field clear of the keyboard: scrolls it to the
                // middle once the keyboard has shrunk the scroll view.
                .onChange(of: focus) { _, field in
                    guard let field else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(field, anchor: .center)
                        }
                    }
                }
            }

            // iPhone: pinned to the bottom, within thumb reach.
            if !large.isOn {
                VStack(spacing: 10) {
                    buttons
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
        }
        .sunScreen()
        .toolbar(.hidden, for: .navigationBar)
    }

    /// Managed: the sun in a soft halo, the title, how sign-in works, and the
    /// server it goes to.
    private var managedHero: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.12))
                Circle()
                    .fill(Theme.accent.opacity(0.18))
                    .padding(24)
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 150, height: 150)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(title)
                    .font(large.isOn ? .largeTitle.bold() : .title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("You'll sign in on a secure web page, then come right back here.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(Theme.sage)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sunshine")
                        .font(.subheadline.weight(.semibold))
                    Text(server.baseURL.host() ?? server.baseURL.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: submit) {
            if busy {
                ProgressView()
                    .tint(Theme.ink)
            } else {
                Text(buttonTitle)
            }
        }
        .buttonStyle(SunButtonStyle())
        .accessibilityLabel(buttonTitle)
        .disabled(busy || !canSubmit)

        Button("Use a different server", action: onChangeServer)
            .buttonStyle(SunButtonStyle(prominent: false))
            .disabled(busy)
    }

    private var title: String {
        if server.mode == .managed { return "Sign in to Sunshine" }
        return creating ? "Create your account" : "Sign in"
    }

    private var buttonTitle: String {
        if server.mode == .managed { return "Continue" }
        return creating ? "Create account" : "Sign in"
    }

    private var localForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.username)
                .focused($focus, equals: .username)
                .padding(14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .id(Field.username)
            SecureField("Password", text: $password)
                .textContentType(creating ? UITextContentType.newPassword : UITextContentType.password)
                .focused($focus, equals: .password)
                .padding(14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .id(Field.password)

            if creating {
                TextField("Your name", text: $name)
                    .textContentType(.name)
                    .focused($focus, equals: .name)
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .id(Field.name)
                TextField("Email (optional)", text: $email)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .focused($focus, equals: .email)
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .id(Field.email)
                Text("Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores. Passwords need at least 10 characters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(creating ? "Have an account? Sign in" : "New here? Create an account") {
                withAnimation(.easeOut(duration: 0.2)) {
                    creating.toggle()
                    error = nil
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .underline()
            .disabled(busy)
            .frame(maxWidth: .infinity)
        }
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var canSubmit: Bool {
        if server.mode == .managed { return true }
        if trimmedUsername.isEmpty || password.isEmpty { return false }
        return !creating || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        error = nil
        if server.mode == .selfHosted && creating {
            guard trimmedUsername.range(of: "^[a-z0-9._-]{3,32}$", options: .regularExpression) != nil else {
                error = "Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores."
                return
            }
            guard password.count >= 10 else {
                error = "Passwords need at least 10 characters."
                return
            }
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                switch (server.mode, creating) {
                case (.managed, _):
                    try await auth.signInManaged()
                case (.selfHosted, false):
                    try await auth.signInLocal(
                        baseURL: server.baseURL,
                        username: trimmedUsername,
                        password: password
                    )
                case (.selfHosted, true):
                    let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
                    try await auth.register(
                        baseURL: server.baseURL,
                        username: trimmedUsername,
                        password: password,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        email: trimmedEmail.isEmpty ? nil : trimmedEmail
                    )
                }
                password = ""
                onSignedIn()
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }
}
