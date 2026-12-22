import EchoKit
import SwiftUI

/// Opens the listening recap from any stack.
struct RecapRoute: Hashable {}

/// The listening recap, Replay style: time heard, the artists and tracks
/// heard most, the genres, the months and the time of day, for a month, a
/// year or since the start. Worked out on the device from what was heard.
struct RecapView: View {
    @Environment(PlayerController.self) private var player
    @State private var store = StatsStore.shared
    @State private var period: ListeningStats.Period = RecapView.thisMonth
    /// Artists' photos, by catalog id.
    @State private var photos: [String: URL] = [:]
    /// Genre names, by catalog id.
    @State private var genreNames: [String: String] = [:]
    @State private var confirmReset = false

    var body: some View {
        let summary = store.stats.summary(period)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                #if os(tvOS)
                // The page's title, which Apple TV's bar would draw faded over it.
                Text("Récap d'écoute")
                    .font(MonoFont.pageTitle)
                    .foregroundStyle(Mono.foreground)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Metrics.pagePadding)
                #endif
                periodPicker
                if summary.isEmpty {
                    MonoMessage(symbol: "chart.bar", title: "Rien à compter pour l'instant",
                                message: "Le récap se remplit au fil de vos écoutes, sur cet appareil.")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    hero(summary)
                    topArtists(summary)
                    topTracks(summary)
                    genres(summary)
                    months(summary)
                    dayParts(summary)
                    footnote
                    #if os(tvOS)
                    // The bar's « … » menu is not on Apple TV.
                    Button("Effacer le récap", systemImage: "trash", role: .destructive) { confirmReset = true }
                        .monoSecondaryButtonStyle()
                        .padding(.horizontal, Metrics.pagePadding)
                    #endif
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle("Récap d'écoute")
        .inlineTitleOnPad()
        .settingsTitleEdge()
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Effacer le récap", systemImage: "trash", role: .destructive) { confirmReset = true }
                } label: {
                    Image(systemName: MonoSymbol.more)
                }
                .monoIconLabel("Plus")
            }
        }
        #endif
        .confirmationDialog("Effacer le récap ?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { store.reset() }
        } message: {
            Text("Les minutes et les écoutes comptées sont oubliées. L'historique et la bibliothèque restent.")
        }
        .onAppear { store.flush() }
        .task(id: summary.topArtists.prefix(6).map(\.item.id)) { await loadPhotos(summary) }
        .task { await loadGenreNames() }
    }

    // MARK: Periods

    private static var thisMonth: ListeningStats.Period {
        let c = Calendar.current.dateComponents([.year, .month], from: Date())
        return .month(year: c.year ?? 2026, month: c.month ?? 1)
    }

    /// This month and the two before with something heard, the years, all.
    private var periods: [ListeningStats.Period] {
        var list: [ListeningStats.Period] = [Self.thisMonth]
        for m in store.stats.monthsHeard {
            let p = ListeningStats.Period.month(year: m.year, month: m.month)
            if !list.contains(p) && list.count < 3 { list.append(p) }
        }
        list += store.stats.yearsHeard.map { .year($0) }
        if store.stats.yearsHeard.isEmpty { list.append(.year(Calendar.current.component(.year, from: Date()))) }
        list.append(.all)
        return list
    }

    private var periodPicker: some View {
        ScrollView(.horizontal, showsIndicators: shelfIndicators) {
            HStack(spacing: 8 * Metrics.scale) {
                ForEach(periods, id: \.self) { p in
                    Button(Self.label(p)) { withAnimation(.easeInOut(duration: 0.2)) { period = p } }
                        .buttonStyle(MonoPillButtonStyle(selected: period == p))
                        .accessibilityAddTraits(period == p ? .isSelected : [])
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 4 * Metrics.scale)
        }
        .shelfScrollIndicators()
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    static func label(_ period: ListeningStats.Period) -> String {
        switch period {
        case .month(let y, let m):
            let name = monthName(m)
            return y == Calendar.current.component(.year, from: Date()) ? name : "\(name) \(y)"
        case .year(let y): return String(y)
        case .all: return "Depuis le début"
        }
    }

    static func monthName(_ month: Int, short: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        let names = short ? formatter.shortStandaloneMonthSymbols : formatter.standaloneMonthSymbols
        guard let names, (1...12).contains(month) else { return "" }
        return names[month - 1].capitalized
    }

    // MARK: Hero

    private func hero(_ summary: ListeningSummary) -> some View {
        let top = summary.topArtists.first
        let photo = top.flatMap { artwork(of: $0.item, in: summary) } ?? summary.topTracks.first?.item.artworkURL
        return VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
            Text(Self.label(period).uppercased())
                .font(MonoFont.eyebrow)
                .tracking(1)
                .foregroundStyle(Color.white.opacity(0.8))
            Text(summary.minutes.formatted(.number.locale(Locale(identifier: "fr_FR"))))
                .font(.system(size: 64 * Metrics.scale, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(summary.minutes > 1 ? "minutes d'écoute" : "minute d'écoute")
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(.white)
            Text(details(summary))
                .font(MonoFont.secondary)
                .foregroundStyle(Color.white.opacity(0.75))
                .padding(.top, 4)
            if let top {
                HStack(spacing: 10 * Metrics.scale) {
                    ArtworkView(url: artwork(of: top.item, in: summary), circle: true, placeholderSymbol: "person.fill")
                        .frame(width: 44 * Metrics.scale, height: 44 * Metrics.scale)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Artiste n° 1").font(MonoFont.caption).foregroundStyle(Color.white.opacity(0.7))
                        Text(top.item.name).font(MonoFont.body.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    }
                }
                .padding(.top, 14 * Metrics.scale)
            }
        }
        .padding(22 * Metrics.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.42, green: 0.16, blue: 0.62), Color(red: 0.86, green: 0.22, blue: 0.42)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let photo {
                    // Over a clear colour: a square photo as wide as the
                    // card ran past its top and bottom.
                    Color.clear
                        .overlay {
                            CachedImage(url: photo, size: 250, fade: 0.5) { Color.clear }
                                .blur(radius: 40, opaque: true)
                        }
                        .clipped()
                        .opacity(0.55)
                        .blendMode(.overlay)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            }
            // Clipping cuts what is drawn, not what is touched: the photo
            // took the taps meant for the periods above the card.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24 * Metrics.scale, style: .continuous))
        .padding(.horizontal, Metrics.pagePadding)
        .accessibilityElement(children: .combine)
    }

    private func details(_ summary: ListeningSummary) -> String {
        var parts: [String] = []
        if summary.plays > 0 { parts.append(summary.plays > 1 ? "\(summary.plays) écoutes" : "1 écoute") }
        let tracks = summary.topTracks.count
        if tracks > 0 { parts.append(tracks > 1 ? "\(tracks) titres" : "1 titre") }
        let artists = summary.topArtists.count
        if artists > 0 { parts.append(artists > 1 ? "\(artists) artistes" : "1 artiste") }
        if summary.days > 0 { parts.append(summary.days > 1 ? "\(summary.days) jours" : "1 jour") }
        return parts.joined(separator: " · ")
    }

    // MARK: Artists

    @ViewBuilder
    private func topArtists(_ summary: ListeningSummary) -> some View {
        let artists = Array(summary.topArtists.prefix(5))
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                SectionHeader("Top artistes").padding(.horizontal, Metrics.pagePadding)
                ForEach(Array(artists.enumerated()), id: \.offset) { i, ranked in
                    let row = HStack(spacing: 14 * Metrics.scale) {
                        Text("\(i + 1)")
                            .font(MonoFont.body.weight(.bold))
                            .monospacedDigit()
                            .monoMutedLinkForeground()
                            .frame(width: 22 * Metrics.scale)
                        ArtworkView(url: artwork(of: ranked.item, in: summary), circle: true, placeholderSymbol: "person.fill")
                            .frame(width: 52 * Metrics.scale, height: 52 * Metrics.scale)
                        // Dark on the white plate of a focused row (tvOS).
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ranked.item.name).monoLinkForeground(Mono.foreground).lineLimit(1)
                            Text(Self.minutes(ranked.seconds))
                                .font(MonoFont.secondary)
                                .monoMutedLinkForeground()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12 * Metrics.scale)
                    .padding(.vertical, 6 * Metrics.scale)
                    .contentShape(Rectangle())
                    if Self.isCatalog(ranked.item.id) {
                        NavigationLink(value: ArtistLink(id: ranked.item.id)) { row }
                            .buttonStyle(MonoRowButtonStyle())
                    } else {
                        row
                    }
                }
                .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
            }
        }
    }

    // MARK: Tracks

    @ViewBuilder
    private func topTracks(_ summary: ListeningSummary) -> some View {
        let ranked = Array(summary.topTracks.prefix(10))
        if !ranked.isEmpty {
            let tracks = summary.topTracks.prefix(50).map(\.item)
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                SectionHeader("Top titres").padding(.horizontal, Metrics.pagePadding)
                HStack(spacing: 10 * Metrics.scale) {
                    Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill").lineLimit(1) }
                        .buttonStyle(MonoPrimaryButtonStyle())
                    Button {
                        let name = "Récap · \(Self.label(period))"
                        LibraryStore.shared.update { $0.createPlaylist(named: name, tracks: Array(tracks.prefix(25))) }
                        ToastCenter.shared.show("Playlist « \(name) » créée", symbol: "checkmark")
                    } label: {
                        Label("Créer une playlist", systemImage: "text.badge.plus").lineLimit(1)
                    }
                    .monoSecondaryButtonStyle()
                }
                .monoActionRow()
                .padding(.horizontal, Metrics.pagePadding)
                VStack(spacing: 2 * Metrics.scale) {
                    ForEach(Array(ranked.enumerated()), id: \.offset) { i, item in
                        Button { player.play(tracks, startAt: i) } label: {
                            HStack(spacing: 14 * Metrics.scale) {
                                Text("\(i + 1)")
                                    .font(MonoFont.body.weight(.bold))
                                    .monospacedDigit()
                                    .monoMutedLinkForeground()
                                    .frame(width: 22 * Metrics.scale)
                                ArtworkView(url: item.item.artworkURL, cornerRadius: 6)
                                    .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.item.title).monoLinkForeground(Mono.foreground).lineLimit(1)
                                    Text(item.item.artistLine).font(MonoFont.secondary).monoMutedLinkForeground().lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Text(item.plays > 1 ? "\(item.plays) écoutes" : "1 écoute")
                                    .font(MonoFont.secondary)
                                    .monospacedDigit()
                                    .monoMutedLinkForeground()
                            }
                            .padding(.horizontal, 12 * Metrics.scale)
                            .padding(.vertical, 6 * Metrics.scale)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(MonoRowButtonStyle())
                        .contextMenu { TrackMenu(track: item.item) }
                    }
                }
                .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
            }
        }
    }

    // MARK: Genres

    /// The genres of the releases heard (as the taste profile learned them),
    /// by time heard.
    private func genreShares(_ summary: ListeningSummary) -> [(name: String, share: Double)] {
        let releaseGenres = TasteStore.shared.settings.releaseGenres
        var seconds: [String: TimeInterval] = [:]
        for ranked in summary.topTracks {
            guard let release = ranked.item.releaseId, let genre = releaseGenres[release], !genre.isEmpty else { continue }
            seconds[genre, default: 0] += max(ranked.seconds, ranked.item.duration * Double(ranked.plays))
        }
        let total = seconds.values.reduce(0, +)
        guard total > 0 else { return [] }
        return seconds.sorted { $0.value > $1.value }
            .compactMap { id, s in genreNames[id].map { ($0, s / total) } }
            .prefix(4).map { $0 }
    }

    @ViewBuilder
    private func genres(_ summary: ListeningSummary) -> some View {
        let shares = genreShares(summary)
        if !shares.isEmpty {
            VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
                SectionHeader("Genres")
                ForEach(shares, id: \.name) { genre in
                    VStack(alignment: .leading, spacing: 5 * Metrics.scale) {
                        HStack {
                            Text(genre.name).foregroundStyle(Mono.foreground)
                            Spacer()
                            Text("\(Int((genre.share * 100).rounded())) %")
                                .font(MonoFont.secondary)
                                .monospacedDigit()
                                .foregroundStyle(Mono.mutedForeground)
                        }
                        Bar(fraction: genre.share)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            // Below the last track, nothing to press: reachable on Apple TV.
            .monoReadableBlock()
            .padding(.horizontal, Metrics.pagePadding)
        }
    }

    // MARK: Months

    @ViewBuilder
    private func months(_ summary: ListeningSummary) -> some View {
        let months = summary.byMonth.suffix(12)
        if case .month = period {} else if months.count > 1 {
            let peak = months.map(\.seconds).max() ?? 1
            VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
                SectionHeader("Mois par mois")
                HStack(alignment: .bottom, spacing: 6 * Metrics.scale) {
                    ForEach(Array(months), id: \.month) { month in
                        let parsed = month.month.split(separator: "-").compactMap { Int($0) }
                        VStack(spacing: 6 * Metrics.scale) {
                            Capsule()
                                .fill(month.seconds == peak ? Mono.foreground : Color.white.opacity(0.3))
                                .frame(height: max(4, 120 * Metrics.scale * month.seconds / max(peak, 1)))
                            Text(parsed.count == 2 ? Self.monthName(parsed[1], short: true).prefix(3) : "")
                                .font(MonoFont.caption)
                                .foregroundStyle(Mono.mutedForeground)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(parsed.count == 2 ? "\(Self.monthName(parsed[1])) \(parsed[0])" : month.month)
                        .accessibilityValue(Self.minutes(month.seconds))
                    }
                }
                .frame(height: 150 * Metrics.scale, alignment: .bottom)
            }
            .monoReadableBlock()
            .padding(.horizontal, Metrics.pagePadding)
        }
    }

    // MARK: Time of day

    @ViewBuilder
    private func dayParts(_ summary: ListeningSummary) -> some View {
        if let favourite = summary.favouriteDayPart {
            let peak = ListeningSummary.DayPart.allCases.map { summary.seconds(in: $0) }.max() ?? 1
            VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
                VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                    SectionHeader("Moments d'écoute")
                    Text("Vous écoutez surtout \(favourite.rawValue.lowercased()).")
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.mutedForeground)
                }
                ForEach(ListeningSummary.DayPart.allCases, id: \.self) { part in
                    let seconds = summary.seconds(in: part)
                    HStack(spacing: 12 * Metrics.scale) {
                        Text(part.rawValue)
                            .foregroundStyle(Mono.foreground)
                            .frame(width: 110 * Metrics.scale, alignment: .leading)
                        // Under half a minute reads « 0 min »: no bar either.
                        Bar(fraction: seconds < 30 ? 0 : seconds / max(peak, 1), highlighted: part == favourite)
                        Text(Self.minutes(seconds))
                            .font(MonoFont.secondary)
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                            .frame(width: 70 * Metrics.scale, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .monoReadableBlock()
            .padding(.horizontal, Metrics.pagePadding)
        }
    }

    @ViewBuilder
    private var footnote: some View {
        if let since = store.stats.since {
            Text("Compté sur cet appareil depuis le \(since.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))). Avant, d'après l'historique de lecture.")
                .font(MonoFont.caption)
                .foregroundStyle(Mono.mutedForeground)
                .padding(.horizontal, Metrics.pagePadding)
        }
    }

    // MARK: Helpers

    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 60 { return "\(minutes / 60) h \(String(format: "%02d", minutes % 60))" }
        return "\(max(minutes, 0)) min"
    }

    private static func isCatalog(_ id: String) -> Bool { !id.isEmpty && !id.contains(":") }

    /// The artist's photo; for one the catalog does not know (a DJ set's), the
    /// cover of their track heard most.
    private func artwork(of artist: ArtistRef, in summary: ListeningSummary) -> URL? {
        photos[artist.id] ?? summary.topTracks.first { $0.item.artists.first?.name == artist.name }?.item.artworkURL
    }

    private func loadPhotos(_ summary: ListeningSummary) async {
        let missing = summary.topArtists.prefix(6).map(\.item.id).filter { Self.isCatalog($0) && photos[$0] == nil }
        let followed = LibraryStore.shared.library.followedArtists
        for id in missing {
            if let url = followed.first(where: { $0.item.id == id })?.item.avatarURL {
                photos[id] = url
            } else if let summary = try? await Catalog.shared.artistSummary(id: id), let url = summary.avatarURL {
                photos[id] = url
            }
        }
    }

    private func loadGenreNames() async {
        guard genreNames.isEmpty, let genres = try? await Catalog.shared.genres() else { return }
        genreNames = Dictionary(genres.map { ($0.id, $0.name) }) { a, _ in a }
    }
}

/// A horizontal share bar.
private struct Bar: View {
    let fraction: Double
    var highlighted = true

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(highlighted ? Mono.foreground : Color.white.opacity(0.45))
                    .frame(width: fraction <= 0 ? 0 : max(6, geo.size.width * min(fraction, 1)))
            }
        }
        .frame(height: 6 * Metrics.scale)
        .accessibilityHidden(true)
    }
}

/// The home page's way in: this month's minutes, once there are some.
struct RecapCard: View {
    @State private var store = StatsStore.shared

    var body: some View {
        let c = Calendar.current.dateComponents([.year, .month], from: Date())
        let summary = store.stats.summary(.month(year: c.year ?? 2026, month: c.month ?? 1))
        if summary.minutes >= 30 {
            NavigationLink(value: RecapRoute()) {
                HStack(spacing: 14 * Metrics.scale) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 22 * Metrics.scale, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52 * Metrics.scale, height: 52 * Metrics.scale)
                        .background {
                            RoundedRectangle(cornerRadius: 14 * Metrics.scale, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red: 0.42, green: 0.16, blue: 0.62), Color(red: 0.86, green: 0.22, blue: 0.42)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Votre récap de \(RecapView.monthName(c.month ?? 1).lowercased())")
                            .font(MonoFont.body.weight(.semibold))
                            .foregroundStyle(Mono.foreground)
                        // One line: with an artist, « d'écoute » goes, not their name.
                        Text(summary.topArtists.first.map { "\(RecapView.minutes(summary.seconds)) · surtout \($0.item.name)" }
                             ?? "\(RecapView.minutes(summary.seconds)) d'écoute")
                            .font(MonoFont.secondary)
                            .foregroundStyle(Mono.mutedForeground)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13 * Metrics.scale, weight: .semibold))
                        .foregroundStyle(Mono.mutedForeground)
                }
                .padding(14 * Metrics.scale)
                .glassPanel(cornerRadius: 18 * Metrics.scale)
                .modifier(FocusRing(cornerRadius: 18 * Metrics.scale))
                .contentShape(Rectangle())
            }
            .buttonStyle(MonoTileButtonStyle(focusScale: HomeMetrics.panelFocusScale))
            .padding(.horizontal, Metrics.pagePadding)
        }
    }
}
