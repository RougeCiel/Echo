import MonochromeKit
import SwiftUI

/// Réglages › Scrobbling: the listener's ListenBrainz (or Maloja), Last.fm
/// and Libre.fm accounts.
struct ScrobblingView: View {
    @State private var center = ScrobbleCenter.shared

    var body: some View {
        Form {
            Section {
                AccountSection(kind: .listenBrainz)
            } header: {
                header("ListenBrainz")
            } footer: {
                Text("Colle le jeton de ton profil ListenBrainz (listenbrainz.org › Paramètres). Pour un serveur Maloja, indique son adresse suivie de /apis/listenbrainz et une clé d'API Maloja.")
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
                AccountSection(kind: .lastFM)
            } header: {
                header("Last.fm")
            } footer: {
                Text("Last.fm demande une clé d'API propre à chaque application : crée-la sur last.fm/api/account/create, puis colle la clé et le secret ici avant de te connecter.")
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
                AccountSection(kind: .libreFM)
            } header: {
                header("Libre.fm")
            }
        }
        .formStyle(.grouped)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle("Scrobbling")
    }

    private func header(_ text: String) -> some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
    }
}

private struct AccountSection: View {
    let kind: ScrobbleCenter.Kind
    @State private var center = ScrobbleCenter.shared
    @State private var token = ""
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Group {
            if let user = center.users[kind] {
                LabeledContent("Compte") { Text(user).foregroundStyle(Mono.mutedForeground) }
                    .monoRow()
                let waiting = center.queue.count(for: kind.rawValue)
                if waiting > 0 {
                    LabeledContent("En attente d'envoi") { Text("\(waiting)").monospacedDigit().foregroundStyle(Mono.mutedForeground) }
                        .monoRow()
                }
                if let problem = center.problems[kind] {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Mono.warning)
                        .monoRow()
                }
                Button("Se déconnecter", role: .destructive) { center.signOut(kind) }
                    .monoRow()
            } else {
                fields
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Text("Se connecter")
                        if working { Spacer(); ProgressView() }
                    }
                }
                .disabled(working || !canSignIn)
                .monoRow()
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Mono.warning)
                        .monoRow()
                }
            }
        }
        .onAppear {
            serverURL = center.listenBrainzURL
            apiKey = center.lastFMKey
            apiSecret = center.lastFMSecret
        }
    }

    @ViewBuilder
    private var fields: some View {
        switch kind {
        case .listenBrainz:
            SecureField("Jeton", text: $token).monoRow()
            TextField("Serveur", text: $serverURL, prompt: Text("api.listenbrainz.org"))
                .modifier(PlainEntry())
                .monoRow()
        case .lastFM, .libreFM:
            if kind == .lastFM {
                TextField("Clé d'API", text: $apiKey).modifier(PlainEntry()).monoRow()
                SecureField("Secret", text: $apiSecret).monoRow()
            }
            TextField("Nom d'utilisateur", text: $username)
                .modifier(PlainEntry())
                .textContentType(.username)
                .monoRow()
            SecureField("Mot de passe", text: $password)
                .textContentType(.password)
                .monoRow()
        }
    }

    private var canSignIn: Bool {
        switch kind {
        case .listenBrainz: return !token.trimmingCharacters(in: .whitespaces).isEmpty
        case .lastFM: return !apiKey.isEmpty && !apiSecret.isEmpty && !username.isEmpty && !password.isEmpty
        case .libreFM: return !username.isEmpty && !password.isEmpty
        }
    }

    private func signIn() async {
        working = true
        error = nil
        defer { working = false }
        do {
            switch kind {
            case .listenBrainz:
                try await center.signInListenBrainz(token: token, url: serverURL)
                token = ""
            case .lastFM, .libreFM:
                if kind == .lastFM { center.setLastFMApplication(key: apiKey, secret: apiSecret) }
                try await center.signIn(kind, username: username, password: password)
                password = ""
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// No capitals or corrections (addresses, user names, keys).
private struct PlainEntry: ViewModifier {
    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
    }
}
