import SwiftUI

/// What BitTorrent exposes, shown once at first launch and kept in the
/// settings ("Confidentialité").
enum PrivacyNotice {
    static let acceptedKey = "privacy.torrentNoticeAccepted"

    static let title = "Votre adresse IP est visible"

    static let paragraphs = [
        "Echo lit la musique par BitTorrent. Pendant la lecture, l'app se connecte directement à d'autres pairs : ils voient votre adresse IP, tout comme les sociétés qui surveillent ces échanges pour le compte des ayants droit.",
        "Même quand le partage est coupé (réglage par défaut), l'app annonce aux trackers et aux pairs qu'elle télécharge ces fichiers. Ne lisez que des contenus que vous avez le droit de télécharger.",
        "Le Relais privé iCloud ne protège pas ces connexions : il ne couvre que Safari, les requêtes DNS et le trafic web non chiffré des apps, pas les connexions BitTorrent. Pour masquer votre adresse, utilisez un VPN appliqué à tout l'appareil.",
    ]
}

/// The notice as a page (settings) or as a sheet to accept (first launch).
struct PrivacyNoticeView: View {
    /// Shown as the first-launch sheet: a button closes it.
    var onAccept: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16 * Metrics.scale) {
                Label(PrivacyNotice.title, systemImage: "network.badge.shield.half.filled")
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.warning)
                ForEach(PrivacyNotice.paragraphs, id: \.self) { paragraph in
                    Text(paragraph)
                        .foregroundStyle(Mono.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let onAccept {
                    Button(action: onAccept) {
                        Text("J'ai compris").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Mono.foreground)
                    .foregroundStyle(Mono.primaryForeground)
                    .padding(.top, 8 * Metrics.scale)
                }
            }
            .padding(Metrics.pagePadding / 2)
            .frame(maxWidth: 640 * Metrics.scale, alignment: .leading)
        }
        .background(Mono.background)
        .navigationTitle("Confidentialité")
    }
}

extension View {
    /// Shows the privacy notice once, until the user accepts it.
    func privacyNoticeOnFirstLaunch() -> some View {
        modifier(PrivacyNoticeOnFirstLaunch())
    }
}

private struct PrivacyNoticeOnFirstLaunch: ViewModifier {
    @AppStorage(PrivacyNotice.acceptedKey) private var accepted = false

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { !accepted }, set: { _ in })) {
            PrivacyNoticeView { accepted = true }
                .interactiveDismissDisabled()
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 420)
                #endif
                .preferredColorScheme(.dark)
        }
    }
}
