import SwiftUI

/// "Use a different server" from Sign in: the address of a self-hosted Sunshine
/// server. Connect checks it signs in with a username and password, then
/// returns to Sign in with it. Back returns unchanged. While typing, the icon
/// shrinks and the field stays scrolled clear of the keyboard.
struct ServerConnectView: View {
    let current: ServerConfig?
    let onConnect: (ServerConfig) -> Void
    let onBack: () -> Void

    @State private var urlText: String
    @State private var checking = false
    @State private var error: String?
    @FocusState private var fieldFocused: Bool

    private var large = LargeScreen()

    init(current: ServerConfig?, onConnect: @escaping (ServerConfig) -> Void, onBack: @escaping () -> Void) {
        self.current = current
        self.onConnect = onConnect
        self.onBack = onBack
        _urlText = State(initialValue: current?.mode == .selfHosted ? current?.baseURL.absoluteString ?? "" : "")
    }

    var body: some View {
        let compact = fieldFocused && !large.isOn
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: compact ? 18 : 24) {
                        ZStack {
                            Circle()
                                .fill(Theme.accent.opacity(0.12))
                            Circle()
                                .fill(Theme.accent.opacity(0.18))
                                .padding(24)
                            Image(systemName: "server.rack")
                                .font(.system(size: compact ? 30 : 48))
                                .foregroundStyle(Theme.accent)
                        }
                        .frame(width: compact ? 92 : 150, height: compact ? 92 : 150)
                        .accessibilityHidden(true)

                        VStack(spacing: 10) {
                            Text("Self-hosted server")
                                .font(large.isOn ? .largeTitle.bold() : .title.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("Enter the IP address or domain name for a Sunshine server")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.center)

                        VStack(alignment: .leading, spacing: 10) {
                            TextField("sunshine.example.com or 192.168.1.50", text: $urlText)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .textContentType(.URL)
                                .submitLabel(.go)
                                .focused($fieldFocused)
                                .onSubmit(connect)
                                .padding(14)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .accessibilityLabel("Server address")
                            if let error {
                                ErrorText(error)
                            }
                        }
                        .id("field")

                        if large.isOn {
                            buttons
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(large.isOn ? 40 : 24)
                    .readableColumn(560)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollDismissesKeyboard(.interactively)
                .animation(.easeOut(duration: 0.25), value: compact)
                // Once the keyboard has shrunk the scroll view, keep the field
                // (and its error) in view above it.
                .onChange(of: fieldFocused) { _, focused in
                    guard focused else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("field", anchor: .center)
                        }
                    }
                }
            }

            // iPhone: pinned to the bottom (above the keyboard), within thumb reach.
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
        .onAppear {
            fieldFocused = true
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: connect) {
            if checking {
                ProgressView()
                    .tint(Theme.ink)
            } else {
                Text("Connect")
            }
        }
        .buttonStyle(SunButtonStyle())
        .accessibilityLabel("Connect")
        .disabled(checking || urlText.trimmingCharacters(in: .whitespaces).isEmpty)

        Button("Back", action: onBack)
            .buttonStyle(SunButtonStyle(prominent: false))
            .disabled(checking)
    }

    private func connect() {
        error = nil
        guard !checking, !urlText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let url = Self.serverURL(from: urlText) else {
            error = "That doesn't look like a web address. Try something like https://sunshine.example.com."
            return
        }
        checking = true
        Task {
            defer { checking = false }
            do {
                let info = try await SunshineAPI(baseURL: url).info()
                guard info.auth == "local" else {
                    error = "This server signs in on the web. Go back and continue with Sunshine instead."
                    return
                }
                onConnect(ServerConfig(mode: .selfHosted, baseURL: url))
            } catch {
                self.error = ErrorCopy.message(for: error)
            }
        }
    }

    /// With no scheme typed, a domain name gets `https://` and an IPv4 address
    /// (`100.64.0.10:8092`) gets `http://`, since IP-only servers rarely
    /// have a certificate. Type the scheme to choose either.
    private static func serverURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let isIPv4 = trimmed.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        let withScheme = trimmed.contains("://") ? trimmed : (isIPv4 ? "http://" : "https://") + trimmed
        guard let url = URL(string: withScheme),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}
