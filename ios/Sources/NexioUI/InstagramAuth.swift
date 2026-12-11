import Foundation
import Security
import NexioDomain

/// A sign-in attempt that was started here. The random `state` ties the answer to this attempt, so a code that arrives
/// from anywhere else is refused.
struct InstagramAuthRequest: Equatable {
    let url: URL
    let state: String
    let createdAt: Date
}

enum InstagramAuth {
    /// Basic profile, publishing, and insights, the minimum this app uses.
    static let scopes = ["instagram_business_basic", "instagram_business_content_publish", "instagram_business_manage_insights"]
    /// A code is single-use and short-lived on Meta's side; the attempt stops being valid after ten minutes here.
    static let lifetime: TimeInterval = 600
    /// The address the redirect page opens on iOS (`nexio-instagram://oauth?...`). The sign-in session catches it by this scheme.
    static let callbackScheme = "nexio-instagram"

    enum Outcome: Equatable {
        case code(String)
        case denied(String?)
        /// The answer did not come from an attempt started here, or the attempt is too old.
        case rejected
    }

    /// Builds the authorization address. Meta only accepts an https redirect address registered in the app.
    /// With a `configId` the owner signs in through Facebook Login for Business (the "Unified login" use case in Meta's dashboard).
    static func start(appId: String, redirectUri: String, configId: String = "", now: Date = Date()) -> InstagramAuthRequest? {
        let id = appId.trimmingCharacters(in: .whitespaces), redirect = redirectUri.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, redirect.lowercased().hasPrefix("https://"), URL(string: redirect) != nil else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let state = Hashing.hex(bytes)
        let config = configId.trimmingCharacters(in: .whitespaces)
        var c = URLComponents(string: config.isEmpty ? "https://www.instagram.com/oauth/authorize" : "https://www.facebook.com/v27.0/dialog/oauth")!
        c.queryItems = [URLQueryItem(name: "client_id", value: id), URLQueryItem(name: "redirect_uri", value: redirect),
                        URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "state", value: state)]
        // The permissions come from the configuration, so no scope is sent with it.
        if config.isEmpty { c.queryItems?.append(URLQueryItem(name: "scope", value: scopes.joined(separator: ","))) }
        else { c.queryItems?.append(contentsOf: [URLQueryItem(name: "config_id", value: config), URLQueryItem(name: "override_default_response_type", value: "true")]) }
        guard let url = c.url else { return nil }
        return InstagramAuthRequest(url: url, state: state, createdAt: now)
    }

    /// Reads the address Meta redirected to (or just its query part). Checks the state and the age before trusting anything in it.
    static func parse(_ text: String, expecting request: InstagramAuthRequest, now: Date = Date()) -> Outcome {
        guard now.timeIntervalSince(request.createdAt) <= lifetime else { return .rejected }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = trimmed.contains("?") ? String(trimmed[trimmed.index(after: trimmed.firstIndex(of: "?")!)...]) : trimmed
        // Parsed by hand: `URLComponents.percentEncodedQuery` traps on a space or any other illegal character,
        // and this text is whatever the owner pasted.
        var items: [String: String] = [:]
        for pair in (query.components(separatedBy: "#").first ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first.flatMap({ String($0).removingPercentEncoding }), !key.isEmpty, items[key] == nil else { continue }
            items[key] = (parts.count > 1 ? String(parts[1]) : "").removingPercentEncoding ?? ""
        }
        guard items["state"] == request.state else { return .rejected }
        if let error = items["error"], !error.isEmpty { return .denied(items["error_description"]?.replacingOccurrences(of: "+", with: " ")) }
        guard var code = items["code"], !code.isEmpty else { return .rejected }
        if code.hasSuffix("#_") { code.removeLast(2) }
        return .code(code)
    }
}

extension SettingKeys {
    static let metaRedirect = "meta_redirect_uri"
    static let metaConfigId = "meta_config_id"
}
