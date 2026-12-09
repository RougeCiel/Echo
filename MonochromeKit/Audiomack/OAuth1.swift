import CryptoKit
import Foundation

/// OAuth 1.0a request signing (RFC 5849), HMAC-SHA1: the `Authorization`
/// header for a request whose query and form parameters are given apart.
public enum OAuth1 {
    public struct Consumer: Sendable, Equatable {
        public let key: String
        public let secret: String
        public init(key: String, secret: String) {
            self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            self.secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        public var isComplete: Bool { !key.isEmpty && !secret.isEmpty }
    }

    /// RFC 3986 unreserved characters only.
    static func encode(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// `url` without its query; `parameters`: its query and form parameters.
    public static func authorization(method: String, url: URL, parameters: [(String, String)], consumer: Consumer,
                                     token: (key: String, secret: String)? = nil,
                                     nonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                                     timestamp: Int = Int(Date().timeIntervalSince1970), includeVersion: Bool = true) -> String {
        var oauth: [(String, String)] = [
            ("oauth_consumer_key", consumer.key),
            ("oauth_nonce", nonce),
            ("oauth_signature_method", "HMAC-SHA1"),
            ("oauth_timestamp", String(timestamp)),
        ]
        // Optional in RFC 5849.
        if includeVersion { oauth.append(("oauth_version", "1.0")) }
        if let token { oauth.append(("oauth_token", token.key)) }
        let encoded: [(key: String, value: String)] = (parameters + oauth).map { (encode($0.0), encode($0.1)) }
        let sorted = encoded.sorted { a, b in a.key == b.key ? a.value < b.value : a.key < b.key }
        let normalized = sorted.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.query = nil
        components.fragment = nil
        let base = [method.uppercased(), encode(components.string ?? url.absoluteString), encode(normalized)].joined(separator: "&")
        let key = encode(consumer.secret) + "&" + encode(token?.secret ?? "")
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(base.utf8), using: SymmetricKey(data: Data(key.utf8)))
        oauth.append(("oauth_signature", Data(mac).base64EncodedString()))
        return "OAuth " + oauth.map { "\(encode($0.0))=\"\(encode($0.1))\"" }.joined(separator: ", ")
    }
}
