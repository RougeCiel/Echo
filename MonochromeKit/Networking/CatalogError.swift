import Foundation

public enum CatalogError: Error, LocalizedError, Sendable {
    case http(Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code): return "Le catalogue a répondu \(code)."
        case .decoding(let what): return "Réponse du catalogue illisible (\(what))."
        }
    }
}
