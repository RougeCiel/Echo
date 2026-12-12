# Echo — Monochrome for Apple (iOS · macOS · tvOS)

A native Swift / SwiftUI music player for Apple platforms. It started as a port of [Monochrome](https://github.com/monochrome-music/monochrome) and is still inspired by it (interface, features, import of a Monochrome web library), but it shares almost no code with it: Echo uses the Deezer catalog for metadata and streams audio from torrents.

Its structure follows PopcornTimeTV:

- **MonochromeKit** (framework, 3 platforms) holds the pure logic: models, the catalog client (Deezer, metadata only), torrent providers, release ranking, and picking a track's file inside an album torrent. The framework imports neither UIKit/AppKit nor the torrent engine.
- **Monochrome/Shared** holds the code of the 3 apps: playback (`PlayerController`, which drives AVPlayer, and `TorrentStreamSession`, which drives PopcornTorrent) and the SwiftUI interface.
- **Audio source: torrents first** (direct sources such as Bandcamp as fallbacks). [PopcornTorrent](https://github.com/RougeCiel/PopcornTorrent/tree/music-multifile) (libtorrent plus a local HTTP server that serves only verified pieces) streams the track's file. AVPlayer plays it from `http://127.0.0.1:<port>/<file>`.

## Build

```bash
brew install xcodegen
xcodegen generate          # generates Monochrome.xcodeproj from project.yml
open Monochrome.xcodeproj  # schemes MonochromeiOS / MonochromeMac / MonochrometvOS
```

Never edit `Monochrome.xcodeproj` (it is generated): edit `project.yml`.

## Tests

```bash
tools/run-tests.sh
```

The MonochromeKit unit tests run on macOS, offline, from the fixtures in `MonochromeTests/Fixtures`.

## Roadmap

See [docs/ROADMAP.md](docs/ROADMAP.md).
