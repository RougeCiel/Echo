import EchoKit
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
                SettingsFooter(Self.listenBrainzFooter)
            }
            .settingsHelp(Self.listenBrainzFooter)
            Section {
                AccountSection(kind: .lastFM)
            } header: {
                header("Last.fm")
            } footer: {
                SettingsFooter(Self.lastFMFooter)
            }
            .settingsHelp(Self.lastFMFooter)
            Section {
                AccountSection(kind: .libreFM)
            } header: {
                header("Libre.fm")
            }
            .settingsHelp("Connectez-vous avec le nom d'utilisateur et le mot de passe de votre compte libre.fm.")
        }
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .settingsPage("Scrobbling", symbol: "music.note.list",
                      intro: "Envoyez vos écoutes à ListenBrainz, Last.fm ou Libre.fm : votre historique y est gardé, avec ce que vous écoutez sur vos autres apps.")
    }

    #if os(tvOS)
    /// No pasting on Apple TV; an iPhone nearby offers its keyboard instead.
    private static let listenBrainzFooter = "Saisissez le jeton de votre profil ListenBrainz (listenbrainz.org › Paramètres) ; le clavier de votre iPhone peut servir. Pour un serveur Maloja, indiquez son adresse suivie de /apis/listenbrainz et une clé d'API Maloja."
    private static let lastFMFooter = "Last.fm demande une clé d'API propre à chaque application : créez-la sur last.fm/api/account/create, puis saisissez la clé et le secret ici avant de vous connecter."
    #else
    private static let listenBrainzFooter = "Collez le jeton de votre profil ListenBrainz (listenbrainz.org › Paramètres). Pour un serveur Maloja, indiquez son adresse suivie de /apis/listenbrainz et une clé d'API Maloja."
    private static let lastFMFooter = "Last.fm demande une clé d'API propre à chaque application : créez-la sur last.fm/api/account/create, puis collez la clé et le secret ici avant de vous connecter."
    #endif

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
                Button(role: .destructive) { center.signOut(kind) } label: {
                    Text("Se déconnecter").destructiveRowLabel()
                }
                .monoRow()
            } else {
                fields
                #if os(tvOS)
                // Above the button: nothing after the last row that takes the focus can be seen.
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Mono.warning)
                }
                #endif
                Button {
                    #if os(tvOS)
                    guard !working else { return }
                    guard canSignIn else { error = missingFields; return }
                    #endif
                    Task { await signIn() }
                } label: {
                    HStack {
                        Text("Se connecter")
                            #if !os(tvOS)
                            // Told from the empty fields above while it is disabled.
                            .font(MonoFont.body.weight(.semibold))
                            #endif
                        if working { Spacer(); ProgressView() }
                    }
                }
                #if os(tvOS)
                // Never disabled: a disabled button cannot take the focus, and
                // loses it when disabled under it. Pressed too early, it says
                // what is missing; while signing in, dimmed, it does nothing.
                .opacity(working ? 0.5 : 1)
                #else
                .disabled(working || !canSignIn)
                #endif
                .monoRow()
                #if !os(tvOS)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Mono.warning)
                        .monoRow()
                }
                #endif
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
        #if os(tvOS)
        // Rows with their label and value: a TV text field loses its label once filled.
        switch kind {
        case .listenBrainz:
            SettingsTextRow("Jeton", text: $token, secure: true)
            SettingsTextRow("Serveur", text: $serverURL, placeholder: "Par défaut (api.listenbrainz.org)")
        case .lastFM, .libreFM:
            if kind == .lastFM {
                SettingsTextRow("Clé d'API", text: $apiKey)
                SettingsTextRow("Secret", text: $apiSecret, secure: true)
            }
            SettingsTextRow("Nom d'utilisateur", text: $username)
            SettingsTextRow("Mot de passe", text: $password, secure: true)
        }
        #else
        switch kind {
        case .listenBrainz:
            SecureField("Jeton", text: $token, prompt: settingsPrompt("Jeton", mac: "Collez votre jeton"))
                .monoRow()
            TextField("Serveur", text: $serverURL,
                      prompt: settingsPrompt("api.listenbrainz.org", mac: "api.listenbrainz.org"))
                .modifier(PlainEntry())
                .monoRow()
        case .lastFM, .libreFM:
            if kind == .lastFM {
                TextField("Clé d'API", text: $apiKey, prompt: settingsPrompt("Clé d'API", mac: "Obligatoire"))
                    .modifier(PlainEntry())
                    .monoRow()
                SecureField("Secret", text: $apiSecret, prompt: settingsPrompt("Secret", mac: "Obligatoire"))
                    .monoRow()
            }
            TextField("Nom d'utilisateur", text: $username,
                      prompt: settingsPrompt("Nom d'utilisateur", mac: "Obligatoire"))
                .modifier(PlainEntry())
                .textContentType(.username)
                .monoRow()
            SecureField("Mot de passe", text: $password, prompt: settingsPrompt("Mot de passe", mac: "Obligatoire"))
                .textContentType(.password)
                .monoRow()
        }
        #endif
    }

    #if os(tvOS)
    private var missingFields: String {
        switch kind {
        case .listenBrainz: return "Saisissez d'abord votre jeton."
        case .lastFM: return "Saisissez d'abord la clé d'API, le secret, le nom d'utilisateur et le mot de passe."
        case .libreFM: return "Saisissez d'abord le nom d'utilisateur et le mot de passe."
        }
    }
    #endif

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
