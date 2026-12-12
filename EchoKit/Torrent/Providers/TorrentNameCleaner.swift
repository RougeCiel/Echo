import Foundation

/// Tidies the torrent names providers return before they are parsed and ranked.
///
/// apibay (and Knaben's copy of The Pirate Bay) send names HTML-escaped
/// ("Deux Fr&egrave;res", "R&amp;B"), which breaks title matching; Knaben also
/// cuts long names with " ...".
enum TorrentNameCleaner {
    static func clean(_ raw: String) -> String {
        var s = decodeHTMLEntities(raw)
        if s.hasSuffix(" ...") { s.removeLast(4) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeHTMLEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";"),
               let decoded = entity(String(s[s.index(after: i)..<semi])) {
                out += decoded
                i = s.index(after: semi)
            } else {
                out.append(s[i])
                i = s.index(after: i)
            }
        }
        return out.precomposedStringWithCanonicalMapping
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "hellip": "…", "laquo": "«", "raquo": "»", "middot": "·", "times": "×",
        "szlig": "ß", "aelig": "æ", "AElig": "Æ", "oelig": "œ", "OElig": "Œ",
        "oslash": "ø", "Oslash": "Ø", "eth": "ð", "ETH": "Ð", "thorn": "þ", "THORN": "Þ",
        "iexcl": "¡", "iquest": "¿", "deg": "°", "star": "☆",
    ]

    /// "egrave" → "è": a base letter plus a combining diacritic.
    private static let diacritics: [String: String] = [
        "grave": "\u{0300}", "acute": "\u{0301}", "circ": "\u{0302}", "tilde": "\u{0303}",
        "uml": "\u{0308}", "ring": "\u{030A}", "cedil": "\u{0327}", "caron": "\u{030C}",
    ]

    private static func entity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        if let s = named[name] { return s }
        guard let base = name.first, base.isLetter,
              let mark = diacritics[String(name.dropFirst())] else { return nil }
        return String(base) + mark
    }
}
