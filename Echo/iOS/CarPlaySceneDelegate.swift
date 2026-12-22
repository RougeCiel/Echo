import CarPlay
import EchoKit
import UIKit

/// The app in the car: library, downloads and the catalog's charts, as
/// CarPlay audio templates. Choosing a track plays its list from there and
/// shows Now Playing.
@MainActor
final class CarPlaySceneDelegate: UIResponder, @preconcurrency CPTemplateApplicationSceneDelegate {
    private var interface: CPInterfaceController?
    private let images = CarPlayImages()

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        interface = interfaceController
        let tabs = CPTabBarTemplate(templates: [libraryTab(), downloadsTab(), homeTab()])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        interface = nil
    }

    // MARK: Tabs

    private func libraryTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Bibliothèque", sections: [])
        template.tabImage = UIImage(systemName: "music.note.house")
        template.emptyViewTitleVariants = ["Bibliothèque vide"]
        let refresh = { [weak self, weak template] in
            guard let self, let template else { return }
            template.updateSections(self.librarySections())
        }
        refresh()
        observe(refresh) { _ = LibraryStore.shared.library }
        return template
    }

    private func librarySections() -> [CPListSection] {
        let library = LibraryStore.shared.library
        let liked = library.likedTracks.map(\.item)
        var seen = Set<String>()
        let recent = library.recentTracks(limit: 60).filter { seen.insert($0.id).inserted }.prefix(30).map { $0 }
        var rows: [CPListItem] = []
        rows.append(folder("Titres aimés", subtitle: "\(liked.count) titres", symbol: "heart.fill") { [unowned self] in
            self.trackList("Titres aimés", liked)
        })
        rows.append(folder("Écoutés récemment", subtitle: nil, symbol: "clock") { [unowned self] in
            self.trackList("Écoutés récemment", recent)
        })
        let playlists = library.playlists.map { playlist in
            folder(playlist.name, subtitle: "\(playlist.tracks.count) titres", symbol: "music.note.list") { [unowned self] in
                self.trackList(playlist.name, playlist.tracks)
            }
        }
        let albums = library.savedReleases.prefix(40).map { saved in
            let release = saved.item
            let item = CPListItem(text: release.title, detailText: release.artistLine)
            item.accessoryType = .disclosureIndicator
            images.load(release.artworkURL, into: item)
            item.handler = { [weak self] _, done in
                Task { @MainActor in
                    await self?.openRelease(release)
                    done()
                }
            }
            return item
        }
        var sections = [CPListSection(items: rows)]
        if !playlists.isEmpty { sections.append(CPListSection(items: playlists, header: "Playlists", sectionIndexTitle: nil)) }
        if !albums.isEmpty { sections.append(CPListSection(items: Array(albums), header: "Albums", sectionIndexTitle: nil)) }
        return sections
    }

    private func downloadsTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Téléchargés", sections: [])
        template.tabImage = UIImage(systemName: "arrow.down.circle")
        template.emptyViewTitleVariants = ["Aucun téléchargement"]
        template.emptyViewSubtitleVariants = ["Les albums téléchargés s'écoutent sans réseau."]
        let refresh = { [weak self, weak template] in
            guard let self, let template else { return }
            let items = DownloadManager.shared.library.releases.map { offline in
                let item = CPListItem(text: offline.release.title, detailText: offline.release.artistLine)
                item.accessoryType = .disclosureIndicator
                self.images.load(offline.release.artworkURL, into: item)
                item.handler = { [weak self] _, done in
                    self?.push(self?.trackList(offline.release.title, offline.playableTracks))
                    done()
                }
                return item
            }
            template.updateSections([CPListSection(items: items)])
        }
        refresh()
        observe(refresh) { _ = DownloadManager.shared.library }
        return template
    }

    private func homeTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Accueil", sections: [])
        template.tabImage = UIImage(systemName: "sparkles")
        template.emptyViewTitleVariants = ["Chargement…"]
        Task { [weak self, weak template] in
            await HomeModel.shared.load()
            guard let self, let template, let feed = HomeModel.shared.feed else {
                template?.emptyViewTitleVariants = ["Accueil indisponible"]
                return
            }
            let top = self.folder("Titres populaires", subtitle: nil, symbol: "chart.line.uptrend.xyaxis") { [unowned self] in
                self.trackList("Titres populaires", feed.topTracks)
            }
            let playlists = feed.playlists.map { playlist in
                let item = CPListItem(text: playlist.title, detailText: playlist.curator)
                item.accessoryType = .disclosureIndicator
                self.images.load(playlist.pictureURL, into: item)
                item.handler = { [weak self] _, done in
                    Task { @MainActor in
                        let tracks = (try? await Catalog.shared.playlistTracks(id: playlist.id)) ?? []
                        self?.push(self?.trackList(playlist.title, tracks))
                        done()
                    }
                }
                return item
            }
            let albums = feed.selection.prefix(20).map { release in
                let item = CPListItem(text: release.title, detailText: release.artistLine)
                item.accessoryType = .disclosureIndicator
                self.images.load(release.artworkURL, into: item)
                item.handler = { [weak self] _, done in
                    Task { @MainActor in
                        await self?.openRelease(release)
                        done()
                    }
                }
                return item
            }
            var sections = [CPListSection(items: [top])]
            if !playlists.isEmpty { sections.append(CPListSection(items: playlists, header: "Playlists du moment", sectionIndexTitle: nil)) }
            if !albums.isEmpty { sections.append(CPListSection(items: Array(albums), header: "Sélection de la rédaction", sectionIndexTitle: nil)) }
            template.updateSections(sections)
        }
        return template
    }

    // MARK: Lists

    private func folder(_ title: String, subtitle: String?, symbol: String, open: @escaping () -> CPListTemplate) -> CPListItem {
        let item = CPListItem(text: title, detailText: subtitle, image: UIImage(systemName: symbol))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, done in
            self?.push(open())
            done()
        }
        return item
    }

    private func openRelease(_ release: Release) async {
        let full = (try? await Catalog.shared.release(id: release.id)) ?? release
        push(trackList(full.title, full.tracks))
    }

    /// A list of tracks: choosing one plays the list from it.
    private func trackList(_ title: String, _ tracks: [Track]) -> CPListTemplate {
        let limit = CPListTemplate.maximumItemCount
        let shown = Array(tracks.prefix(limit))
        var items: [CPListItem] = []
        if shown.count > 1 {
            let shuffle = CPListItem(text: "Aléatoire", detailText: nil, image: UIImage(systemName: "shuffle"))
            shuffle.handler = { [weak self] _, done in
                PlayerController.shared.playShuffled(shown)
                self?.showNowPlaying()
                done()
            }
            items.append(shuffle)
        }
        for (i, track) in shown.enumerated() {
            let item = CPListItem(text: track.title, detailText: track.artists.map(\.name).joined(separator: ", "))
            images.load(track.artworkURL, into: item)
            item.handler = { [weak self] _, done in
                PlayerController.shared.play(shown, startAt: i)
                self?.showNowPlaying()
                done()
            }
            items.append(item)
        }
        let template = CPListTemplate(title: title, sections: [CPListSection(items: items)])
        template.emptyViewTitleVariants = ["Aucun titre"]
        return template
    }

    private func push(_ template: CPTemplate?) {
        guard let template, let interface else { return }
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    private func showNowPlaying() {
        guard let interface, interface.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interface.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    /// Calls `refresh` each time what `read` reads changes.
    private func observe(_ refresh: @escaping @MainActor () -> Void, read: @escaping @MainActor () -> Void) {
        withObservationTracking(read) {
            Task { @MainActor [weak self] in
                guard self?.interface != nil else { return }
                refresh()
                self?.observe(refresh, read: read)
            }
        }
    }
}

/// Small covers for CarPlay rows, cached.
@MainActor
private final class CarPlayImages {
    private var cache: [URL: UIImage] = [:]

    func load(_ url: URL?, into item: CPListItem) {
        guard let url else { return }
        if let hit = cache[url] { return item.setImage(hit) }
        Task {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  // The catalogue's bright placeholder (an empty image id): no cover.
                  response.url?.absoluteString.contains("/d41d8cd98f00b204e9800998ecf8427e/") != true,
                  let image = UIImage(data: data) else { return }
            let size = CPListItem.maximumImageSize
            let thumb = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            cache[url] = thumb
            item.setImage(thumb)
        }
    }
}
