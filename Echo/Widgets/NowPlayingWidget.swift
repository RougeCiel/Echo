import AppIntents
import EchoKit
import SwiftUI
import WidgetKit

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: NowPlayingSnapshot?
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: .now, snapshot: NowPlayingSnapshot(title: "Titre", artist: "Artiste", album: nil, isPlaying: false, artwork: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(NowPlayingEntry(date: .now, snapshot: NowPlayingSnapshot.load() ?? placeholder(in: context).snapshot))
    }

    /// The app reloads it on every change of track or of play state.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        completion(Timeline(entries: [NowPlayingEntry(date: .now, snapshot: NowPlayingSnapshot.load())], policy: .never))
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowPlayingEntry

    var body: some View {
        Group {
            if let s = entry.snapshot {
                switch family {
                case .systemSmall: small(s)
                case .accessoryRectangular: rectangular(s)
                default: medium(s)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.title2)
                    Text("Rien en lecture").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .containerBackground(for: .widget) {
            if let data = entry.snapshot?.artwork, let image = UIImage(data: data), family != .accessoryRectangular {
                Image(uiImage: image).resizable().scaledToFill().blur(radius: 30).overlay(Color.black.opacity(0.55))
            } else {
                Color.black
            }
        }
    }

    private func cover(_ s: NowPlayingSnapshot, size: CGFloat) -> some View {
        Group {
            if let data = s.artwork, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.gray.opacity(0.3).overlay(Image(systemName: "music.note").foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func titles(_ s: NowPlayingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.title).font(.headline).lineLimit(1)
            Text(s.artist).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .foregroundStyle(.white)
    }

    private func controls(_ s: NowPlayingSnapshot) -> some View {
        HStack(spacing: 18) {
            Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }
            Button(intent: TogglePlaybackIntent()) { Image(systemName: s.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
            Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private func small(_ s: NowPlayingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                cover(s, size: 56)
                Spacer()
                Button(intent: TogglePlaybackIntent()) {
                    Image(systemName: s.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }
            Spacer(minLength: 0)
            titles(s)
        }
    }

    private func medium(_ s: NowPlayingSnapshot) -> some View {
        HStack(spacing: 14) {
            cover(s, size: 110)
            VStack(alignment: .leading, spacing: 10) {
                titles(s)
                Spacer(minLength: 0)
                controls(s)
            }
            Spacer(minLength: 0)
        }
    }

    private func rectangular(_ s: NowPlayingSnapshot) -> some View {
        HStack {
            Image(systemName: s.isPlaying ? "waveform" : "pause.fill")
            VStack(alignment: .leading) {
                Text(s.title).font(.headline).lineLimit(1)
                Text(s.artist).lineLimit(1)
            }
        }
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NowPlayingSnapshot.widgetKind, provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("En cours de lecture")
        .description("Le titre en cours, avec lecture, pause et titre suivant.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
struct EchoWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        if #available(iOS 18.0, *) {
            PlayMixControl()
            PlayPauseControl()
        }
    }
}
