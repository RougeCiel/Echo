# Monochrome pour Apple (iOS · macOS · tvOS)

Portage natif en Swift / SwiftUI de [Monochrome](../monochrome), sur l'architecture de PopcornTimeTV :

- **MonochromeKit** (framework, 3 plateformes) contient la logique pure : modèles, client du catalogue (`tracks.monochrome.st`, métadonnées seulement), fournisseurs de torrents, classement des releases, choix du fichier d'une piste dans un torrent d'album. Le framework n'importe ni UIKit/AppKit ni le moteur torrent.
- **Monochrome/Shared** contient le code des 3 apps : lecture (`PlayerController` qui pilote AVPlayer, `TorrentStreamSession` qui pilote PopcornTorrent) et interface SwiftUI.
- **Source audio : torrent uniquement.** [PopcornTorrent](https://github.com/Radiomyme/PopcornTorrent) (libtorrent + serveur HTTP local qui ne sert que les morceaux vérifiés) diffuse le fichier de la piste. AVPlayer le lit sur `http://127.0.0.1:<port>/<fichier>`.

## Build

```bash
brew install xcodegen
xcodegen generate          # génère Monochrome.xcodeproj depuis project.yml
open Monochrome.xcodeproj  # schémas MonochromeiOS / MonochromeMac / MonochrometvOS
```

Ne modifie jamais `Monochrome.xcodeproj` (il est généré) : modifie `project.yml`.

## Tests

```bash
tools/run-tests.sh
```

Les tests unitaires de MonochromeKit tournent sur macOS, hors ligne, à partir des fixtures de `MonochromeTests/Fixtures`.

## Feuille de route

Voir [docs/ROADMAP.md](docs/ROADMAP.md).
