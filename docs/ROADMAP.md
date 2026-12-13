# Roadmap

Decisions made:
- **Audio source: torrents first.** The catalog is used for metadata only. Direct sources (Bandcamp, Audiomack, hearthis.at) are fallbacks.
- A separate repository from the web fork.
- **SwiftUI everywhere**, tvOS included.
- Structure modelled on PopcornTimeTV.

## Phase 1 — Skeleton ✅ (v0.1.0)
- [x] XcodeGen project: 3 apps, `EchoKit` ×3, offline macOS tests.
- [x] Catalog client (`search`, `releases/:id`, `artists/:id`): retries on 502/503/504, in-memory cache, identical in-flight requests merged.
- [x] **Deezer catalog** (`DeezerCatalog`, behind the `MusicCatalog` protocol) instead of tracks.monochrome.st, which lagged weeks behind (Justice's single "Pusher" was still missing a month after release). Searches tracks, albums and artists; track and disc numbers, ISRC, labels, full discography, duplicate editions removed, retry on the quota error.
- [x] apibay provider (categories 101/104/199).
- [x] Release name parsing (format, 24-bit, bitrate, year, collection, 5.1, vinyl, image + CUE).
- [x] Release ranking (artist required, title, year, format, seeders, size).
- [x] Picking a track's file inside an album torrent (number, title, disc).
- [x] `TorrentStreamSession` (a new streamer per play, 127.0.0.1 address, two-step purge at launch).
- [x] `PlayerController`:
  - tries up to 4 torrents per album and stays on the chosen one;
  - skips tracks with no source automatically;
  - Now Playing and remote commands;
  - background audio session.
- [x] Interface: search, album (available sources), artist, mini player, player screen (torrent health, queue).
- [x] **End-to-end playback verified** on real swarms (albums, singles, packs, race between torrents).

## Phase 2 — PopcornTorrent engine (branch `music-multifile` of [RougeCiel/PopcornTorrent](https://github.com/RougeCiel/PopcornTorrent/tree/music-multifile), proposed upstream in [Radiomyme/PopcornTorrent#1](https://github.com/Radiomyme/PopcornTorrent/pull/1))
- [x] **Switch files within a torrent without restarting it**: `switchToFileWithSelection:readyToPlay:failure:error:`. Peers, metadata and pieces already downloaded are kept. The app uses it for the next track of the same album.
- [x] **Prefetching the next track**: `prefetchFileAtIndex:`, at low priority behind the window, into the real file rather than the part file. The app prefetches the next track of the same album.
- [x] **Metadata in the resume data** (`save_info_dict`): a magnet played before restarts without the DHT.
- [x] `applyPriorities` no longer resets the torrent's other files.
- [x] 3 offline tests: file switch, prefetch, metadata in resume data. 52 tests in total, 0 failures.
- [x] **Several active torrents per session**: the next track from another album starts on a second streamer prepared ahead of time, capped at 512 KiB/s (`downloadRateLimit`) until the current file is complete, then promoted when its track comes up. Tested on two torrents in parallel, one server each.
- [x] **Race between torrents**: when a track starts, the 3 best candidate torrents start together and the first one ready plays; the others stop (their data stays in the cache). Those that do not contain the track are discarded. The current or prepared torrent resumes alone, without a race.
- [x] **Replay from the cache**: the torrent of every track played is remembered (1,500 tracks). Played again, a track whose torrent is cached starts from there without a catalog or provider search (about 1 s instead of 8 after a relaunch). Resume data is written as soon as the metadata arrives, at the end of the file and in the background, not only on stop: an app killed during playback also resumes from disk.
- [x] **"Audio" profile** (`PTStreamProfileAudio`): 512 KiB ready head, an 8 MiB window ahead of the player (only the head at top priority), last piece awaited only for M4A/MP4/ALAC (`moov` at the end), neither FLAC nor MP3.
- [x] **Persistent cache**:
  - one folder per torrent, named after its info-hash (`directoryName`);
  - resume data is kept after playback;
  - over the quota, the least recently played go first;
  - never the current or the prepared torrent;
  - settings: size used, quota, clear.
  Sharing policy: no seeding outside playback.
- [x] **Sharing during playback**: an upload limit for the whole session (`uploadRateLimit`, 128 KiB/s by default); uploads turned off (`uploadsAllowed`) on cellular unless allowed, and in Low Data Mode (`NWPathMonitor`). Off means no upload slot, no "allowed fast" pieces, and no more exemption for the local network. Settings: limit, cellular (iOS), current state.
- [x] **No local network discovery**: UPnP, NAT-PMP and LSD off on every platform (`localNetworkDiscoveryAllowed`): no port opened on the router, no torrent announced to the local network.
- [x] **iOS background**:
  - streams keep running while audio plays (iOS does not suspend the app);
  - a suspension detector in the engine (`reopensNetworkAfterSuspension`) reopens the network on wake after a pause, for example when resuming from the lock screen;
  - a background task covers loading between two tracks;
  - interruptions (calls) and unplugging headphones pause playback.
- [ ] Check the background behaviour on a real iPhone: locked screen, tracks from different albums in a row, resuming after a 5 min pause.
- [x] **Tracks split by CUE**: one image per disc with its sheet. The sheet is read separately, right away (`fetchFileAtIndex:`, pieces with deadlines). The track plays as a time range of the image (`forwardPlaybackEndTime`). The next track of the same image does not switch files. Without a readable sheet, the range is estimated from the catalog durations. UTF-8 or Windows-1252 parsing; numbering that differs from the catalog is matched by title.
- [x] `project.yml` points to the GitHub fork (URL + branch) instead of the local clone.

## Phase 3 — Sources
- [x] **Knaben and torrents-csv providers** alongside apibay, merged by info-hash. Short queries (cleaned title, first two artists, no accents, artist alone, "discography" for singles). Artist and title matched on whole words, HTML-decoded names. Out of 90 random releases, 64 have an accepted torrent instead of 33. The player tries 6 torrents instead of 4.
- [x] **Internet Archive** (archive.org) as a provider: every item has a torrent, seeded by the Archive with its servers as web seeds (HTTP), so it plays without peers. The `.torrent` is fetched on the first play (immediate metadata), the magnet afterwards. Covers eTree's Live Music Archive (concerts), netlabels and albums uploaded by users. Ready in 7 s on a test FLAC.
- [x] **Bandcamp as a fallback** (direct HTTP, 128 kbit/s MP3): when no torrent plays a track, the artist's Bandcamp page (site search, `data-tralbum`) plays it if it streams it. Matched on artist and album or track title, then on track title (or number and duration). The queue greys out a track only if it has neither a torrent nor a Bandcamp stream. Offline downloads too: without a torrent, tracks come from Bandcamp (folder `bandcamp-<id>`); tracks missing from the downloaded torrent are completed from Bandcamp.
- [x] ~~**SoundCloud as a fallback**~~: removed, never used (it needed a SoundCloud app's credentials). The direct sources are Bandcamp, Audiomack and hearthis.at.
- [x] **hearthis.at** (public API, no key): DJ sets, mixes and live sets of 20 min or more, played as MP3 from hearthis. "Trending sets" on the home screen, "Sets and live" on an artist page (their own sets and those recorded by others, without namesakes), "DJ sets" in the search results. It is also the last direct source for a catalog track, after Bandcamp, when the artist uploaded it there (same title, same duration). Verified in the simulator (Justice, live at Glastonbury 2024).
- [x] **Audiomack** (official Data API, OAuth 1.0a signed with the user's own key, requested from Audiomack): an "Audiomack" shelf in search, and a direct source for a catalog track without a torrent, if its artist published it (same title, same duration when the API gives it). Matching never calls `/play`. As the signed URL expires within seconds, the MP3 is fetched in a single request into a listening cache (the last 40) and then played locally, so AutoMix applies too. Listening only: excluded from downloads. Signature verified against the RFC 5849 example; not verified live for lack of a key. To confirm with the first key: the exact shape of the search and `/play` responses (tolerant parsing until then).
- [x] **Bitsearch** (DHT index, music category) as a 4th provider. **Other releases of the same song**: when a track's album has no torrent, or only with fewer than 3 seeders, the app looks for the song on the artist's other records (a single's album, a best-of) through Deezer and takes the best-seeded release. (The optional Torznab source was removed, never used.) Out of 47 radio albums, 39 now have a source instead of 37; 3 of the 9 remaining tracks play from another release. The other public sites tried (1337x, TorrentGalaxy, LimeTorrents, BTDigg, TheRARBG…) are blocked by DNS or Cloudflare.
- [x] Catalog: search adds `/search/releases`, and the artist page completes the discography (the API caps it at 10 albums and 10 singles).
- [x] Stricter matching: a "Lone Justice - …" torrent is no longer taken for a Justice album (in "Artist - Album", no other words before the name, "The" excepted); acronyms ("D.A.N.C.E.") and short words are compared as whole words in file names.
- [x] Durations compared to rule out another recording: another release of the track (single → album) must have the same duration within 3 %, Bandcamp too, and a torrent file much shorter or longer than the catalog track (live, radio edit) rules that torrent out and restarts the track on another source.
- [ ] Recent singles and niche releases with no public torrent or Bandcamp page: nothing to do on the app side, for lack of a source.
- [x] **Full discography** (artist page › Show all, from 7 releases in a shelf): Albums / Singles and EPs / Compilations filter; sort by newest, oldest (by year, undated last) or by title (by letter, accents ignored, digits under "#"); the sort is remembered.
- [x] Interface: search pagination (infinite scrolling of tracks, albums and artists, Deezer's next page).
- [x] Queue resolved ahead of time: during playback, the next 3 tracks (after preparing the next one) have their release and torrents looked up and cached; those with no source at all are greyed out before their turn. Simultaneous searches for the same release are merged. To verify on a real swarm.
- [x] Discography packs for singles and EPs (search "artist discography", pack name checked) with file checks: in a pack, the file in the release's folder wins, another version (live, remix, instrumental, acoustic, demo) is not taken, and a pack without the track is discarded. A download takes only the files found.
- [x] Quality target in the settings (Hi-Res 24-bit, CD lossless, MP3 320) and a "lossless only" option.
- [x] Quality adapted to the measured throughput: after 15 s of waiting within 90 s while the swarm delivers less than the file's bitrate (torrent size / release duration), the track resumes at the same position from a torrent of the release at most 60 % as heavy (MP3 for a FLAC), the best seeded; the rest of the release follows. "Lossless only" is respected. To verify on a real slow swarm.
- [x] Availability shown in lists: the queue checks the next 3 tracks and greys out those with no source.

## Phase 4 — Player
- [x] **Gapless playback and crossfade** (`TransitionPolicy`): the next track is queued in the `AVQueuePlayer` as soon as its file is ready (read from disk if complete). The crossfade (1 to 12 s setting) goes through a second player with an equal-power curve. Still to do: the engine's HTTP item does not signal its end, so a fallback (time ≥ duration + 0.3 s) leaves a short gap after a streamed track; to fix in PopcornTorrent (end of the gated response).
- [x] **AutoMix** (like Apple Music's, from the ideas of VertexSelection/automix-engine, rewritten in Swift without its code or models): `AudioAnalyzer` (Accelerate) reads the last minute of the current track and the start of the next. It derives the tempo, the beat grid and the downbeats (kick-marked beats), the loudness, and the vocal share (tonal 300 Hz–3.4 kHz band). `AutoMixPlanner` brings the next track in on a downbeat, matched to the first one's tempo (±6 %), with 32, 16 or 8 beats of overlap. It picks the exit point so as not to cut a sung phrase, swaps the bass over one bar (shelf in the tap) and brings the incoming track back to its own tempo over 6.5 s. When there is no common rhythm, it does a fade that skips silences. Both players start on the host clock. The setting is under Playback and applies to downloaded or cached tracks; the crossfade remains the fallback. Differences from automix-engine: no stem separation (Demucs) or CUE-DETR, so no stem-by-stem vocal swap. Verified in the simulator (Genesis → Let There Be Light: 32 beats, ×1.0018) and on 4 real transitions (correct tempos, analysis in 0.7 s).
- [x] **Recovery from stalls** (`StallPolicy`): an item that failed or stalled for 12 s (36 s if bytes are still arriving) is reopened at the same position, at most twice a minute. Beyond that, the source is dropped and the next track starts. Still to do: diagnosis via `firstMissingOffset` and switching to another torrent.
- [x] Equalizer via `MTAudioProcessingTap`: biquads with 3 to 32 bands, preamp, presets (iOS, macOS, tvOS).
- [x] **Smoothness**: covers requested from the Deezer CDN at the displayed size (120 to 1000 px), downscaled off the main thread and kept in memory and disk caches; allocation-free equalizer tap (about 6 times less CPU during playback).
- [x] **Audio output** in the same tap: ReplayGain normalization (track or album, preamp, peak-limited) read from FLAC Vorbis comments and MP3 TXXX frames, mono, headphone crossfeed (3 levels).
- [x] AutoEQ: per-headphone correction (8,850 measurements, index kept for a week), applied before the equalizer.
- [x] **Shuffle and repeat** (`QueueOrder`): the queue is shuffled around the current track and returns to its order when shuffle is turned off. Repeat queue or track, prepared gaplessly. **Sleep timer** (5 to 90 min or end of track). Playback speed was removed. Repeat and shuffle controls on the lock screen.
- [x] Artist or track radio and autoplay at the end of the queue (Deezer radio, popular tracks first).
- [x] Ogg Opus and Vorbis without VLCKit: AVFoundation plays them on recent systems, over HTTP too (verified on macOS 26). `.ogg`, `.opus`, `.oga` files and Opus/Ogg torrents are taken when the system plays them (runtime check), discarded otherwise.

## Phase 5 — Offline
- [x] **Downloaded albums** (Library tab, button on an album page):
  - one album at a time, through a `PTTorrentStreamer` (`PTTorrentDownloadManager` takes only one video file per torrent): the first track "streamed", the others prefetched (`DownloadPlan`), images and CUE sheets included;
  - in the cache folder (what has already been played is reused), then every complete file is hard-linked into Application Support/Monochrome/Downloads/<info-hash>/: it stays when the cache releases the torrent, without a second copy;
  - offline playback from the files (CUE image ranges included), gapless between downloaded tracks;
  - the queue resumes at launch; a torrent held by the player waits for playback to end;
  - a torrent finished before its other files were requested is restarted on a missing file (the engine does not resume a finished torrent that was paused: see below).
- [x] Engine: `prefetchFileAtIndex:` (and `fetchFileAtIndex:`) on a finished torrent restarts it: resume if it was paused, a new announce to trackers and the DHT, and a connection attempt that puts its seeds back among the candidates (libtorrent had removed them). Offline test: the next track downloads in 3 s without the seed being given again.
- [x] Background downloads on iOS: on iOS 26, a continued processing task (`BGContinuedProcessingTask`) starts with the download and carries it on in the background, with progress shown by the system; on leaving the app, the ~30 s granted; a processing task (`BGProcessingTask`, network required) resumes the unfinished queue when the device is idle. To verify on a real iPhone (the simulator does not launch these tasks by itself).
- [x] **Playlists and discographies**: Download button on a playlist and on liked tracks (from each album, only the track's file is fetched; "2/5" counter, stop); "Download all" on the discography (releases shown by the filter, one album at a time). Tracks taken one by one are added to the album already present; the whole album downloaded later replaces the files that came from another torrent. The track's release is the catalog's (not another release of the same song, as during playback).
- [x] Tagging and export: Downloads › long press › Export… copies the album into an "Artist - Album (Year)" folder chosen in Files or the Finder, tracks named "03 Title.flac", tagged from the catalog (title, artists, album, track and disc numbers, year, ISRC, label) with the 1000×1000 cover embedded (FLAC: Vorbis comments and PICTURE block, MP3: ID3v2.4), and `cover.jpg` next to them. The app's files are not modified (linked to the stream cache). Disc images copied as they are with their CUE. Verified in the simulator and with ffprobe.

## Phase 6 — Features

- No calls to Monochrome's domains (`*.monochrome.st`, `*.monochrome.tf`): Deezer catalog, no Monochrome accounts or sync. The old `tracks.monochrome.st` client is removed.
- [x] **Local library** (Library tab, `UserLibrary`, Application Support/Monochrome/user-library.json):
  - liked tracks (heart on the player screen, track menu), saved albums (heart on an album page), followed artists (Follow button);
  - history: 500 plays, a replay within 30 min moves the entry up instead of adding one; "Recently played" at the top of the Library;
  - playlists: create, rename, delete, add from a track's menu, the player screen or an album page, reorder and remove (iOS, macOS), mosaic cover;
  - downloads become a page of the Library.
- [x] **Folders and pins**: a playlist in at most one folder (deleting a folder keeps its playlists), pinned playlists and folders at the top (long press › Pin, Move to).
- [x] **Import from the web version** (Library › … › Import from Monochrome web, iOS and macOS): the JSON from Settings › Export library. Liked tracks, albums, artists, playlists and folders found in Deezer (ISRC first, otherwise title, artist and duration within 5 s); history is not imported (the export loses its dates). What already exists is not duplicated; a playlist already imported is not completed by a second import.
- [x] **Lyrics** (LRCLIB): button next to the title on the player screen. On iPhone they replace the cover, on large screens the queue. Synced: the line being sung is highlighted and centered, tapping a line jumps to it. Otherwise plain text, or "Instrumental". Exact search (title without "feat." or soundtrack mention, artist, album, duration), then a free search within 5 s, synced first. Disk cache (a miss is searched again after a week).
- [x] **Scrobbling** (Settings › Scrobbling): ListenBrainz (token) or a Maloja server (same API, other address), Last.fm (the user's API key and secret, then credentials) and Libre.fm (credentials). "Now playing" at the start of the track, a listen counted after half the track or 4 min actually heard (seeks don't count, tracks over 30 s). Queue on disk, sent in batches of 50, kept on failure. Tokens and session keys in the Keychain, password never stored.
- [ ] Scrobbling: verify a real Last.fm and Libre.fm login (only a ListenBrainz rejection has been tried).
- [x] **Home** (Search with no query): recently played (one entry per song), new releases from followed artists (last 90 days, 3 per artist, at most 24 artists), Deezer editorial picks, tracks, albums and artists from the Deezer charts. Refreshed after 30 min.
- [x] **Home tab** (Apple Music / Spotify style, its own tab on iOS, macOS and tvOS): quick tiles of the last tracks played, a hero carousel of the top albums and playlists (tinted with each cover's colour, parallax, turns by itself every 7 s, not with Reduce Motion nor on Apple TV), the Top 20 in numbered columns, "Top par genre" (genre pills, the genre's chart of the day, remembered), then the shelves. Search with no query shows every genre as a coloured tile; a genre's page has a banner, Play / Shuffle of its Top 20, its albums, playlists and artists. Cards lose their grey plate everywhere. See [AUDIT.md](AUDIT.md).
- [x] **Taste profile and personal home** (`EchoKit/Taste`, `TasteStore`, `taste.json`): an on-device profile from plays (21-day half-life), likes, saved albums, follows, playlists, explicit picks and skips (under 30 s, negative); genres learnt from Deezer album genres in the background. The home screen opens on the favourite genre and leads with "Vos mix", new releases for you, heavy rotation, "Because you listen to X" and "Rediscover". A "Vos goûts" page (home button, Settings) shows the shares by genre and lets you pick genres and artists, hide an artist, or reset. See [AUDIT.md](AUDIT.md).
- [x] **Liquid Glass (iOS 26.1+)**: Search as the tab bar's search role, the bar minimises on scroll, the mini player is the tab bar accessory, the player grows out of it (the card, the flying cover, the mini row riding its top edge) and shrinks back into it, closing with a swipe down; green switches; titles in the bar only once the page header scrolled away.
- [x] **Queue**: Play Next and Add to Queue in every track, album and playlist menu (with a short confirmation). The queue panel reorders by drag, removes by swipe, clears what is next, and keeps autoplay tracks apart with their own switch (`QueueEdit`, tested).
- [x] **Player redesign**: cover, lyrics or queue under one title row (like, "•••" menu for the rare actions), transport, system volume, then lyrics · AirPlay · queue. Wide screens keep the cover beside the chosen panel.
- [x] **Artist page**: a full-bleed photo header that stretches on pull, with the name and Play over it.
- [x] **Library search**: scopes (all, tracks, albums, artists, playlists) over likes, playlists, saved albums, artists and history; search and a remembered sort in the Liked, Albums and Artists pages. Search keeps the last 12 searches.
- [x] **Sharing**: tracks, catalog playlists, albums and artists share their Deezer link with title and cover; a personal playlist is shared as text.
- [x] **Listening recap** (`ListeningStats`, `listening-stats.json`): time actually heard per month, plays past 30 s (or half the track), top artists, tracks and genres, months and time of day, for the month, the year or all time. A home card from 30 min in the month.
- [x] **Control Center (iOS 18+)**: a "Start a mix" control (for you, on repeat, favourites, energy, chill, new releases, liked, discovery or favourite genre) and a play/pause toggle; the mix is also a Siri shortcut. Needs a signed build to show.
- [x] **Saved playlists**: a Deezer playlist is saved with a heart and keeps its source ("Update from Deezer", up to 1,000 tracks; "See the Deezer playlist"); the queue and any mix save as a playlist.
- [x] **Personal mixes** (`EchoKit/Mixes`, `MixStore`, Caches/Monochrome/personal-mixes.json): "Made for you" on the home screen with On repeat, Favourites (weekly), Energy, Chill and New releases, made each day from the listener's taste, renewable, removable track by track (30 days).
- [x] **"J'ai envie de…" generator**: a mood, up to 3 styles, how much discovery, a length, optionally an artist and no explicit content; play, regenerate or save. Mood comes from cheap clues (mood radios, album genre, title words, playlist names): Deezer has no per-track energy.
- Decided against: iCloud sync (the app stays standalone, no App Store), release notifications (no account or server), an explicit-content filter, Spotlight and Handoff, localisation (not for now).
- [x] Recommendations and discovery (Deezer): "Artists to discover" on the home screen (artists similar to those you follow, like and play, without those you already know), "Similar artists" on an artist page, "Trending playlists" (editorial and community playlists, with their page: play, shuffle), "Browse by genre" (charts per genre: albums, tracks, playlists, artists). The editorial picks were already there.
- [x] Deep links: `echo://` and `monochrome://` (album, artist, track, playlist, search), Deezer links pasted into search.
- [x] Apple integrations:
  - CarPlay (iOS): Library (liked tracks, recently played, playlists, albums), Downloads and Home tabs (popular tracks, trending playlists, editorial picks); picking a track plays the list and opens "Now Playing". The `com.apple.developer.carplay-audio` entitlement must be granted by Apple to sign for a device; not tried on a CarPlay screen yet.
  - "Now Playing" widget (iOS: small, medium, lock screen) with cover, play/pause, previous and next; its buttons act in the app. Verified in the simulator.
  - App Intents (iOS and macOS): play a playlist, liked tracks, downloads, play/pause, next and previous track, with Siri phrases in French and in Shortcuts.
  - Top Shelf (tvOS): recently played, liked tracks and albums; an item opens the album or plays the track. Tested with unit tests, not yet on an Apple TV.
  - Sharing goes through the App Group `group.com.monochrome`, to be declared in the developer account.
