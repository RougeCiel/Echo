import Foundation

/// The electronic styles the catalog has no genre for: Deezer files techno,
/// schranz or hardstyle alike under « Electro ». Each is known by artists
/// who play it (catalog ids checked 2026-12-22): their tracks and their
/// radios make its mixes.
public struct SubStyle: Identifiable, Hashable, Sendable {
    /// Never a catalog id: "106.schranz".
    public let id: String
    public let name: String
    /// How intense it usually is, 0…1: the catalog's genre says too little.
    public let energy: Double
    public let artists: [ArtistRef]

    /// The catalog genre they all belong to (Electro).
    public static let parentId = "106"

    public static func of(_ id: String) -> SubStyle? { byId[id] }
    private static let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Styles of a family share their listeners: the calmer side of a hard
    /// techno listener's styles is hypnotic, dub or melodic techno, not
    /// acoustic pop.
    public enum Family: Sendable {
        case techno, trance, hard, house, dnb
    }

    public var family: Family {
        switch id.dropFirst(Self.parentId.count + 1) {
        case "hard-trance", "psytrance": return .trance
        case "hardstyle", "rawstyle", "hardcore": return .hard
        case "tech-house", "deep-house": return .house
        case "dnb": return .dnb
        default: return .techno
        }
    }

    /// The calm styles of a family, closest first; none for drum & bass,
    /// which has none listed.
    public static func calmSide(of family: Family) -> [SubStyle] {
        let ids: [String]
        switch family {
        case .techno: ids = ["hypnotic", "dub", "melodic", "minimal"]
        case .trance: ids = ["melodic", "hypnotic"]
        case .hard: ids = ["melodic"]
        case .house: ids = ["deep-house", "minimal"]
        case .dnb: ids = []
        }
        return ids.compactMap { of(parentId + "." + $0) }
    }

    private init(_ id: String, _ name: String, _ energy: Double, _ artists: [(String, String)]) {
        self.id = Self.parentId + "." + id
        self.name = name
        self.energy = energy
        self.artists = artists.map { ArtistRef(id: $0.0, name: $0.1) }
    }

    public static let all: [SubStyle] = [
        SubStyle("techno", "Techno", 0.78, [
            ("5384533", "Charlotte de Witte"), ("9757762", "Amelie Lens"), ("262460", "Adam Beyer"), ("1433784", "Enrico Sangiuliano"),
            ("173339", "Len Faki"), ("178264", "Ben Klock"), ("15415", "Marcel Dettmann"), ("176167", "Chris Liebing"),
            ("498301", "Richie Hawtin"), ("315923", "Nina Kraviz"),
        ]),
        SubStyle("hard-techno", "Hard techno", 0.92, [
            ("14105097", "Sara Landry"), ("10201844", "Nico Moreno"), ("4219770", "Trym"), ("11199104", "I Hate Models"),
            ("1649557", "Alignment"), ("69525642", "Charlie Sparks (UK)"), ("7727098", "Jacidorex"), ("4139900", "HOLY PRIEST"),
            ("1672623", "Reinier Zonneveld"), ("5593232", "Kobosil"), ("5584486", "999999999"), ("124492192", "Azyr"),
        ]),
        SubStyle("schranz", "Schranz", 0.95, [
            ("3561421", "Klangkuenstler"), ("179006", "O.B.I."), ("13376593", "Luciid"), ("186647907", "Kuko"),
            ("205907417", "Schrotthagen"), ("276473", "Sven Wittekind"), ("177661", "Robert Natus"), ("179007", "Arkus P."),
            ("16427", "DJ Rush"), ("92791802", "ECZODIA"),
        ]),
        SubStyle("raw", "Raw techno", 0.85, [
            ("518352", "Dax J"), ("14857325", "Chlär"), ("4638852", "Jon Hester"), ("10528459", "Rene Wise"),
            ("104016632", "Phil Berg"), ("14068", "Surgeon"), ("164826", "Exium"), ("297260", "Oscar Mulero"),
            ("7104985", "Tensal"), ("1672792", "Setaoc Mass"), ("2949621", "Karenn"),
        ]),
        SubStyle("hardgroove", "Hardgroove", 0.85, [
            ("468795", "Ben Sims"), ("107555762", "Alarico"), ("5401164", "Funk Assault"), ("6898929", "Lars Huismann"),
            ("16911", "Mark Broom"), ("88211972", "Gene Richards Jr"), ("5863629", "Stef Mendesidis"), ("14857325", "Chlär"),
            ("131288", "DJ Dextro"), ("11814", "The Advent"), ("182613", "Robert Hood"),
        ]),
        SubStyle("acid", "Acid techno", 0.86, [
            ("130439", "REGAL"), ("10242138", "T78"), ("14407359", "Marie Vaunt"), ("7697432", "Boston 168"),
            ("5584486", "999999999"), ("15102", "Emmanuel Top"), ("518352", "Dax J"), ("10152", "Hardfloor"),
            ("98165022", "Acid Asian"), ("87380", "Woody Mcbride"),
        ]),
        SubStyle("industrial", "Techno industrielle", 0.88, [
            ("5479055", "Ansome"), ("479589", "Perc"), ("4022396", "Ancient Methods"), ("1064916", "Blawan"),
            ("4574271", "Paula Temple"), ("135086", "Rebekah"), ("7091657", "Snts"), ("8650404", "Phase Fatale"),
            ("258913", "Lakker"), ("11199104", "I Hate Models"), ("1632407", "Regis"), ("1397454", "Vatican Shadow"),
        ]),
        SubStyle("melodic", "Techno mélodique", 0.62, [
            ("4902820", "Tale Of Us"), ("1014142", "Anyma"), ("8911470", "Artbat"), ("7249232", "Mathame"),
            ("145050", "Argy"), ("5636490", "Kevin de Vries"), ("52690062", "Massano"), ("15417", "Stephan Bodzin"),
            ("5467306", "Agents Of Time"), ("9466676", "Innellea"), ("5029358", "Mind Against"), ("14970409", "Colyn"),
        ]),
        SubStyle("hypnotic", "Techno hypnotique", 0.50, [
            ("189717", "Donato Dozzy"), ("1264751", "Wata Igarashi"), ("8169420", "Luigi Tozzi"), ("278800", "Edit Select"),
            ("533407", "Claudio PRC"), ("13542185", "Primal Code"), ("1692198", "Voices from The Lake"), ("4908984", "Polar Inertia"),
            ("518530", "Deepbass"),
        ]),
        SubStyle("minimal", "Minimale", 0.55, [
            ("133863", "Boris Brejcha"), ("13763", "Ricardo Villalobos"), ("91433", "Magda"), ("13292", "Marc Houle"),
            ("16948", "Robag Wruhme"), ("162013", "Dubfire"), ("9438048", "Ann Clue"), ("179981", "Stimming"),
            ("187556", "Pan-Pot"), ("507812", "Gaiser"),
        ]),
        SubStyle("dub", "Dub techno", 0.32, [
            ("180051", "Basic Channel"), ("546600", "DeepChord"), ("275773", "Rhythm & Sound"), ("995225", "Yagya"),
            ("13116", "Monolake"), ("1334409", "Claro Intelecto"), ("130228", "Maurizio"), ("11108", "Fluxion"),
            ("60535", "Porter Ricks"), ("1030785", "Upwellings"),
        ]),
        SubStyle("detroit", "Detroit techno", 0.66, [
            ("8290", "Jeff Mills"), ("394099", "Derrick May"), ("210806", "Juan Atkins"), ("15771", "Kevin Saunderson"),
            ("1246614", "Underground Resistance"), ("182613", "Robert Hood"), ("9812", "Carl Craig"), ("1321092", "Drexciya"),
            ("797489", "Kenny Larkin"), ("1183050", "Model 500"), ("10233", "Octave One"),
        ]),
        SubStyle("hard-trance", "Hard trance", 0.90, [
            ("176145177", "KI/KI"), ("3926781", "Marlon Hoffstadt"), ("60518932", "Funk Tribu"), ("138933832", "DJ Heartstring"),
            ("164263457", "mischluft"), ("189425", "Scot Project"), ("152057", "Yoji Biomehanika"), ("248377812", "Kichta"),
            ("97231092", "Vieze Asbak"),
        ]),
        SubStyle("psytrance", "Psytrance", 0.84, [
            ("5355950", "Vini Vici"), ("461402", "Astrix"), ("1956", "Infected Mushroom"), ("280057", "Ace Ventura"),
            ("148492", "Mandragora"), ("5576719", "Indira Paganotto"), ("1208923", "Blastoyz"), ("115588", "Liquid Soul"),
            ("95527", "Neelix"), ("289270", "Captain Hook"),
        ]),
        SubStyle("hardstyle", "Hardstyle", 0.92, [
            ("194172", "Headhunterz"), ("535396", "Brennan Heart"), ("271938", "Wildstylez"), ("199130", "Coone"),
            ("271920", "D-block & S-te-fan"), ("5555104", "Sub Zero Project"), ("191736", "Da Tweekaz"), ("204234", "Noisecontrollers"),
            ("58434", "Zatox"), ("12481010", "KELTEK"), ("535490", "Ran-D"),
        ]),
        SubStyle("rawstyle", "Rawstyle", 0.95, [
            ("2863651", "Warface"), ("2785481", "Radical Redemption"), ("14116695", "Rejecta"), ("1457778", "Act of Rage"),
            ("6798579", "Rebelión"), ("4345973", "D-Sturb"), ("1419686", "Adaro"), ("196307767", "Dual Damage"),
            ("1419685", "Gunz For Hire"), ("56154", "E-force"), ("12887411", "Riot Shift"), ("2274231", "Killshot"),
        ]),
        SubStyle("hardcore", "Hardcore", 0.97, [
            ("15746", "Angerfist"), ("2471181", "Miss K8"), ("58372", "Neophyte"), ("158943", "DJ MAD DOG"),
            ("158927", "Evil Activities"), ("804443", "Sefa"), ("4244987", "Dr. Peacock"), ("179702", "Nosferatu"),
            ("4084122", "Partyraiser"), ("1021760", "Rotterdam Terror Corps"), ("433230", "Tha Playah"),
        ]),
        SubStyle("tech-house", "Tech house", 0.72, [
            ("56125", "Fisher"), ("11799", "Chris Lake"), ("8330028", "Solardo"), ("6223838", "PAWSA"),
            ("7153996", "Cloonee"), ("177930417", "Mau P"), ("12170972", "John Summit"), ("5767953", "Michael Bibi"),
            ("5286540", "Patrick Topping"), ("11543733", "Biscits"), ("9777", "Green Velvet"), ("1420818", "Hot Since 82"),
        ]),
        SubStyle("deep-house", "Deep house", 0.45, [
            ("10234", "Moodymann"), ("74753", "Larry Heard"), ("11389", "Kerri Chandler"), ("5961", "Theo Parrish"),
            ("314870", "Black Coffee"), ("864626", "Maya Jane Coles"), ("515476", "Dixon"), ("263457", "Motor City Drum Ensemble"),
            ("1018038", "Nora En Pure"), ("5008711", "Lane 8"),
        ]),
        SubStyle("dnb", "Drum & bass", 0.82, [
            ("11214", "Sub Focus"), ("372781", "Netsky"), ("15617", "Chase & Status"), ("1562", "High Contrast"),
            ("281", "Pendulum"), ("398771", "Andy C"), ("6455", "Noisia"), ("1396170", "Hybrid Minds"),
            ("1052497", "Wilkinson"), ("275668", "Camo & Krooked"), ("3618", "Roni Size"), ("5523", "Goldie"),
        ]),
    ]
}

/// The sub-styles artists play, as far as the lists tell: an artist they
/// name, by catalog id or, for one of another source (SoundCloud, YouTube) or
/// another page of the catalog, by name; else, with similar artists known
/// (the home page's), the styles most of an artist's similar ones play, or
/// those of the artist they are similar to. Less sure the further it goes.
public struct StyleIndex: Sendable {
    /// Styles by id, each with its part (summing to 1), and how sure they are.
    public struct Styles: Equatable, Sendable {
        public var parts: [String: Double]
        public var trust: Double

        /// How intense the artist's tracks are, from their styles.
        public var energy: Double {
            let known = parts.compactMap { id, part in SubStyle.of(id).map { ($0.energy, part) } }
            let weight = known.reduce(0) { $0 + $1.1 }
            return weight > 0 ? known.reduce(0) { $0 + $1.0 * $1.1 } / weight : 0.5
        }
    }

    /// Two listed similar artists at least, to place one the lists do not.
    static let minimumVotes = 2
    static let nameTrust = 0.8
    static let similarTrust = 0.6
    static let aroundTrust = 0.5

    private var byId: [String: Styles]
    private var byName: [String: Styles]

    /// `related`: similar artists by artist id; `names`: names of those ids,
    /// so that another source's copy of a placed artist is placed too.
    public init(related: [String: [ArtistSummary]] = [:], names: [String: String] = [:]) {
        byId = Self.listed
        byName = Self.listedNames
        guard !related.isEmpty else { return }
        func normalized(_ votes: [String: Double]) -> [String: Double] {
            let total = votes.values.reduce(0, +)
            return votes.mapValues { $0 / total }
        }
        // An artist most of whose similar artists are listed plays their styles.
        for (id, list) in related.sorted(by: { $0.key < $1.key }) where byId[id] == nil {
            var votes: [String: Double] = [:]
            var count = 0
            for a in list { if let s = Self.listed[a.id] { count += 1; for (k, v) in s.parts { votes[k, default: 0] += v } } }
            guard count >= Self.minimumVotes else { continue }
            byId[id] = Styles(parts: normalized(votes), trust: Self.similarTrust)
        }
        // Who is similar to a placed artist plays about the same.
        var around: [String: [String: Double]] = [:]
        var aroundNames: [String: String] = [:]
        for (id, list) in related.sorted(by: { $0.key < $1.key }) {
            guard let s = byId[id] else { continue }
            for a in list where byId[a.id] == nil && !a.id.isEmpty {
                for (k, v) in s.parts { around[a.id, default: [:]][k, default: 0] += v * s.trust }
                aroundNames[a.id] = a.name
            }
        }
        for (id, votes) in around { byId[id] = Styles(parts: normalized(votes), trust: Self.aroundTrust) }
        for (id, name) in names.merging(aroundNames, uniquingKeysWith: { a, _ in a }).sorted(by: { $0.key < $1.key }) {
            guard let s = byId[id], Self.listed[id] == nil else { continue }
            let key = TextNormalizer.normalize(name)
            if !key.isEmpty, byName[key] == nil { byName[key] = s }
        }
    }

    /// nil: nothing tells.
    public func styles(of artist: ArtistRef) -> Styles? {
        if !artist.id.isEmpty, !artist.id.contains(":"), let s = byId[artist.id] { return s }
        for name in Self.names(artist.name) {
            if var s = byName[name] {
                s.trust *= Self.nameTrust
                return s
            }
        }
        return nil
    }

    /// The whole name, then each artist of « A, B & C ».
    static func names(_ name: String) -> [String] {
        var out = [TextNormalizer.normalize(name)]
        var parts = [name]
        for separator in [",", " & ", " x ", " X ", " feat. ", " feat ", " ft. ", " vs ", " vs. ", " + ", " / "] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        if parts.count > 1 { out += parts.map(TextNormalizer.normalize) }
        return out.filter { !$0.isEmpty }
    }

    private static let listed: [String: Styles] = {
        var parts: [String: [String: Double]] = [:]
        for style in SubStyle.all { for a in style.artists { parts[a.id, default: [:]][style.id] = 1 } }
        return parts.mapValues { p in Styles(parts: p.mapValues { $0 / Double(p.count) }, trust: 1) }
    }()

    private static let listedNames: [String: Styles] = {
        var out: [String: Styles] = [:]
        for style in SubStyle.all {
            for a in style.artists { out[TextNormalizer.normalize(a.name)] = listed[a.id] }
        }
        return out
    }()
}
