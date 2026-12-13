# Audit d'Echo — décembre 2026

Périmètre : tout le dépôt (`EchoKit`, `Echo/Shared`, cibles iOS / macOS / tvOS, widgets, Top Shelf, CarPlay, tests, `project.yml`), à la révision `65c3acb`.
Méthode : lecture du code, build des 3 apps (Xcode 27.2), suite de tests EchoKit, app iOS lancée dans le simulateur (iPhone 17 Pro, iOS 26.5).

## Synthèse

Le code est d'un bon niveau : architecture claire (logique pure dans `EchoKit`, sans UIKit ni moteur torrent ; UI SwiftUI partagée entre 3 plateformes), commentaires qui expliquent le *pourquoi*, 195 tests unitaires hors ligne qui passent, aucune clé ou secret dans le dépôt, des choix de confidentialité soignés.
Les points faibles sont ailleurs : un bug CarPlay, un risque de perte de la bibliothèque, quelques fichiers devenus trop gros, aucune CI, et surtout un **risque juridique et de distribution** inhérent au principe de l'app.

| Domaine | Note | Commentaire |
|---|---|---|
| Architecture | ●●●●○ | Séparation EchoKit / app exemplaire ; `PlayerController` (1 391 lignes) concentre trop de choses. |
| Qualité du code | ●●●●○ | Lisible, peu de `!`, pas de `try!`, `Logger` utilisé (sauf 3 `print`). |
| Tests | ●●●○○ | 195 tests EchoKit (fixtures, hors ligne) ; aucun test d'UI ni de `PlayerController` ; pas de CI. |
| Sécurité / vie privée | ●●●●○ | Keychain `ThisDeviceOnly`, ATS strict, partage coupé par défaut, avertissement IP. |
| Interface | ●●●○○ → ●●●●○ | Cohérente mais austère et sans vraie page d'accueil : refondue (voir plus bas). |
| Distribution | ●○○○○ | Incompatible avec l'App Store en l'état (voir Risques). |

## Corrigé dans cette branche

1. **CarPlay — la déconnexion n'était jamais reçue.** `templateApplicationScene(_:didDisconnect:)` ne correspond à aucune méthode du protocole (le compilateur le signalait : *nearly matches optional requirement*). `interface` restait donc renseigné après débranchement : les observateurs de la bibliothèque et des téléchargements continuaient de reconstruire des modèles pour un écran absent, et chaque nouvelle connexion en ajoutait un jeu. Renommé en `didDisconnectInterfaceController`.
2. **Bibliothèque écrasée si illisible.** `UserLibrary.load` rendait une bibliothèque vide quand le JSON ne se décodait pas (format plus récent après un retour en arrière, fichier abîmé) ; la sauvegarde suivante, 400 ms après le premier changement, écrasait alors titres aimés, playlists et historique. Le fichier illisible est maintenant copié à côté (`user-library.unreadable-<date>.json`) avant tout. Test ajouté : `testUnreadableFileIsKeptAside`.
3. **Cache Deezer sans fin.** `DeezerCatalog.cache` ignorait les réponses expirées à la lecture mais ne les supprimait jamais : une longue session gardait en mémoire chaque page consultée. Les entrées expirées sont purgées au-delà de 400.
4. **Accueil chargé en série.** `HomeModel.load` attendait le flux, puis les genres, puis les sets hearthis.at. Les trois partent maintenant ensemble.

## Problèmes et risques restants (par priorité)

### Élevé

- **Juridique et App Store.** L'app streame par BitTorrent des titres du catalogue commercial (métadonnées Deezer, audio de torrents publics). Le guideline App Store 5.2.3 exclut les apps qui facilitent le partage illégal de fichiers, et les CGU de l'API Deezer n'autorisent pas cet usage : refus en revue, et blocage possible de l'API (sans clé, donc bloquée par IP). Diffusion réaliste : usage personnel (build Xcode / TestFlight interne). L'avertissement IP au premier lancement est une bonne chose ; il ne couvre pas la responsabilité de l'auteur.
- **Identité « Monochrome » partout.** Bundle IDs `com.monochrome.*`, schéma d'URL `monochrome://`, App Group `group.com.monochrome`, dossier `Application Support/Monochrome`, sous-système `Logger` `com.monochrome`. À renommer en `echo` avant toute diffusion (avec migration du dossier de données), sous peine de confusion avec le projet d'origine.

### Moyen

- **tvOS : stockage non garanti.** tvOS ne garantit que ~500 Ko persistants (`UserDefaults`) ; le reste peut être purgé quand l'app ne tourne pas. Bibliothèque, cache et téléchargements écrits dans `Application Support` peuvent disparaître sur Apple TV. Piste : synchroniser la bibliothèque par iCloud (CloudKit ou `NSUbiquitousKeyValueStore`) ; c'est aussi ce qui permettrait de partager la bibliothèque entre iPhone, Mac et Apple TV.
- **macOS : raccourci Espace sans modificateur** (`EchoApp.swift:36`, menu Lecture). Un item de menu sur Espace seul peut intercepter les espaces tapés dans les champs de texte (la recherche). À vérifier en tapant « daft punk » dans la recherche sur Mac ; sinon, gérer Espace avec `onKeyPress` sur la fenêtre hors champ de texte.
- **`PlayerController` trop gros** (1 391 lignes : file, radio, chargement, course entre torrents, transitions, AutoMix, Now Playing). Le découper par responsabilité (`QueueController`, `SourceLoader`, `TransitionEngine`, `NowPlayingBridge`) rendrait possibles des tests unitaires, aujourd'hui absents sur la partie la plus fragile.
- **Aucune CI.** `tools/run-tests.sh` tourne sur un runner macOS GitHub en quelques minutes ; un workflow sur chaque push protégerait les 195 tests et les 3 builds.
- **Swift 5, vérification de concurrence minimale.** Le code est déjà largement `@MainActor` / `actor` / `Sendable` ; passer `SWIFT_STRICT_CONCURRENCY` à `complete` d'abord sur `EchoKit` ferait remonter les vrais risques (3 classes `@unchecked Sendable` dans `EqualizerTap`, justifiées mais à documenter).

### Faible

- 3 `print` (`PlayerController.swift:849`, `:1200`, `BackgroundDownloads.swift:54`) : passer par `Logger`.
- `DeezerCatalog.get` décode chaque réponse deux fois (une fois en `DError`, une fois en `T`) : tester d'abord la présence de la clé `"error"`.
- `DEVELOPMENT_TEAM` est en dur dans `project.yml` : un contributeur doit le modifier ; le sortir dans un `.xcconfig` local ignoré par git.
- Chaînes françaises en dur dans tout le code, sans String Catalog : à prévoir si l'app doit exister dans une autre langue.
- Deux avertissements restants dans `CarPlaySceneDelegate` (`@preconcurrency` sans effet, capture `weak` incohérente l. 203).
- Fichiers d'UI volumineux : `LibraryView.swift` (742 lignes), `NowPlayingView.swift` (626) — à scinder par écran.
- Points de la ROADMAP marqués « à vérifier » sur appareil réel : arrière-plan iOS, connexion Last.fm / Libre.fm, CarPlay sur un vrai écran, Top Shelf sur une vraie Apple TV.

## Points forts à garder

- `EchoKit` indépendant de la plateforme et du moteur, testable hors ligne sur fixtures enregistrées.
- Client Deezer robuste : requêtes identiques fusionnées, relances sur 5xx et sur l'erreur de quota, dédoublonnage des éditions.
- `ImagePipeline` : pochettes demandées à la taille affichée, décodées hors du thread principal, cache mémoire borné.
- Vie privée : partage coupé par défaut et sur réseau cellulaire, découverte réseau local désactivée (UPnP, NAT-PMP, LSD), secrets dans le Trousseau, mot de passe Last.fm jamais stocké.
- Accessibilité : libellés VoiceOver, `Reduce Motion` respecté dans les styles, focus tvOS travaillé.
- Documentation : README et ROADMAP précis, commentaires qui expliquent les choix.

## Refonte visuelle (cette branche)

L'accueil était caché dans l'onglet Rechercher (visible seulement sans requête) et présenté en étagères uniformes de cartes grises. Il devient un onglet à part, dans l'esprit d'Apple Music et Spotify :

- **Onglet « Accueil »** (iOS, macOS, tvOS) avec sa propre pile de navigation ; « Bonsoir · dimanche 13 décembre » sous le titre (iOS 26 et Mac), en tête de page ailleurs.
- **Reprendre l'écoute** : les 8 derniers titres (un par album) en tuiles compactes, 2 colonnes sur iPhone, 4 sur grand écran.
- **Carrousel « À la une »** : albums n°1 et playlists du moment en grandes slides ; la couleur de chaque pochette (extraite par `ArtworkPalette`) teinte la slide et le haut de la page ; parallaxe au défilement, défilement automatique toutes les 7 s (suspendu au toucher, désactivé avec Réduire les animations et sur Apple TV), points de pagination accessibles (VoiceOver : glisser haut/bas).
- **Top 20 du moment** : classement numéroté en colonnes de 4, façon « Top Songs » d'Apple Music.
- **Top par genre** : pastilles de genre (Pop, Rap/Hip Hop, Rock, Electro…), bannière dans la couleur du genre avec lecture et aléatoire, classement du jour du genre ; le genre choisi est mémorisé.
- **Cartes « pochette nue »** (sans le fond gris) dans toute l'app : accueil, recherche, artiste, discographie, bibliothèque, sets.
- **Rechercher** sans requête : grille « Parcourir tout » de tuiles de genre colorées, photo inclinée dans le coin.
- **Page Genre** : bannière photo + couleur du genre, « Lire le top » / « Aléatoire », Top 20 numéroté, albums, playlists, artistes.
- Squelettes de chargement à la place des roues.

Nouveaux fichiers : `Echo/Shared/UI/Home/` (`HomeView`, `HeroCarousel`, `GenreChartSection`, `GenreView`, `HomeComponents`) et `Echo/Shared/UI/Components/ArtworkPalette.swift`.

## Audit d'interface iPhone (Liquid Glass, iOS 26)

Passé écran par écran dans le simulateur (iPhone 17 Pro, iOS 26.5).

| Écran | Constat | État |
|---|---|---|
| Barre d'onglets | Barre standard à 4 onglets ; Rechercher était un onglet comme les autres ; la barre ne se réduisait jamais. | **Corrigé** (iOS 26.1+) : `Tab(role: .search)` (Rechercher à part, en bouton rond), `tabBarMinimizeBehavior(.onScrollDown)`. |
| Mini-lecteur | Panneau verre maison posé au-dessus de la barre, plus large qu'elle, ombre lourde. | **Corrigé** : `tabViewBottomAccessory` (le système dessine le verre) ; titre et lecture/pause dans la barre réduite, artiste et suivant quand elle est ouverte. Ancien panneau gardé avant iOS 26.1. |
| Lecteur plein écran | Monte du bas, **un glissement vers le bas ne le fermait pas**. | **Corrigé** : zoom depuis le mini-lecteur et fermeture par glissement (`matchedTransitionSource` + `.navigationTransition(.zoom)`, iOS 18+). |
| Interrupteurs | Activé = piste blanche et bouton blanc (teinte globale blanche) : état illisible. | **Corrigé** : `MonoSwitchToggleStyle`, vert système. |
| Album, artiste, playlist, genre | Titre en double : dans la barre de navigation et en grand dans l'en-tête. | **Corrigé** : `ScrollRevealedTitle`, le titre n'apparaît dans la barre qu'une fois l'en-tête passé (iOS 18+). |
| Réglages, Téléchargements | « Zéro ko » ; « 2.15 Go » pour 2 Gio. | **Corrigé** : `Format.bytes` (« 0 octet ») et `Format.binaryBytes` (« 2 Go »). |
| Bibliothèque, boutons de barre | Boutons ronds en verre, teintés par la page ; effet de bord de défilement sous la barre. | Conforme. |
| Page artiste | Avatar rond sur fond uni, là où Apple Music met une photo pleine largeur (`backgroundExtensionEffect`). | À faire. |
| Lecteur plein écran | Pas de sélecteur AirPlay ni de volume. | À faire (voir plus bas). |
| Réglages | Onglet à part ; Apple Music les met derrière le bouton de compte. | Au choix : le bouton « Vos goûts » occupe déjà cette place sur l'accueil. |

À savoir : la barre réduite le reste quand on revient en haut d'une page par « retour » ; un toucher sur l'icône la rouvre (comportement du système, identique dans Musique).

## Accueil personnalisé (goûts)

L'accueil n'est plus le même pour tous. `TasteEngine` (EchoKit, testé) calcule un profil sur l'appareil, sans compte ni serveur :

- **Signaux** : écoutes (demi-vie 21 jours), titres aimés, albums enregistrés, artistes suivis, titres des playlists, choix explicites, et titres **passés** avant 30 s (négatif). Les artistes invités comptent pour 0,3.
- **Genres** : déduits des albums (Deezer `genre_id`), appris en arrière-plan par petits lots et gardés dans `taste.json`.
- **Accueil** :
  - le genre préféré est le premier des pastilles et ouvert par défaut ;
  - le carrousel commence par les nouveautés de vos artistes et le n°1 de votre genre ;
  - « Vos mix » (radio de vos artistes, mix de vos genres, Découvertes, Titres aimés) ;
  - « Nouveautés pour vous », « En boucle en ce moment », « Parce que vous écoutez X », « À redécouvrir » (aimés ou joués souvent, plus écoutés depuis 30 jours) ;
  - les étagères d'albums et de playlists suivent le genre préféré.
- **Page « Vos goûts »** (bouton en haut de l'accueil, ou Réglages) : répartition par genre, artistes en tête, choix des genres et artistes aimés (les artistes proposés sont ceux du classement du genre), liste « Ne plus recommander », réinitialisation. Une carte d'accueil invite à la remplir tant que l'historique est trop mince.
- **« Ne plus recommander »** : appui long sur un mix ou un artiste proposé.

Correction au passage : le classement d'artistes de Deezer (`chart/{genre}/artists`) est celui du pays quel que soit le genre (Jul et Ninho en Blues). Les artistes d'un genre viennent maintenant des titres et albums de son classement.

## Fonctionnalités manquantes (par priorité)

**Lecture et file**
1. « Lire ensuite » / « Ajouter à la file » dans le menu des titres, et file réordonnable (glisser, supprimer).
2. Sélecteur AirPlay (`AVRoutePickerView`) et volume dans le lecteur.
3. Contrôle du Centre de contrôle et de l’écran verrouillé (iOS 18) pour lancer une radio ou vos mix.

**Bibliothèque**
4. Synchronisation iCloud de la bibliothèque (iPhone, Mac et Apple TV partagent mal ; sur Apple TV le stockage peut être vidé).
5. Recherche et filtres dans la bibliothèque ; historique des recherches.
6. Enregistrer une playlist du catalogue dans la bibliothèque.
7. Partage des titres et des playlists (seuls albums et artistes ont un bouton).

**Découverte**
8. Récap d'écoute (« Replay » / « Wrapped ») : les données du profil de goûts le permettent déjà.
9. Notifications de sortie pour les artistes suivis.
10. Filtre de contenu explicite.

**Système**
11. Spotlight (`CSSearchableItem`) et Handoff (`NSUserActivity`) entre iPhone et Mac.
12. Localisation : le texte est en français en dur (pas de String Catalog) ; Dynamic Type partiel (tailles fixes sur tvOS).

Déjà présents (pour mémoire) : paroles synchronisées, minuteur, fondu enchaîné, AutoMix, égaliseur et AutoEQ, scrobbling, téléchargements et export, CarPlay, widget, App Intents, Top Shelf, radio et lecture automatique, import de la version web, dossiers et épingles.

## Vérifications faites

- Build Debug réussi pour `EchoiOS`, `EchoMac` et `EchotvOS` (Xcode 27.2).
- `EchoMac` › Test : 210 tests, 0 échec (dont 13 pour le moteur de goûts et 2 pour les genres Deezer).
- App iOS lancée dans le simulateur : accueil personnalisé, « Vos mix », page « Vos goûts » (choix d'un genre et d'un artiste, effet immédiat sur le profil), barre d'onglets iOS 26 (réduction au défilement, Rechercher à part), mini-lecteur dans la barre, ouverture en zoom et fermeture par glissement, interrupteurs, titres révélés au défilement, tailles en octets.
- **Non vérifié à l'écran** : le rendu Mac et Apple TV (builds seulement) ; l'ancien chemin (avant iOS 26.1) du mini-lecteur ; un vrai torrent (seule une source directe hearthis.at a été lue).
