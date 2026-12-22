import Foundation

public enum CatalogError: Error, LocalizedError, Sendable {
    case http(Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .http(404): return "Introuvable dans le catalogue."
        case .http, .decoding: return "Le catalogue ne répond pas pour l'instant. Réessayez dans un moment."
        }
    }
}
