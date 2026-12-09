import XCTest
@testable import MonochromeKit

/// Replays fixtures by URL path; fails any request it does not know (offline).
struct FixtureTransport: HTTPTransport {
    let routes: [String: String] // path prefix → fixture file
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard let file = routes.first(where: { url.path.hasPrefix($0.key) })?.value else { return (Data(), 404) }
        return (try Fixture.data(file), 200)
    }
}

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let bundle = Bundle(for: FixtureAnchor.self)
        let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            ?? bundle.url(forResource: name, withExtension: nil)
        return try Data(contentsOf: XCTUnwrap(url, "fixture \(name)"))
    }
}

/// A class of this bundle, to find its fixtures.
final class FixtureAnchor {}
