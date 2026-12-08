import Foundation

/// An artist's releases filtered, sorted and split into sections: by year
/// for date orders, by first letter for the title order.
public enum Discography {
    public enum Filter: String, CaseIterable, Identifiable, Sendable {
        case all = "Tout", albums = "Albums", singles = "Singles et EP", compilations = "Compilations"
        public var id: Self { self }

        public func includes(_ kind: Release.Kind) -> Bool {
            switch self {
            case .all: return true
            case .albums: return kind == .album || kind == .other
            case .singles: return kind == .single || kind == .ep
            case .compilations: return kind == .compilation
            }
        }
    }

    public enum Sort: String, CaseIterable, Identifiable, Sendable {
        case newest = "Plus récentes", oldest = "Plus anciennes", title = "Titre"
        public var id: Self { self }
    }

    public struct Section: Identifiable, Sendable, Equatable {
        public var title: String
        public var releases: [Release]
        public var id: String { title }
    }

    /// Filters a filter would leave empty are not worth offering.
    public static func availableFilters(_ releases: [Release]) -> [Filter] {
        let kinds = Set(releases.map(\.kind))
        let specific = Filter.allCases.filter { f in f != .all && kinds.contains(where: f.includes) }
        return specific.count > 1 ? [.all] + specific : [.all]
    }

    public static func sections(_ releases: [Release], filter: Filter = .all, sort: Sort = .newest) -> [Section] {
        let kept = releases.filter { filter.includes($0.kind) }
        switch sort {
        case .newest, .oldest:
            let newest = sort == .newest
            // Undated releases last either way, by title.
            let sorted = kept.sorted { a, b in
                switch (a.releaseDate, b.releaseDate) {
                case let (x?, y?) where x != y: return newest ? x > y : x < y
                case (nil, _?): return false
                case (_?, nil): return true
                default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
                }
            }
            return group(sorted) { $0.year.map(String.init) ?? "Date inconnue" }
        case .title:
            let sorted = kept.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return group(sorted) { initial(of: $0.title) }
        }
    }

    /// « A »… « Z », « # » for digits and symbols; accents folded.
    static func initial(of title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr"))
        guard let c = folded.unicodeScalars.first(where: { !CharacterSet.whitespaces.contains($0) }),
              CharacterSet.letters.contains(c) else { return "#" }
        return String(Character(c)).uppercased()
    }

    /// Consecutive releases with the same key share a section.
    private static func group(_ releases: [Release], key: (Release) -> String) -> [Section] {
        var out: [Section] = []
        for r in releases {
            let k = key(r)
            if out.last?.title == k { out[out.count - 1].releases.append(r) } else { out.append(Section(title: k, releases: [r])) }
        }
        return out
    }
}
