# Feuille de route

Décisions prises :
- **Source audio : torrent uniquement.** Le catalogue sert aux métadonnées seulement.
- Repo séparé du fork web.
- **SwiftUI partout**, tvOS compris.
- Structure calquée sur PopcornTimeTV.

## Phase 1 — Squelette ✅ (v0.1.0)
- [x] Projet XcodeGen : 3 apps, `MonochromeKit` ×3, tests macOS hors ligne.
- [x] Client catalogue (`search`, `releases/:id`, `artists/:id`) : retry 502/503/504, cache mémoire, fusion des requêtes identiques en cours.
- [x] **Catalogue Deezer** (`DeezerCatalog`, derrière le protocole `MusicCatalog`) à la place de tracks.monochrome.st, qui avait des semaines de retard (le single « Pusher » de Justice manquait encore un mois après sa sortie). Recherche titres, albums et artistes, numéros de piste et de disque, ISRC, labels, discographie complète, doublons d'éditions retirés, nouvelle tentative sur l'erreur de quota.
- [x] Fournisseur apibay (catégories 101/104/199).
- [x] Analyse des noms de releases (format, 24 bits, bitrate, année, collection, 5.1, vinyle, image + CUE).
- [x] Classement des releases (artiste requis, titre, année, format, seeders, taille).
- [x] Choix du fichier d'une piste dans un torrent d'album (numéro, titre, disque).
- [x] `TorrentStreamSession` (un streamer neuf par lecture, adresse 127.0.0.1, purge en deux temps au lancement).
- [x] `PlayerController` :
  - essaie jusqu'à 4 torrents par album et reste sur celui choisi ;
  - passe automatiquement les titres sans source ;
  - Now Playing et commandes à distance ;
  - session audio en arrière-plan.
- [x] Interface : recherche, album (sources disponibles), artiste, mini-lecteur, écran de lecture (santé du torrent, file d'attente).
- [x] **Lecture de bout en bout vérifiée** sur de vrais essaims (albums, singles, packs, course entre torrents).

## Phase 2 — Moteur PopcornTorrent (branche `music-multifile`, clone local `../PopcornTorrent`)
- [x] **Changer de fichier dans un même torrent sans le relancer** : `switchToFileWithSelection:readyToPlay:failure:error:`. Les pairs, la métadonnée et les morceaux déjà téléchargés sont gardés. L'app l'utilise pour la piste suivante d'un même album.
- [x] **Préchargement de la piste suivante** : `prefetchFileAtIndex:`, à basse priorité derrière la fenêtre, dans le vrai fichier et non dans le part file. L'app précharge la piste suivante d'un même album.
- [x] **Métadonnée dans les données de reprise** (`save_info_dict`) : un magnet déjà joué redémarre sans DHT.
- [x] `applyPriorities` ne remet plus à zéro les autres fichiers du torrent.
- [x] 3 tests hors ligne : changement de fichier, préchargement, métadonnée dans la reprise. 52 tests au total, 0 échec.
- [x] **Plusieurs torrents actifs par session** : la piste suivante d'un autre album démarre sur un deuxième streamer préparé à l'avance, bridé à 512 Kio/s (`downloadRateLimit`) tant que le fichier en cours n'est pas complet, puis promu quand le titre arrive. Testé sur deux torrents en parallèle, un serveur chacun.
- [x] **Course entre torrents** : au démarrage d'un titre, les 3 meilleurs torrents candidats démarrent ensemble et le premier prêt joue ; les autres s'arrêtent (leurs données restent en cache). Ceux qui ne contiennent pas le titre sont écartés. Le torrent en cours ou préparé reprend seul, sans course.
- [x] **Relecture depuis le cache** : le torrent de chaque titre joué est mémorisé (1 500 titres). Rejoué, un titre dont le torrent est en cache démarre de là sans recherche catalogue ni fournisseurs (environ 1 s au lieu de 8 après relance). Les données de reprise sont écrites dès les métadonnées, à la fin du fichier et en arrière-plan, plus seulement à l'arrêt : une app tuée pendant la lecture reprend aussi depuis le disque.
- [x] **Profil « audio »** (`PTStreamProfileAudio`) : tête prête de 512 Kio, fenêtre de 8 Mio devant le lecteur (seule la tête en priorité maximale), dernière pièce attendue seulement pour M4A/MP4/ALAC (`moov` en fin), ni FLAC ni MP3.
- [x] **Cache persistant** :
  - un dossier par torrent, nommé par son info-hash (`directoryName`) ;
  - les données de reprise sont gardées après la lecture ;
  - au-delà du quota, les moins récemment écoutés partent en premier ;
  - jamais le torrent en cours ni le préparé ;
  - réglages : taille utilisée, quota, vider.
  Politique de partage : aucun seeding en dehors de la lecture.
- [x] **Partage pendant la lecture** : limite d'envoi pour toute la session (`uploadRateLimit`, 128 Kio/s par défaut) ; envoi coupé (`uploadsAllowed`) sur réseau mobile, sauf si autorisé, et en mode données réduites (`NWPathMonitor`). Coupé veut dire aucun créneau d'envoi, pas de pièces « allowed fast », et plus d'exemption pour le réseau local. Réglages : limite, réseau mobile (iOS), état actuel.
- [x] **Arrière-plan iOS** :
  - les flux tournent tant que l'audio joue (iOS ne suspend pas l'app) ;
  - un détecteur de suspension dans le moteur rouvre le réseau au réveil après une pause, par exemple pour une reprise depuis l'écran verrouillé ;
  - une tâche d'arrière-plan couvre le chargement entre deux titres ;
  - les interruptions (appels) et le débranchement du casque mettent en pause.
- [ ] Vérifier l'arrière-plan sur un vrai iPhone : écran verrouillé, enchaînement de titres d'albums différents, reprise après 5 min de pause.
- [x] **Pistes découpées par CUE** : une image par disque avec sa feuille. La feuille est lue à part, tout de suite (`fetchFileAtIndex:`, pièces avec échéance). La piste est jouée comme une plage de temps de l'image (`forwardPlaybackEndTime`). La piste suivante de la même image ne change pas de fichier. Sans feuille lisible, la plage est estimée d'après les durées du catalogue. Analyse UTF-8 ou Windows-1252, numérotation différente du catalogue rattrapée par le titre.
- [ ] Remettre `project.yml` sur l'URL GitHub une fois la branche fusionnée et poussée.

## Phase 3 — Sources
- [x] **Fournisseurs Knaben et torrents-csv** en parallèle d'apibay, fusionnés par info-hash. Requêtes courtes (titre nettoyé, deux premiers artistes, sans accents, artiste seul, « discography » pour les singles). Correspondance d'artiste et de titre par mots entiers, noms HTML décodés. Sur 90 sorties tirées au hasard, 64 ont un torrent accepté au lieu de 33. Le lecteur essaie 6 torrents au lieu de 4.
- [x] **Internet Archive** (archive.org) comme fournisseur : chaque élément a un torrent, seedé par l'Archive avec ses serveurs en web seeds (HTTP), donc lisible sans pair. Le `.torrent` est récupéré à la première lecture (métadonnées immédiates), le magnet ensuite. Couvre le Live Music Archive d'eTree (concerts), les netlabels et des albums déposés par les utilisateurs. Prêt en 7 s sur un FLAC de test.
- [x] **Bandcamp en secours** (HTTP direct, MP3 128 kbit/s) : quand aucun torrent ne joue un titre, la page Bandcamp de l'artiste (recherche du site, `data-tralbum`) le joue si elle le diffuse. Correspondance par artiste et titre de l'album ou du titre, puis par titre de piste (ou numéro et durée). La file grise un titre seulement s'il n'a ni torrent ni flux Bandcamp. Téléchargements hors ligne aussi : sans torrent, les titres viennent de Bandcamp (dossier `bandcamp-<id>`) ; les titres absents du torrent téléchargé sont complétés depuis Bandcamp.
- [x] **SoundCloud en secours** (API officielle, identifiants de l'app de l'utilisateur dans Réglages › Sources, trousseau) : après Bandcamp, le titre est cherché chez l'artiste (uploadeur ou « Artiste - Titre »), même titre et même durée à 4 % près, flux complet seulement (pas les extraits ni les titres bloqués), lu en MP3 128 kbit/s. Téléchargements hors ligne aussi. Pas encore essayé avec de vrais identifiants.
- [x] **hearthis.at** (API publique, sans clé) : sets DJ, mixes et lives de 20 min et plus, lus en MP3 depuis hearthis. « Sets du moment » à l'accueil, « Sets et lives » sur la page d'un artiste (ses propres sets et ceux enregistrés par d'autres, sans ses homonymes), « Sets DJ » dans les résultats de recherche. C'est aussi la dernière source directe pour un titre du catalogue, après Bandcamp et SoundCloud, quand l'artiste l'y a mis (même titre, même durée). Vérifié dans le simulateur (Justice, live à Glastonbury 2024).
- [x] **Audiomack** (Data API officielle, OAuth 1.0a signé avec la clé de l'utilisateur, demandée à Audiomack) : une étagère « Audiomack » dans la recherche, et une source directe pour un titre du catalogue sans torrent, si son artiste l'a publié (même titre, même durée quand l'API la donne). La recherche de correspondance n'appelle jamais `/play`. Comme l'URL signée expire en quelques secondes, le MP3 est récupéré d'une seule requête dans un cache d'écoute (les 40 derniers) puis lu en local ; l'AutoMix s'applique donc aussi. Écoute seulement : exclu des téléchargements. Signature vérifiée sur l'exemple de la RFC 5849 ; non vérifié en direct faute de clé. À confirmer à la première clé : la forme exacte des réponses de recherche et de `/play` (lecture tolérante en attendant).
- [x] **Bitsearch** (index DHT, catégorie musique) en 4e fournisseur. **Autres sorties du même morceau** : quand l'album d'un titre n'a pas de torrent, ou seulement avec moins de 3 seeders, l'app cherche le morceau sur d'autres disques de l'artiste (album d'un single, best-of) via Deezer et prend la sortie la mieux partagée. **Source Torznab** optionnelle (Jackett, Prowlarr) dans Réglages › Sources, clé d'API dans le trousseau. Sur 47 albums de radios, 39 ont maintenant une source au lieu de 37 ; 3 des 9 titres restants se lisent depuis une autre sortie. Les autres sites publics testés (1337x, TorrentGalaxy, LimeTorrents, BTDigg, TheRARBG…) sont bloqués par DNS ou Cloudflare.
- [x] Catalogue : la recherche ajoute `/search/releases`, et la page artiste complète sa discographie (l'API la limite à 10 albums et 10 singles).
- [x] Correspondance plus stricte : un torrent « Lone Justice - … » n'est plus pris pour un album de Justice (dans « Artiste - Album », pas d'autres mots avant le nom, « The » excepté) ; les sigles (« D.A.N.C.E. ») et les mots courts se comparent en mots entiers dans les noms de fichiers.
- [x] Durées comparées pour écarter un autre enregistrement : une autre sortie du titre (single → album) doit avoir la même durée à 3 % près, Bandcamp aussi, et un fichier de torrent beaucoup plus court ou plus long que la piste du catalogue (live, version radio) écarte ce torrent et relance la piste sur une autre source.
- [ ] Singles récents et sorties de niche sans torrent public ni page Bandcamp : rien à faire côté app, faute de source.
- [x] **Discographie complète** (page artiste › Tout afficher, dès 7 sorties dans une étagère) : filtre Albums / Singles et EP / Compilations, tri plus récentes, plus anciennes (par année, sans date en dernier) ou par titre (par lettre, accents ignorés, chiffres sous « # »), tri mémorisé.
- [x] Interface : pagination de la recherche (défilement infini des titres, albums et artistes, page suivante de Deezer).
- [x] File d'attente résolue à l'avance : pendant la lecture, les 3 pistes suivantes (après la préparation de la suivante) ont leur sortie et leurs torrents cherchés et mis en cache ; celles sans aucune source sont grisées avant leur tour. Recherches simultanées d'une même sortie fusionnées. À vérifier sur un vrai essaim.
- [x] Packs de discographie pour les singles et EP (recherche « artiste discography », nom du pack vérifié) avec vérification des fichiers : dans un pack, le fichier du dossier de la sortie l'emporte, une autre version (live, remix, instrumental, acoustique, démo) n'est pas prise, et un pack sans le titre est écarté. Un téléchargement ne prend que les fichiers trouvés.
- [x] Cible de qualité dans les réglages (Hi-Res 24 bits, sans perte CD, MP3 320) et option « sans perte uniquement ».
- [x] Qualité adaptée au débit mesuré : après 15 s d'attente en 90 s pendant que l'essaim livre moins que le débit du fichier (taille du torrent / durée de la sortie), la piste reprend au même endroit depuis un torrent de la sortie au plus 60 % aussi lourd (MP3 pour un FLAC), le mieux partagé ; le reste de la sortie suit. « Sans perte uniquement » est respecté. À vérifier sur un vrai essaim lent.
- [x] Disponibilité affichée dans les listes : la file regarde les 3 titres suivants et grise ceux sans source.

## Phase 4 — Lecteur
- [x] **Enchaînement sans blanc et fondu enchaîné** (`TransitionPolicy`) : le titre suivant est mis en file dans l'`AVQueuePlayer` dès que son fichier est prêt (lu depuis le disque s'il est complet). Le fondu enchaîné (réglage de 1 à 12 s) passe par un second lecteur avec une courbe à puissance égale. Reste à faire : l'élément HTTP du moteur ne signale pas sa fin, donc un repli (temps ≥ durée + 0,3 s) laisse un court blanc après une piste diffusée ; à corriger côté PopcornTorrent (fin de la réponse à porte).
- [x] **AutoMix** (comme celui d'Apple Music, d'après les idées de VertexSelection/automix-engine, réécrit en Swift sans son code ni ses modèles) : `AudioAnalyzer` (Accelerate) lit la dernière minute du titre en cours et le début du suivant. Il en tire le tempo, la grille de temps et les temps forts (temps marqué au kick), le volume, et la part de voix (bande 300 Hz–3,4 kHz tonale). `AutoMixPlanner` fait entrer le suivant sur un temps fort, calé au tempo du premier (±6 %), avec 32, 16 ou 8 temps de chevauchement. Il choisit la sortie pour ne pas couper une phrase chantée, échange les basses sur une mesure (shelf dans le tap) et ramène le titre entrant à son tempo en 6,5 s. Quand le rythme n'est pas commun, il fait un fondu qui saute les silences. Les deux lecteurs démarrent sur l'horloge hôte. Le réglage est dans Lecture et vaut pour les titres téléchargés ou en cache ; le fondu enchaîné reste le repli. Différences avec automix-engine : pas de séparation de stems (Demucs) ni de CUE-DETR, donc pas d'échange de voix stem par stem. Vérifié dans le simulateur (Genesis → Let There Be Light : 32 temps, ×1,0018) et sur 4 enchaînements réels (tempos justes, analyse en 0,7 s).
- [x] **Reprise sur blocage** (`StallPolicy`) : un élément en échec ou bloqué 12 s (36 s si des octets arrivent encore) est rouvert à la même position, au plus 2 fois par minute. Au-delà, la source est abandonnée et le titre suivant démarre. Reste à faire : diagnostic via `firstMissingOffset` et bascule vers un autre torrent.
- [x] Égaliseur par `MTAudioProcessingTap` : biquads de 3 à 32 bandes, préampli, préréglages (iOS, macOS, tvOS).
- [x] **Fluidité** : pochettes demandées au CDN Deezer à la taille affichée (120 à 1000 px), réduites hors du fil principal et gardées en cache mémoire et disque ; tap d'égaliseur sans allocation (environ 6 fois moins de CPU pendant la lecture).
- [x] **Sortie audio** dans le même tap : normalisation ReplayGain (par titre ou par album, préampli, limitée par le pic) lue dans les commentaires Vorbis des FLAC et les trames TXXX des MP3, mono, crossfeed pour le casque (3 niveaux).
- [x] AutoEQ : correction par casque (8 850 mesures, index gardé une semaine), appliquée avant l'égaliseur.
- [x] **Aléatoire et répétition** (`QueueOrder`) : la file est mélangée autour du titre en cours et reprend son ordre quand on désactive l'aléatoire. Répétition de la file ou du titre, préparée sans blanc. **Minuteur de sommeil** (5 à 90 min ou fin du titre). La vitesse de lecture a été retirée. Commandes de répétition et d'aléatoire sur l'écran verrouillé.
- [x] Radio d'artiste ou de titre et lecture automatique en fin de file (radio Deezer, titres populaires d'abord).
- [x] Ogg Opus et Vorbis sans VLCKit : AVFoundation les lit sur les systèmes récents, en HTTP aussi (vérifié sur macOS 26). Les fichiers `.ogg`, `.opus`, `.oga` et les torrents Opus/Ogg sont pris quand le système les lit (test à l'exécution), écartés sinon.

## Phase 5 — Hors ligne
- [x] **Albums téléchargés** (onglet Bibliothèque, bouton sur la page d'un album) :
  - un album à la fois, par un `PTTorrentStreamer` (le `PTTorrentDownloadManager` ne prend qu'un fichier vidéo par torrent) : le premier titre « streamé », les autres préchargés (`DownloadPlan`), images et feuilles CUE comprises ;
  - dans le dossier du cache (ce qui a déjà été écouté resservira), puis chaque fichier complet est lié en dur dans Application Support/Monochrome/Downloads/<info-hash>/ : il reste quand le cache libère le torrent, sans seconde copie ;
  - lecture hors ligne depuis les fichiers (plages des images CUE comprises), enchaînement sans blanc entre titres téléchargés ;
  - file d'attente reprise au lancement ; un torrent tenu par le lecteur attend la fin de la lecture ;
  - un torrent fini avant que les autres fichiers soient demandés est relancé sur un fichier manquant (le moteur ne reprend pas un torrent fini mis en pause : voir plus bas).
- [x] Moteur : `prefetchFileAtIndex:` (et `fetchFileAtIndex:`) sur un torrent fini le relance : reprise s'il était en pause, nouvelle annonce aux trackers et au DHT, et une tentative de connexion qui remet ses seeds parmi les candidats (libtorrent les en avait retirés). Test hors ligne : la piste suivante se télécharge en 3 s sans redonner le seed.
- [x] Téléchargements en arrière-plan sur iOS : sur iOS 26, une tâche de traitement continu (`BGContinuedProcessingTask`) démarre avec le téléchargement et le poursuit en arrière-plan, progression affichée par le système ; en quittant l'app, les ~30 s accordées ; une tâche de traitement (`BGProcessingTask`, réseau requis) reprend la file inachevée quand l'appareil est au repos. À vérifier sur un vrai iPhone (le simulateur ne lance pas ces tâches seul).
- [x] **Playlists et discographies** : bouton Télécharger sur une playlist et sur les titres aimés (de chaque album, seul le fichier du titre est récupéré ; compteur « 2/5 », arrêt) ; « Tout télécharger » sur la discographie (sorties affichées par le filtre, un album à la fois). Les titres pris un par un s'ajoutent à l'album déjà présent ; l'album entier téléchargé ensuite remplace les fichiers venus d'un autre torrent. La sortie du titre est celle du catalogue (pas d'autre sortie du même morceau comme à la lecture).
- [x] Étiquetage et export : Téléchargements › appui long › Exporter… copie l'album dans un dossier « Artiste - Album (Année) » choisi dans Fichiers ou le Finder, pistes « 03 Titre.flac », étiquetées depuis le catalogue (titre, artistes, album, numéros de piste et de disque, année, ISRC, label) avec la pochette 1000×1000 intégrée (FLAC : commentaires Vorbis et bloc PICTURE, MP3 : ID3v2.4), et `cover.jpg` à côté. Les fichiers de l'app ne sont pas modifiés (liés au cache des flux). Images de disque copiées telles quelles avec leur CUE. Vérifié dans le simulateur et avec ffprobe.

## Phase 6 — Fonctions

- Aucun appel aux domaines de Monochrome (`*.monochrome.st`, `*.monochrome.tf`) : catalogue Deezer, pas de comptes ni de synchronisation Monochrome. L'ancien client `tracks.monochrome.st` est retiré.
- [x] **Bibliothèque locale** (onglet Bibliothèque, `UserLibrary`, Application Support/Monochrome/user-library.json) :
  - titres aimés (cœur sur l'écran de lecture, menu d'un titre), albums ajoutés (cœur sur la page d'un album), artistes suivis (bouton Suivre) ;
  - historique : 500 écoutes, une réécoute dans les 30 min remonte l'entrée au lieu d'en ajouter une ; « Écoutés récemment » en tête de la Bibliothèque ;
  - playlists : création, renommage, suppression, ajout depuis le menu d'un titre, l'écran de lecture ou la page d'un album, réordonnancement et retrait (iOS, macOS), pochette en mosaïque ;
  - les téléchargements deviennent une page de la Bibliothèque.
- [x] **Dossiers et épingles** : une playlist dans un dossier au plus (supprimer un dossier garde ses playlists), playlists et dossiers épinglés en tête (appui long › Épingler, Déplacer vers).
- [x] **Import de la version web** (Bibliothèque › … › Importer depuis Monochrome web, iOS et macOS) : le JSON de Réglages › Exporter la bibliothèque. Titres aimés, albums, artistes, playlists et dossiers retrouvés dans Deezer (ISRC d'abord, sinon titre, artiste et durée à 5 s près) ; l'historique n'est pas repris (l'export perd ses dates). Ce qui existe déjà n'est pas doublé ; une playlist déjà importée n'est pas complétée par un second import.
- [x] **Paroles** (LRCLIB) : bouton à côté du titre sur l'écran de lecture. Sur iPhone elles prennent la place de la pochette, sur grand écran celle de la file d'attente. Synchronisées : la ligne chantée est surlignée et centrée, un toucher sur une ligne y saute. Sinon texte brut, ou « Instrumental ». Recherche exacte (titre sans « feat. » ni mention de bande originale, artiste, album, durée), puis recherche libre à 5 s près, synchronisées d'abord. Cache disque (une absence est recherchée à nouveau après une semaine).
- [x] **Scrobbling** (Réglages › Scrobbling) : ListenBrainz (jeton) ou un serveur Maloja (même API, autre adresse), Last.fm (clé d'API et secret de l'utilisateur, puis identifiants) et Libre.fm (identifiants). « En cours d'écoute » au début du titre, écoute comptée après la moitié du titre ou 4 min réellement entendues (les sauts ne comptent pas, titres de plus de 30 s). File sur disque, envoyée par lots de 50, gardée en cas d'échec. Jetons et clés de session dans le trousseau, mot de passe jamais gardé.
- [ ] Scrobbling : vérifier une vraie connexion Last.fm et Libre.fm (seul le refus de ListenBrainz a été essayé).
- [x] **Accueil** (Rechercher sans requête) : écoutés récemment (un titre par chanson), nouveautés des artistes suivis (90 derniers jours, 3 par artiste, 24 artistes au plus), sélection de la rédaction Deezer, titres, albums et artistes du classement Deezer. Rafraîchi après 30 min.
- [x] Recommandations et exploration (Deezer) : « Artistes à découvrir » à l'accueil (artistes similaires à ceux que vous suivez, aimez et écoutez, sans ceux que vous connaissez déjà), « Artistes similaires » sur la page d'un artiste, « Playlists du moment » (playlists éditoriales et communautaires, avec leur page : lire, aléatoire), « Explorer par genre » (classements par genre : albums, titres, playlists, artistes). La sélection de la rédaction était déjà là.
- [x] Liens profonds : `echo://` et `monochrome://` (album, artiste, titre, recherche), liens Deezer collés dans la recherche, bouton Partager sur albums et artistes.
- [x] Intégrations Apple :
  - CarPlay (iOS) : onglets Bibliothèque (titres aimés, écoutés récemment, playlists, albums), Téléchargements et Accueil (titres populaires, playlists du moment, sélection de la rédaction) ; choisir un titre lit la liste et ouvre « À l'écoute ». L'autorisation `com.apple.developer.carplay-audio` doit être accordée par Apple pour signer sur un appareil ; pas encore essayé sur un écran CarPlay.
  - Widget « En cours de lecture » (iOS : petit, moyen, écran verrouillé) avec pochette, lecture/pause, précédent et suivant ; ses boutons agissent dans l'app. Vérifié dans le simulateur.
  - App Intents (iOS et macOS) : lire une playlist, les titres aimés, les téléchargements, lecture/pause, titre suivant et précédent, avec des phrases Siri en français et dans Raccourcis.
  - Top Shelf (tvOS) : écoutés récemment, titres aimés et albums ; un élément ouvre l'album ou lit le titre. Testé par tests unitaires, pas encore sur une Apple TV.
  - Le partage passe par l'App Group `group.com.monochrome`, à déclarer dans le compte développeur.
