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
| Lecteur plein écran | Monte du bas, **un glissement vers le bas ne le fermait pas**. Ensuite, le zoom ne trouvait pas sa source dans l'accessoire de la barre d'onglets (UIKit l'héberge à part) : le lecteur apparaissait au milieu de l'écran, comme une page. | **Corrigé** : le lecteur sort du mini-lecteur et y rentre. Une carte part de la capsule du mini-lecteur et grandit jusqu'à l'écran entier ; la pochette vole de la vignette à sa place ; le titre et les boutons du mini-lecteur montent avec le bord haut de la carte puis s'effacent. On le ferme au chevron ou en le tirant vers le bas (la carte suit le doigt), on l'ouvre aussi d'un glissement vers le haut sur le mini-lecteur. « Réduire les animations » : un fondu. VoiceOver annonce le changement d'écran. (`PlayerExpansion.swift`, iPhone seulement.) |
| Interrupteurs | Activé = piste blanche et bouton blanc (teinte globale blanche) : état illisible. | **Corrigé** : `MonoSwitchToggleStyle`, vert système. |
| Album, artiste, playlist, genre | Titre en double : dans la barre de navigation et en grand dans l'en-tête. | **Corrigé** : `ScrollRevealedTitle`, le titre n'apparaît dans la barre qu'une fois l'en-tête passé (iOS 18+). |
| Réglages, Téléchargements | « Zéro ko » ; « 2.15 Go » pour 2 Gio. | **Corrigé** : `Format.bytes` (« 0 octet ») et `Format.binaryBytes` (« 2 Go »). |
| Bibliothèque, boutons de barre | Boutons ronds en verre, teintés par la page ; effet de bord de défilement sous la barre. | Conforme. |
| Page artiste | Avatar rond sur fond uni, là où Apple Music met une photo pleine largeur (`backgroundExtensionEffect`). | À faire. |
| Lecteur plein écran | Pas de sélecteur AirPlay ni de volume. | À faire (voir plus bas). |
| Lecteur en paysage | La colonne du portrait, trop haute : la pochette réduite à un point, les commandes collées. | **Corrigé** : la pochette (ou les paroles, ou la file) à gauche, à la hauteur de l'écran ; le titre et les commandes à droite, avec une vignette de la pochette au-dessus du titre quand les paroles ou la file sont affichées. La taille du texte de cette colonne est plafonnée selon la hauteur, pour que la rangée du bas reste à l'écran ; VoiceOver lit d'abord les commandes. |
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

## Fonctionnalités manquantes : suivi

Liste proposée à l'audit, avec la décision prise pour chacune.

**Fait dans cette branche**
1. **Lire ensuite / Ajouter à la file** dans tous les menus de titres, d'albums et de playlists, avec une confirmation brève (« Lu ensuite »). La file est réordonnable : glisser pour déplacer, balayer pour retirer, « Effacer » la suite. Les titres de la lecture automatique sont rangés à part et se coupent d'un bouton ∞. La logique est dans `EchoKit/Playback/QueueEdit` (testée) : le titre en cours n'est jamais touché.
2. **AirPlay et volume, avec un lecteur redessiné.** Sur iPhone, le lecteur a trois vues (pochette, paroles, file) sous un même titre. Le titre a deux boutons, ♥ et « ••• », et le menu « ••• » regroupe les actions rares (playlist, radio, minuteur, album, artiste, partage, source). Sous la barre de progression : les commandes, puis le volume (le volume système, réglable au doigt et par VoiceOver), puis une barre paroles · AirPlay · file. Sur iPad et Mac, la pochette est à gauche et la vue choisie à droite.
3. **Centre de contrôle (iOS 18 et plus)** : un contrôle « Lancer un mix » (pour vous, titres aimés, découvertes ou genre favori, choisi à l'ajout) et un interrupteur Lecture / Pause qui suit l'état du lecteur. Le mix est aussi un raccourci Siri (« Lance un mix dans Echo »).
5. **Recherche dans la bibliothèque** : un champ de recherche avec des portées (Tout, Titres, Albums, Artistes, Playlists), qui cherche dans les titres aimés, les playlists, les albums, les artistes et l'historique. La recherche marche aussi dans les pages Titres aimés, Albums et Artistes, avec un tri (récents, titre, artiste) qui est retenu. L'onglet Rechercher garde les 12 dernières recherches (une recherche validée, un résultat ouvert ou un titre lu).
7. **Partage** : titres (menus et lecteur), playlists du catalogue, albums et artistes partagent leur lien Deezer, avec le titre et la pochette dans la feuille de partage. Une playlist personnelle se partage en texte (son nom, puis ses titres numérotés).
8. **Récap d'écoute** (Bibliothèque › Récap d'écoute, et une carte sur l'accueil dès 30 min dans le mois) : pour le mois, l'année ou depuis toujours, le temps d'écoute, l'artiste n° 1, les artistes et titres en tête (à lire ou à garder en playlist), les genres, l'écoute mois par mois et le moment de la journée préféré. Un titre compte après 30 s (ou la moitié s'il est plus court). Les chiffres viennent du temps réellement entendu (`ListeningStats`, testé), pas de l'historique. L'historique ne sert qu'au premier lancement, plafonné à 10 min par titre pour qu'un set de DJ ne compte pas des heures.

En plus : **la page artiste** s'ouvre sur sa photo en grand, de bord à bord, sous la barre d'état, avec le nom et le bouton Lecture dessus. La photo s'étire quand on tire la page vers le bas, et le nom passe dans la barre au défilement.

6. **Playlists : enregistrer, créer, garder un mix.**
   - Une playlist Deezer s'enregistre d'un cœur sur sa page. La copie garde sa source : « Mettre à jour depuis Deezer » la recharge (jusqu'à 1 000 titres), « Voir la playlist Deezer » rouvre l'original.
   - La file d'attente s'enregistre comme playlist depuis le lecteur, un mix depuis sa page ou son menu.
13. **Mix « Faits pour vous »** (une étagère de l'accueil, refaits chaque jour, chaque lundi pour Favoris) :
   - **En boucle** : ce que vous écoutez en ce moment ;
   - **Favoris** : vos titres de toujours, et quelques-uns à retrouver ;
   - **Énergie** et **Détente** : surtout des titres que vous connaissez, complétés par des découvertes qui vous ressemblent ;
   - **Nouveautés** : les dernières sorties de vos artistes.

   Un mix n'apparaît qu'avec assez de titres (8 à 12). Chaque carte a « Renouveler le mix », « Enregistrer comme playlist » et, dans un mix, « Retirer du mix » (30 jours). Les mix sont aussi dans le Centre de contrôle et Siri.
14. **« J'ai envie de… »** (une tuile de l'étagère et une ligne des Playlists) : une ambiance (Énergie, Bonne humeur, Soirée, Détente, Concentration, Mélancolie), jusqu'à 3 styles, une part de découvertes (valeurs sûres, équilibré, découvertes), une durée (30 min, 1 h, 2 h), et en option un artiste et « sans contenu explicite ». Le résultat se lit, se régénère ou s'enregistre en playlist ; le dernier se reprend.

Comment le moteur (`EchoKit/Mixes`, logique pure et testée) devine l'ambiance d'un titre, sans données d'énergie par titre chez Deezer :
- les radios d'ambiance de Deezer ;
- le genre de l'album ;
- des mots du titre (« acoustic », « piano », « club mix »…) ;
- le nom de vos playlists (« Sport », « Chill »…).

Chaque indice pèse peu : il en faut plusieurs pour qu'un titre soit jugé calme ou énergique. Pour suivre vos goûts, il ajoute les radios de vos artistes préférés et le top de votre genre favori. Un titre nouveau doit avoir un vrai indice d'ambiance, pas seulement son genre (Deezer range le trip-hop en Electro). Un titre que vous connaissez peut entrer dans Énergie sur son seul genre (Electro, Rap, Rock), jamais dans Détente.

**Écarté**
4. Synchronisation iCloud : l'app reste autonome, sans déploiement sur l'App Store.
9. Notifications de sortie : impossible sans compte ni serveur.
10. Filtre de contenu explicite : on reste simple.
11. Spotlight et Handoff : pas d'intérêt pour cet usage.
12. Localisation : pas prioritaire pour le moment.

Corrigé au passage : dans l'onglet Rechercher, effacer la recherche laissait affichés les sets de DJ de la recherche précédente.

Déjà présents (pour mémoire) : paroles synchronisées, minuteur, fondu enchaîné, AutoMix, égaliseur et AutoEQ, scrobbling, téléchargements et export, CarPlay, widget, App Intents, Top Shelf, radio et lecture automatique, import de la version web, dossiers et épingles.

## Vérifications faites

- Build Debug réussi pour `EchoiOS` (avec l'extension de widgets), `EchoMac` et `EchotvOS` (Xcode 27.2).
- `EchoMac` › Test : 300 tests, 0 échec. Ils couvrent notamment le moteur de goûts, la file (`QueueEditTests`), la recherche dans la bibliothèque et l'historique des recherches (`LibrarySearchTests`), le récap (`ListeningStatsTests`), et les mix : ambiance d'un titre (`TrackMoodTests`), choix et ordre des titres (`MixEngineTests`), chargement des sources (`MixPoolLoaderTests`), cache (`MixCacheTests`), playlists enregistrées (`UserLibraryTests`).
- App iOS lancée dans le simulateur (iPhone 17 Pro, iOS 26.5) :
  - accueil personnalisé, « Vos mix », page « Vos goûts », barre d'onglets iOS 26, mini-lecteur ;
  - « Lire ensuite » et « Ajouter à la file », la file réordonnée au doigt et un titre retiré, les paroles, le menu « ••• » pour un titre du catalogue et pour un set, le volume ; le bouton AirPlay est affiché, mais aucun appareil n'a été choisi ;
  - la page artiste (Daft Punk, The Weeknd), la recherche dans la bibliothèque avec ses portées, l'historique des recherches après relance, la carte et la page du récap ;
  - les deux contrôles du Centre de contrôle : le mix a lancé la radio de Justice, l'interrupteur a mis en pause ;
  - la feuille de partage, d'un titre, du lecteur et d'un artiste ;
  - le lecteur qui sort du mini-lecteur : ouverture au toucher et au glissement vers le haut, fermeture au chevron et au glissement vers le bas, depuis la barre ouverte et la barre réduite ; lecture/pause du mini-lecteur après coup, même pendant la fin de la fermeture ; une rotation lecteur ouvert. Vérifié image par image sur des enregistrements de l'écran, avec la mesure des images : 60 images/s à l'ouverture ;
  - le lecteur en paysage : pochette, paroles et file à gauche, retour à la pochette par la vignette, ouverture et fermeture depuis le mini-lecteur en paysage, le plus grand corps de texte (la rangée du bas reste à l'écran) ;
  - l'étagère « Faits pour vous », les pages Énergie et Détente, « Renouveler le mix », la feuille « J'ai envie de… » (choix gardés à la réouverture, résultat, « Régénérer », « Enregistrer », « Lire »), le cœur d'une playlist Deezer et sa copie dans la Bibliothèque (mise à jour depuis Deezer).
- Une fois, l'app iOS a planté en revenant à l'accueil (dans le code de Liquid Glass d'Apple, sans message). Le plantage ne s'est pas reproduit en refaisant le même parcours.
- Les contrôles du Centre de contrôle ne s'affichent qu'avec une app signée. C'est le cas quand on la lance depuis Xcode ; un build sans signature (`CODE_SIGNING_ALLOWED=NO`) laisse les contrôles vides.
- **Non vérifié à l'écran** : le rendu Mac et Apple TV (builds seulement) ; le lecteur large (iPad, Mac) ; une vraie sortie AirPlay ; l'ancien chemin (avant iOS 26.1) du mini-lecteur, et donc la croissance du lecteur depuis lui ; « Réduire les animations » et VoiceOver pendant l'ouverture du lecteur ; l'ordre de lecture de VoiceOver en paysage ; le paysage sur les autres tailles d'iPhone (calculé seulement : SE, mini, Pro Max) ; un vrai torrent (seule une source directe hearthis.at a été lue).
- Effet de bord de l'ouverture du lecteur : partout dans l'app, une pochette dont la bonne taille n'est pas encore chargée s'affiche d'abord floue, agrandie depuis une taille plus petite déjà en cache, au lieu d'un fond gris.
