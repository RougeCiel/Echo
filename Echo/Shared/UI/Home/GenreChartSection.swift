import EchoKit
import SwiftUI

/// "Top par genre": the genres as pills (the listener's first, the
/// favourite one picked until another is), and the chosen genre's chart, its
/// banner and its numbered tracks. The chart opens in full on its genre page.
struct GenreChartSection: View {
    @Bindable var model: HomeModel

    private var genre: Genre? { model.selectedGenre }

    var body: some View {
        if !model.chartGenres.isEmpty {
            VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                SectionHeader(title: "Top par genre") {
                    if let genre {
                        NavigationLink(value: genre) {
                            Text("Tout afficher")
                                .font(MonoFont.secondary.weight(.semibold))
                        }
                        .monoInlineActionStyle()
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                #if os(tvOS)
                .focusSection()
                #endif
                pills
                if let genre {
                    banner(genre)
                        .padding(.horizontal, Metrics.pagePadding)
                    chart(genre)
                        .id(genre.id)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: genre?.id)
            // The picked genre, or the favourite one when the profile changes.
            .task(id: genre?.id) {
                if let genre { await model.loadChart(of: genre) }
            }
        }
    }

    private var pills: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: shelfIndicators) {
                HStack(spacing: 8 * Metrics.scale) {
                    ForEach(model.chartGenres) { g in
                        Button(g.name) { model.selectedGenreId = g.id }
                            .buttonStyle(MonoPillButtonStyle(selected: g.id == genre?.id))
                            .accessibilityAddTraits(g.id == genre?.id ? .isSelected : [])
                            .id(g.id)
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                .padding(.vertical, 6 * Metrics.scale)
            }
            .shelfScrollIndicators()
            #if os(tvOS)
            .scrollClipDisabled()
            // Up and down from the charts land on the pills, whichever column.
            .focusSection()
            #endif
            .onChange(of: genre?.id) { _, id in
                withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// « Top 20 »: beside the play discs « du jour » was cut, and in larger
    /// text the number with it. Apple TV has the room.
    private static func topTitle(_ count: Int) -> String {
        #if os(tvOS)
        return "Top \(count) du jour"
        #else
        return "Top \(count)"
        #endif
    }

    /// The genre's colour, its picture, its name and the play buttons.
    private func banner(_ genre: Genre) -> some View {
        let color = GenrePalette.color(for: genre)
        let tracks = model.charts[genre.id]?.tracks ?? []
        return HStack(spacing: 14 * Metrics.scale) {
            ArtworkView(url: genre.pictureURL, cornerRadius: 8 * Metrics.scale)
                .frame(width: 64 * Metrics.scale, height: 64 * Metrics.scale)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                Text(tracks.isEmpty ? "Classement du jour" : Self.topTitle(tracks.count))
                    .font(MonoFont.eyebrow)
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    #if !os(tvOS)
                    .minimumScaleFactor(0.7)
                    #endif
                Text(genre.name)
                    .font(MonoFont.sectionTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 8)
            #if !os(tvOS)
            if !tracks.isEmpty {
                PlayDiscButton(diameter: 40 * Metrics.scale, shuffled: true) { tracks }
                PlayDiscButton(diameter: 46 * Metrics.scale) { tracks }
            }
            #endif
        }
        .padding(14 * Metrics.scale)
        .background {
            RoundedRectangle(cornerRadius: 16 * Metrics.scale, style: .continuous)
                .fill(LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .leading, endPoint: .trailing))
                .background(RoundedRectangle(cornerRadius: 16 * Metrics.scale, style: .continuous).fill(Mono.card))
        }
        .animation(.easeInOut(duration: 0.3), value: genre.id)
    }

    @ViewBuilder
    private func chart(_ genre: Genre) -> some View {
        if let feed = model.charts[genre.id] {
            if feed.tracks.isEmpty {
                MonoMessage(symbol: "chart.bar", title: "Classement vide", message: "Rien pour ce genre aujourd'hui.")
            } else {
                RankedTrackColumns(tracks: feed.tracks)
            }
        } else if model.failedCharts.contains(genre.id) {
            VStack(spacing: 10 * Metrics.scale) {
                Text("Classement indisponible")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                Button("Réessayer") { Task { await model.loadChart(of: genre) } }
                    .monoSecondaryButtonStyle()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20 * Metrics.scale)
        } else {
            ChartSkeleton()
                .padding(.horizontal, Metrics.pagePadding)
        }
    }
}

/// Four grey rows while a chart loads.
private struct ChartSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12 * Metrics.scale) {
                    RoundedRectangle(cornerRadius: 3).fill(Mono.card).frame(width: 18 * Metrics.scale, height: 18 * Metrics.scale)
                    RoundedRectangle(cornerRadius: Mono.radiusSmall).fill(Mono.card)
                        .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
                    VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                        RoundedRectangle(cornerRadius: 3).fill(Mono.card).frame(width: 160 * Metrics.scale, height: 12 * Metrics.scale)
                        RoundedRectangle(cornerRadius: 3).fill(Mono.card).frame(width: 100 * Metrics.scale, height: 10 * Metrics.scale)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement()
        .accessibilityLabel("Chargement du classement")
    }
}
