import Foundation

/// The one network seam of MonochromeKit, so tests run offline on fixtures.
public protocol HTTPTransport: Sendable {
    /// Returns the body and the HTTP status.
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int)
    /// POSTs `body`; returns the response body and the HTTP status.
    func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int)
}

extension HTTPTransport {
    /// Transports that only replay GETs (test fixtures) refuse POSTs.
    public func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        throw URLError(.unsupportedURL)
    }
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 15) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.httpAdditionalHeaders = ["User-Agent": "Monochrome-Apple/0.1"]
        session = URLSession(configuration: config)
    }

    public func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await send(request)
    }

    public func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
