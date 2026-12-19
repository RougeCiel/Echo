# Echo — Monochrome for Apple (iOS · macOS · tvOS)

A native Swift / SwiftUI music player for Apple platforms. It started as a port of [Monochrome](https://github.com/monochrome-music/monochrome) and is still inspired by it (interface, features, import of a Monochrome web library), but it shares almost no code with it: Echo uses the Deezer catalog for metadata and streams audio from torrents.

Its structure follows PopcornTimeTV:

- **EchoKit** (framework, 3 platforms) holds the pure logic: models, the catalog client (Deezer, metadata only), torrent providers, release ranking, and picking a track's file inside an album torrent. The framework imports neither UIKit/AppKit nor the torrent engine.
- **Echo/Shared** holds the code of the 3 apps: playback (`PlayerController`, which drives AVPlayer, and `TorrentStreamSession`, which drives PopcornTorrent) and the SwiftUI interface.
- **Audio source: torrents first** (direct sources such as Bandcamp as fallbacks). [PopcornTorrent](https://github.com/RougeCiel/PopcornTorrent/tree/music-multifile) (libtorrent plus a local HTTP server that serves only verified pieces) streams the track's file. AVPlayer plays it from `http://127.0.0.1:<port>/<file>`.

## Build

```bash
brew install xcodegen
xcodegen generate          # generates Echo.xcodeproj from project.yml
open Echo.xcodeproj  # schemes EchoiOS / EchoMac / EchotvOS
```

Never edit `Echo.xcodeproj` (it is generated): edit `project.yml`.

### Signing on a device (once per developer)

Bundle ids and App Groups are unique at Apple, so each developer signs with
their own. Don't choose the team in Xcode (`xcodegen generate` would undo it):

```bash
cp Config/Signing.local.example.xcconfig Config/Signing.local.xcconfig
```

In `Config/Signing.local.xcconfig` (ignored by git), set:

- `DEVELOPMENT_TEAM`: your Team ID, from Xcode › Settings › Accounts;
- `ECHO_BUNDLE_PREFIX`: a prefix of your own, such as `com.yourname.echo`.

Then run `xcodegen generate`. The App Group follows the prefix. CarPlay needs
an entitlement Apple grants on request, so it is off by default. If your team
has it, set `ECHO_IOS_ENTITLEMENTS = Echo/iOS/EchoiOS-CarPlay.entitlements`.

## Tests

```bash
tools/run-tests.sh
```

The EchoKit unit tests run on macOS, offline, from the fixtures in `EchoTests/Fixtures`.

## Roadmap

See [docs/ROADMAP.md](docs/ROADMAP.md).
