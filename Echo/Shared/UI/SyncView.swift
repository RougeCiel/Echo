import EchoKit
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Réglages › Synchronisation: the shared folder, the Wi-Fi and its code,
/// the devices met, and « Synchroniser maintenant ».
struct SyncView: View {
    @State private var center = SyncCenter.shared
    @State private var choosingFolder = false
    @State private var enteringCode = false
    @State private var typedCode = ""
    @State private var badCode = false
    @State private var copied = false
    #if os(tvOS)
    /// The device whose « Oublier » is being confirmed.
    @State private var forgetting: SyncCenter.Device?
    @FocusState private var wifiFocused: Bool
    #endif

    var body: some View {
        Form {
            overview
            thisDevice
            #if !os(tvOS)
            folderSection
            #endif
            nearbySection
            if !center.devices.isEmpty { devicesSection }
        }
        #if os(tvOS)
        // The Wi-Fi switch is focused first, not the name.
        .defaultFocus($wifiFocused, true)
        .confirmationDialog("Oublier « \(forgetting?.name ?? "") » ?", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
        ), titleVisibility: .visible, presenting: forgetting) { device in
            Button("Oublier cet appareil", role: .destructive) { center.forget(device) }
        }
        #endif
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { center.chooseFolder(url) }
        }
        #endif
        .background(Mono.background.ignoresSafeArea())
        .settingsPage("Synchronisation", symbol: "arrow.triangle.2.circlepath", intro: Self.intro)
        .alert("Code d'un autre appareil", isPresented: $enteringCode) {
            TextField("ABCD-EFGH-JKLM", text: $typedCode)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
            Button("Annuler", role: .cancel) { typedCode = "" }
            Button("Utiliser") {
                badCode = !center.useCode(typedCode)
                typedCode = ""
            }
        } message: {
            Text("Le code affiché dans Réglages › Synchronisation sur votre autre appareil.")
        }
        .alert("Ce n'est pas un code Echo", isPresented: $badCode) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Un code compte 12 lettres et chiffres, par exemple ABCD-EFGH-JKLM. Il n'y a ni 0, ni 1, ni O, ni I.")
        }
    }

    // MARK: Overview

    private var overview: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 20 * Metrics.scale, weight: .semibold))
                    .foregroundStyle(center.isOn ? Mono.primaryForeground : Mono.mutedForeground)
                    .frame(width: 44 * Metrics.scale, height: 44 * Metrics.scale)
                    .background(Circle().fill(center.isOn ? Mono.foreground : Mono.secondary))
                    .symbolEffect(.pulse, isActive: center.isSyncing)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Vos appareils, synchronisés").font(MonoFont.body.weight(.semibold))
                    statusLine
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .monoRow()
            if center.isOn {
                Button {
                    center.syncNow()
                } label: {
                    Label("Synchroniser maintenant", systemImage: "arrow.clockwise")
                }
                .disabled(center.isSyncing)
                .monoRow()
            }
        } footer: {
            SettingsFooter(Self.overviewFooter)
        }
        .settingsHelp(Self.overviewFooter)
    }

    #if os(tvOS)
    /// Shown first, the Wi-Fi switch focused: how to pair this Apple TV.
    private static let intro = "Titres aimés, albums, playlists, historique d'écoute, récap et goûts, sur tous vos appareils, sans serveur ni compte. Activez « Sur le même Wi-Fi » ici et sur votre iPhone, votre iPad ou votre Mac, puis saisissez-y le code de cette Apple TV : dès qu'ils sont ouverts sur le même réseau, ils se synchronisent."
    #else
    private static let intro = overviewFooter
    #endif

    private static let overviewFooter = "Titres aimés, albums, artistes suivis, playlists et dossiers, historique d'écoute, récap et goûts. Sans serveur ni compte : vos appareils s'échangent directement leurs données. Les réglages restent propres à chaque appareil."

    @ViewBuilder
    private var statusLine: some View {
        Group {
            if !center.isOn {
                Text(Self.offHint)
            } else if center.isSyncing {
                Text("Synchronisation…")
            } else if case .failed(let message) = center.status {
                Text(message).foregroundStyle(Mono.warning)
            } else if let last = center.lastSync {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("Synchronisé \(Self.relative(last, now: context.date))")
                }
            } else {
                Text("Activée")
            }
        }
        .font(MonoFont.secondary)
        .foregroundStyle(Mono.mutedForeground)
    }

    #if os(tvOS)
    private static let offHint = "Désactivée : activez la synchronisation sur le Wi-Fi ci-dessous."
    #else
    private static let offHint = "Désactivée : choisissez un dossier partagé ou le Wi-Fi ci-dessous."
    #endif

    // MARK: This device

    private var thisDevice: some View {
        Section {
            #if os(tvOS)
            SettingsTextRow("Nom", text: $center.deviceName)
            #else
            LabeledContent("Nom") {
                TextField("Nom", text: $center.deviceName)
                    // The row already says it: the Mac wrote « Nom » twice.
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
            }
            .monoRow()
            #endif
        } header: {
            LibraryHeader("Cet appareil")
        } footer: {
            SettingsFooter(Self.nameFooter)
        }
        .settingsHelp(Self.nameFooter)
    }

    private static let nameFooter = "Le nom sous lequel vos autres appareils le voient."

    // MARK: Shared folder

    #if !os(tvOS)
    private var folderSection: some View {
        Section {
            if let name = center.folderName {
                LabeledContent("Dossier") {
                    Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(Mono.mutedForeground)
                }
                .monoRow()
                Button { choosingFolder = true } label: {
                    Label("Changer de dossier…", systemImage: "folder")
                }
                .monoRow()
                Button(role: .destructive) { center.stopFolder() } label: {
                    Label("Ne plus utiliser ce dossier", systemImage: "folder.badge.minus")
                }
                .monoRow()
            } else {
                step(1, "Dans iCloud Drive, Dropbox, Google Drive ou OneDrive, créez un dossier, par exemple « Echo ».")
                step(2, "Choisissez-le ici.")
                step(3, "Choisissez le même dossier sur chacun de vos autres appareils.")
                Button { choosingFolder = true } label: {
                    Label("Choisir un dossier…", systemImage: "folder.badge.plus")
                        .font(MonoFont.body.weight(.semibold))
                }
                .monoRow()
            }
        } header: {
            LibraryHeader("Dossier partagé")
        } footer: {
            Text("Recommandé. Chaque appareil y dépose un fichier, et lit ceux des autres à son ouverture, puis toutes les minutes : ils n'ont pas besoin d'être allumés en même temps. Le dossier peut aussi être créé depuis la fenêtre de choix.")
                .foregroundStyle(Mono.mutedForeground)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)")
                .font(MonoFont.secondary.weight(.bold))
                .foregroundStyle(Mono.primaryForeground)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Mono.foreground))
            Text(text).font(MonoFont.secondary).foregroundStyle(Mono.foreground)
                .fixedSize(horizontal: false, vertical: true)
                // The line between two steps starts under the text, not in
                // the middle of the number's disc.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 2)
        .monoRow()
    }
    #endif

    // MARK: Wi-Fi

    private var nearbySection: some View {
        Section {
            Toggle("Sur le même Wi-Fi", isOn: $center.nearbyEnabled)
                #if os(tvOS)
                .focused($wifiFocused)
                #endif
                .monoRow()
            if center.nearbyEnabled {
                Toggle("Recevoir les téléchargements", isOn: $center.receivesDownloads)
                    .monoRow()
                if center.receivesDownloads, center.lacksSpace {
                    Label("Pas assez de place pour tout recevoir", systemImage: "exclamationmark.circle")
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.warning)
                        .monoRow()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Code de jumelage").font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                    Text(center.code)
                        .font(.system(size: 26 * Metrics.scale, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Mono.foreground)
                        #if !os(tvOS)
                        .textSelection(.enabled)
                        #endif
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .monoRow()
                #if !os(tvOS)
                Button {
                    copy(center.code)
                    copied = true
                } label: {
                    Label(copied ? "Copié" : "Copier le code", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .monoRow()
                #endif
                #if os(tvOS)
                // Above the button: after the last row that takes the focus,
                // nothing can be scrolled into view on Apple TV.
                nearbyNow
                #endif
                Button {
                    enteringCode = true
                } label: {
                    Label("Saisir le code d'un autre appareil…", systemImage: "keyboard")
                }
                .monoRow()
                #if !os(tvOS)
                nearbyNow
                #endif
            }
        } header: {
            LibraryHeader("Wi-Fi")
        } footer: {
            SettingsFooter(Self.nearbyFooter)
        }
        .settingsHelp(Self.nearbyFooter)
    }

    /// The devices of this code on the network right now, or the search.
    @ViewBuilder
    private var nearbyNow: some View {
        if center.nearbyNow.isEmpty {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Recherche de vos appareils sur ce réseau…")
                    .font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
            }
            .monoRow()
        } else {
            ForEach(center.nearbyNow.sorted { $0.value < $1.value }, id: \.key) { _, name in
                HStack(spacing: 10) {
                    Circle().fill(Color.green).frame(width: 8, height: 8)
                    Text(name)
                    Spacer()
                    Text("À proximité").font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                }
                .monoRow()
            }
        }
    }

    #if os(tvOS)
    private static let nearbyFooter = "Activez-le aussi sur votre iPhone, votre iPad ou votre Mac, et saisissez-y le code de cette Apple TV (c'est plus simple qu'à la télécommande). Dès que les appareils sont ouverts sur le même réseau, ils se synchronisent. Ce qu'ils s'envoient est chiffré avec ce code. « Recevoir les téléchargements » copie ici les musiques téléchargées sur vos autres appareils."
    #else
    private static let nearbyFooter = "Activez-le sur chacun de vos appareils, puis saisissez partout le même code : celui de l'un d'eux. Dès que les appareils sont ouverts sur le même réseau, ils se synchronisent, Apple TV comprise. Ce qu'ils s'envoient est chiffré avec ce code. « Recevoir les téléchargements » copie ici les musiques téléchargées sur vos autres appareils."
    #endif

    // MARK: Devices

    private var devicesSection: some View {
        Section {
            ForEach(center.devices) { device in
                #if os(tvOS)
                // A row of text cannot take the focus on Apple TV, nor open
                // a context menu: a button asks to forget the device.
                Button { forgetting = device } label: { deviceRow(device) }
                #else
                deviceRow(device)
                    .contextMenu {
                        Button(role: .destructive) { center.forget(device) } label: {
                            Label("Oublier cet appareil", systemImage: "trash")
                        }
                    }
                    .monoRow()
                #endif
            }
        } header: {
            LibraryHeader("Vos autres appareils")
        } footer: {
            SettingsFooter(Self.devicesFooter)
        }
        .settingsHelp(Self.devicesFooter)
    }

    #if os(tvOS)
    private static let devicesFooter = "Leurs écoutes s'ajoutent à votre récap. Cliquez sur un appareil pour l'oublier."
    #else
    private static let devicesFooter = "Leurs écoutes s'ajoutent à votre récap."
    #endif

    private func deviceRow(_ device: SyncCenter.Device) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.symbol)
                .frame(width: 28 * Metrics.scale)
                .settingsValue()
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(center.nearbyNow[device.id] != nil ? "À proximité" : "Vu \(Self.relative(device.seenAt, now: context.date))")
                        .font(MonoFont.secondary)
                        .settingsValue()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Helpers

    static func relative(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return "à l'instant" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    #if !os(tvOS)
    private func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
    #endif
}

extension SyncCenter {
    /// « Dossier, Wi-Fi », for the settings row.
    var summary: String {
        var ways: [String] = []
        if folderName != nil { ways.append("Dossier") }
        if nearbyEnabled { ways.append("Wi-Fi") }
        return ways.isEmpty ? "Désactivée" : ways.joined(separator: ", ")
    }
}
