import EchoKit
import SwiftUI

/// The app's sections (the web sidebar's Home / Settings, plus the player).
enum AppSection: Hashable, CaseIterable {
    case home, search, downloads, nowPlaying, settings

    var title: String {
        switch self {
        case .home: return "Accueil"
        case .search: return "Rechercher"
        case .downloads: return "Bibliothèque"
        case .nowPlaying: return "À l'écoute"
        case .settings: return "Réglages"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .downloads: return "books.vertical"
        case .nowPlaying: return "play.circle"
        case .settings: return "gearshape"
        }
    }
}

/// Dark, monochrome shell for every platform:
/// - macOS: the web's sidebar (logo, nav items with a white active pill) and
///   the floating glass player bar over the page; the bar opens "À l'écoute".
/// - iOS: tabs, the floating glass player above the tab bar, the full player
///   as a full-screen cover.
/// - tvOS: top tabs, the player as a tab (no floating bar on Apple TV).
struct RootView: View {
    @State private var wish = MixWish.shared

    var body: some View {
        Group {
            #if os(macOS)
            MacRoot()
            #elseif os(tvOS)
            TVRoot()
            #else
            PhoneRoot()
            #endif
        }
        .preferredColorScheme(.dark)
        .tint(Mono.foreground)
        #if !os(tvOS)
        .toggleStyle(MonoSwitchToggleStyle())
        #endif
        .privacyNoticeOnFirstLaunch()
        .toastOverlay()
        #if !os(iOS)
        // « J'ai envie de… » presents its own picker while it is up.
        .playlistPicker(active: !wish.isPresented)
        .mixWishSheet()
        #endif
    }
}

// MARK: - iOS

#if os(iOS)
private struct PhoneRoot: View {
    @Environment(PlayerController.self) private var player
    @State private var section: AppSection = .home
    @State private var showsPlayer = false
    @State private var search = SearchModel()
    @State private var homePath = NavigationPath()
    @State private var wish = MixWish.shared
    /// The full player zooms out of the mini player, and back into it.
    @Namespace private var playerZoom

    var body: some View {
        Group {
            if #available(iOS 26.1, *) {
                glassTabs
            } else {
                classicTabs
            }
        }
        // The picker is presented by whatever is on top: the tabs, the
        // player, or « J'ai envie de… ».
        .playlistPicker(active: !showsPlayer && !wish.isPresented)
        .mixWishSheet()
        .fullScreenCover(isPresented: $showsPlayer) {
            NowPlayingView(onDismiss: { showsPlayer = false }, onOpen: { link in
                showsPlayer = false
                section = .search
                Task { await search.open(link, player: player) }
            })
                .playlistPicker()
                .toastOverlay()
                .modifier(ZoomTransition(id: Self.playerZoomID, namespace: playerZoom))
        }
        .onChange(of: player.current == nil) { _, isEmpty in
            if isEmpty { showsPlayer = false }
        }
        .onOpenURL { url in
            guard let link = DeepLink(url: url) else { return }
            showsPlayer = false
            section = .search
            Task { await search.open(link, player: player) }
        }
    }

    private static let playerZoomID = "player"

    /// iOS 26.1 and later, as Apple Music: Search apart at the end of the tab
    /// bar (its field takes the bar's place), the tab bar shrinking when the
    /// page scrolls down, the player in the tab bar's accessory.
    @available(iOS 26.1, *)
    private var glassTabs: some View {
        TabView(selection: $section) {
            Tab(AppSection.home.title, systemImage: AppSection.home.symbol, value: AppSection.home) {
                NavigationStack(path: $homePath) { HomeView() }
            }
            Tab(AppSection.downloads.title, systemImage: AppSection.downloads.symbol, value: AppSection.downloads) {
                LibraryView()
            }
            Tab(AppSection.settings.title, systemImage: AppSection.settings.symbol, value: AppSection.settings) {
                SettingsView()
            }
            Tab(AppSection.search.title, systemImage: AppSection.search.symbol, value: AppSection.search, role: .search) {
                NavigationStack(path: $search.path) { SearchView(model: search) }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            NowPlayingAccessory { showsPlayer = true }
                .modifier(ZoomSource(id: Self.playerZoomID, namespace: playerZoom))
        }
    }

    /// Before: the floating glass player docked above the tab bar.
    private var classicTabs: some View {
        TabView(selection: $section) {
            NavigationStack(path: $homePath) { HomeView() }
                .modifier(MiniPlayerInset(zoom: (Self.playerZoomID, playerZoom)) { showsPlayer = true })
                .tabItem { Label(AppSection.home.title, systemImage: AppSection.home.symbol) }
                .tag(AppSection.home)
            NavigationStack(path: $search.path) { SearchView(model: search) }
                .modifier(MiniPlayerInset(zoom: (Self.playerZoomID, playerZoom)) { showsPlayer = true })
                .tabItem { Label(AppSection.search.title, systemImage: AppSection.search.symbol) }
                .tag(AppSection.search)
            LibraryView()
                .modifier(MiniPlayerInset(zoom: (Self.playerZoomID, playerZoom)) { showsPlayer = true })
                .tabItem { Label(AppSection.downloads.title, systemImage: AppSection.downloads.symbol) }
                .tag(AppSection.downloads)
            SettingsView()
                .modifier(MiniPlayerInset(zoom: (Self.playerZoomID, playerZoom)) { showsPlayer = true })
                .tabItem { Label(AppSection.settings.title, systemImage: AppSection.settings.symbol) }
                .tag(AppSection.settings)
        }
    }
}

/// The view the full player zooms out of (iOS 18 and later).
private struct ZoomSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

/// Zooms the full player out of its source; a swipe down closes it, back
/// into the mini player (iOS 18 and later; a slide from the bottom before).
private struct ZoomTransition: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}
#endif

#if !os(tvOS)
/// Docks the floating player bar at the bottom of a page (above the tab bar
/// on iOS), with the web bar's margins.
private struct MiniPlayerInset: ViewModifier {
    @Environment(PlayerController.self) private var player
    #if os(iOS)
    /// The full player's zoom source (iOS 18 and later).
    var zoom: (id: String, namespace: Namespace.ID)?
    #endif
    let onExpand: () -> Void

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil {
                #if os(macOS)
                NowPlayingBar(onExpand: onExpand)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                #else
                Group {
                    if let zoom {
                        NowPlayingBar(onExpand: onExpand).modifier(ZoomSource(id: zoom.id, namespace: zoom.namespace))
                    } else {
                        NowPlayingBar(onExpand: onExpand)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                #endif
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.current == nil)
    }
}
#endif

// MARK: - macOS

#if os(macOS)
private struct MacRoot: View {
    @Environment(PlayerController.self) private var player
    @State private var section: AppSection = .home
    @State private var search = SearchModel()
    @State private var homePath = NavigationPath()

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $section)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            detail
                .background(Mono.background.ignoresSafeArea())
        }
        .onOpenURL { url in
            guard let link = DeepLink(url: url) else { return }
            section = .search
            Task { await search.open(link, player: player) }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch section {
        case .home:
            NavigationStack(path: $homePath) { HomeView() }
                .modifier(MiniPlayerInset { section = .nowPlaying })
        case .search:
            NavigationStack(path: $search.path) { SearchView(model: search) }
                .modifier(MiniPlayerInset { section = .nowPlaying })
        case .downloads:
            LibraryView()
                .modifier(MiniPlayerInset { section = .nowPlaying })
        case .nowPlaying:
            NowPlayingView(onOpen: { link in
                section = .search
                Task { await search.open(link, player: player) }
            })
        case .settings:
            SettingsView()
                .modifier(MiniPlayerInset { section = .nowPlaying })
        }
    }
}

/// .sidebar: the logo, then nav items (muted, --secondary on hover, the active
/// one a white pill with dark text), and what is playing at the bottom.
private struct Sidebar: View {
    @Environment(PlayerController.self) private var player
    @Binding var selection: AppSection

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EchoWordmark()
                .padding(.horizontal, 12)
                .padding(.bottom, 18)
            ForEach(AppSection.allCases, id: \.self) { item in
                SidebarItem(section: item, selected: selection == item) { selection = item }
            }
            Spacer()
            if let track = player.current {
                Rectangle().fill(Mono.border).frame(height: 1).padding(.bottom, 8)
                Button { selection = .nowPlaying } label: {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, cornerRadius: 4).frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.callout.weight(.medium)).foregroundStyle(Mono.foreground)
                            Text(track.artistLine).font(.caption).foregroundStyle(Mono.mutedForeground)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MonoRowButtonStyle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct SidebarItem: View {
    let section: AppSection
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: section.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                Text(section.title)
                    .font(.body.weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Mono.primaryForeground : (hovering ? Mono.foreground : Mono.mutedForeground))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: Mono.radius, style: .continuous)
                    .fill(selected ? Mono.foreground : (hovering ? Mono.secondary : .clear))
            }
            .offset(x: hovering && !selected ? 4 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif

// MARK: - tvOS

#if os(tvOS)
private struct TVRoot: View {
    @Environment(PlayerController.self) private var player
    @State private var section: AppSection = .home
    @State private var search = SearchModel()
    @State private var homePath = NavigationPath()

    var body: some View {
        TabView(selection: $section) {
            ForEach(AppSection.allCases, id: \.self) { item in
                page(item)
                    .tabItem { Label(item.title, systemImage: item.symbol) }
                    .tag(item)
            }
        }
        .background(Mono.background.ignoresSafeArea())
        .onOpenURL { url in
            guard let link = DeepLink(url: url) else { return }
            section = .search
            Task { await search.open(link, player: player) }
        }
    }

    @ViewBuilder
    private func page(_ section: AppSection) -> some View {
        switch section {
        case .home: NavigationStack(path: $homePath) { HomeView() }
        case .search: NavigationStack(path: $search.path) { SearchView(model: search) }
        case .downloads: LibraryView()
        case .nowPlaying:
            NowPlayingView(onOpen: { link in
                self.section = .search
                Task { await search.open(link, player: player) }
            })
        case .settings: SettingsView()
        }
    }
}
#endif
