import Foundation
import NexioDomain

/// Instagram API with Instagram Login (official Instagram Platform). The token travels in the
/// Authorization header, so it cannot end up in URL logs.
public struct GraphInstagramApi: InstagramApi {
    private let session: URLSession
    private let graph: String
    private let oauth: String
    private let version: String
    private static let authError = 190
    private let facebookGraph = "https://graph.facebook.com"

    /// Tokens from Facebook Login for Business start with "EA" (EAA, EAAG, EAG...) and are used on graph.facebook.com against the Instagram
    /// account linked to a Facebook Page; Instagram Login tokens ("IG...") stay on graph.instagram.com.
    private func isFacebookToken(_ token: String) -> Bool { token.hasPrefix("EA") }
    private func host(for token: String) -> String { isFacebookToken(token) ? facebookGraph : graph }
    /// graph.facebook.com reads the header as "OAuth <token>"; graph.instagram.com takes "Bearer <token>".
    private func authorization(for token: String) -> String { isFacebookToken(token) ? "OAuth \(token)" : "Bearer \(token)" }

    public init(session: URLSession = SharedHttp.session, graph: String = "https://graph.instagram.com",
                oauth: String = "https://api.instagram.com", version: String = "v27.0") {
        self.session = session; self.graph = graph; self.oauth = oauth; self.version = version
    }

    private func send(_ request: URLRequest) async throws -> JSON {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch let e as URLError { throw InstagramException(Msg.igNoClearAnswer(String(e.code.rawValue)), delivered: false) }
        let http = response as? HTTPURLResponse
        let body = (try? JSONSerialization.jsonObject(with: data)) as? JSON
        if let http, (200..<300).contains(http.statusCode), let body { return body }
        throw failure(http?.statusCode ?? 0, body)
    }

    private func failure(_ http: Int, _ body: JSON?) -> InstagramException {
        let error = body?.obj("error")
        let code = error?.string("code").flatMap { Int($0) }
        let message = error?.string("error_user_msg") ?? error?.string("message") ?? Msg.igHttp(http)
        // A 5xx or a 408 (request timeout) proves nothing about whether the operation went through.
        return InstagramException(String(message.prefix(300)), delivered: (400...499).contains(http) && http != 408,
                                  authFailure: code == Self.authError || http == 401, code: code)
    }

    private func get(_ token: String, _ path: String, _ params: [(String, String)] = []) -> URLRequest {
        var c = URLComponents(string: "\(host(for: token))/\(version)/\(path)")!
        if !params.isEmpty { c.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var r = URLRequest(url: c.url!)
        r.setValue(authorization(for: token), forHTTPHeaderField: "Authorization")
        return r
    }

    private func form(_ params: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(params.map { "\($0.0.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&").utf8)
    }

    private func post(_ token: String?, _ url: String, _ params: [(String, String)]) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.httpBody = form(params)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let token { r.setValue(authorization(for: token), forHTTPHeaderField: "Authorization") }
        return r
    }

    private func postGraph(_ token: String, _ path: String, _ params: [(String, String)]) -> URLRequest { post(token, "\(host(for: token))/\(version)/\(path)", params) }

    public func profile(token: String) async throws -> IgProfile {
        if isFacebookToken(token) {
            // An Instagram account reaches a Page either directly (instagram_business_account) or through Business Manager (connected_instagram_account).
            let pages = try await send(get(token, "me/accounts", [("fields", "name,instagram_business_account{id,username},connected_instagram_account{id,username}"), ("limit", "50")]))
            guard let account = pages.array("data").compactMap({ $0.obj("instagram_business_account") ?? $0.obj("connected_instagram_account") }).first, let id = account.string("id") else {
                throw InstagramException(localized("No Instagram Business account is linked to a Facebook Page you manage.",
                                                   "К вашим страницам Facebook не привязан бизнес-аккаунт Instagram.",
                                                   uz: "Siz boshqaradigan Facebook sahifalariga Instagram Business akkaunt ulanmagan.") + " (\(pages.array("data").count) Page)", delivered: false)
            }
            return IgProfile(id: id, username: account.string("username") ?? "", accountType: "BUSINESS")
        }
        let me = try await send(get(token, "me", [("fields", "user_id,username,account_type")]))
        return IgProfile(id: me.string("user_id") ?? me.string("id") ?? "", username: me.string("username") ?? "", accountType: me.string("account_type") ?? "")
    }

    public func createContainer(token: String, igUserId: String, kind: ContainerKind, mediaUrl: String, caption: String) async throws -> String {
        let params: [(String, String)]
        switch kind {
        case .image: params = [("image_url", mediaUrl), ("caption", caption)]
        case .reel: params = [("media_type", "REELS"), ("video_url", mediaUrl), ("caption", caption)]
        case .storyImage: params = [("media_type", "STORIES"), ("image_url", mediaUrl)]
        case .storyVideo: params = [("media_type", "STORIES"), ("video_url", mediaUrl)]
        }
        guard let id = try await send(postGraph(token, "\(igUserId)/media", params)).string("id") else { throw InstagramException(Msg.igNoContainer(), delivered: true) }
        return id
    }

    public func createResumableContainer(token: String, igUserId: String, kind: ContainerKind, caption: String) async throws -> ResumableContainer {
        let params: [(String, String)]
        switch kind {
        case .reel: params = [("media_type", "REELS"), ("upload_type", "resumable"), ("caption", caption)]
        case .storyVideo: params = [("media_type", "STORIES"), ("upload_type", "resumable")]
        case .image, .storyImage: throw InstagramException(Msg.igSetupHosting(), delivered: false)
        }
        let body = try await send(postGraph(token, "\(igUserId)/media", params))
        guard let id = body.string("id") else { throw InstagramException(Msg.igNoContainer(), delivered: true) }
        return ResumableContainer(id: id, uploadUri: body.string("uri"))
    }

    /// The token is sent only to a facebook.com address, whatever the answer of the first call said.
    static func trustedUploadURL(_ uri: String?, container: String, version: String) -> URL? {
        let fallback = "https://rupload.facebook.com/ig-api-upload/\(version)/\(container)"
        guard let url = URL(string: uri ?? fallback), url.scheme == "https", let host = url.host, host == "facebook.com" || host.hasSuffix(".facebook.com") else { return nil }
        return url
    }

    public func uploadResumable(token: String, container: ResumableContainer, fileURL: URL) async throws {
        guard let url = Self.trustedUploadURL(container.uploadUri, container: container.id, version: version) else {
            throw InstagramException(Msg.igHttp(0), delivered: false)
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        guard size > 0 else { throw InstagramException(Msg.mediaFileMissing(), delivered: false) }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        // The upload server takes the token as "OAuth", for both kinds of token.
        r.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("0", forHTTPHeaderField: "offset")
        r.setValue(String(size), forHTTPHeaderField: "file_size")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.upload(for: r, fromFile: fileURL) }
        catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch let e as URLError { throw InstagramException(Msg.igNoClearAnswer(String(e.code.rawValue)), delivered: false) }
        let http = response as? HTTPURLResponse
        let body = (try? JSONSerialization.jsonObject(with: data)) as? JSON
        guard let http, (200..<300).contains(http.statusCode) else { throw failure(http?.statusCode ?? 0, body) }
    }

    public func createCarouselItem(token: String, igUserId: String, imageUrl: String) async throws -> String {
        guard let id = try await send(postGraph(token, "\(igUserId)/media", [("image_url", imageUrl), ("is_carousel_item", "true")])).string("id") else {
            throw InstagramException(Msg.igNoContainer(), delivered: true)
        }
        return id
    }

    public func createCarousel(token: String, igUserId: String, childIds: [String], caption: String) async throws -> String {
        guard let id = try await send(postGraph(token, "\(igUserId)/media", [("media_type", "CAROUSEL"), ("children", childIds.joined(separator: ",")), ("caption", caption)])).string("id") else {
            throw InstagramException(Msg.igNoContainer(), delivered: true)
        }
        return id
    }

    public func containerState(token: String, containerId: String) async throws -> ContainerState {
        let body = try await send(get(token, containerId, [("fields", "status_code,status")]))
        let status: ContainerStatus
        switch body.string("status_code") {
        case "IN_PROGRESS": status = .inProgress
        case "FINISHED": status = .finished
        case "PUBLISHED": status = .published
        case "ERROR": status = .error
        case "EXPIRED": status = .expired
        default: status = .unknown
        }
        return ContainerState(status, message: body.string("status"))
    }

    public func publish(token: String, igUserId: String, containerId: String) async throws -> String {
        guard let id = try await send(postGraph(token, "\(igUserId)/media_publish", [("creation_id", containerId)])).string("id") else {
            throw InstagramException(Msg.igNoMediaId(), delivered: false)
        }
        return id
    }

    public func permalink(token: String, mediaId: String) async throws -> String? {
        try await send(get(token, mediaId, [("fields", "permalink")])).string("permalink")
    }

    public func recentMedia(token: String, igUserId: String) async throws -> [IgMedia] {
        try await send(get(token, "\(igUserId)/media", [("fields", "id,caption,permalink"), ("limit", "25")])).array("data")
            .map { IgMedia(id: $0.string("id") ?? "", caption: $0.string("caption") ?? "", permalink: $0.string("permalink")) }
    }

    public func insights(token: String, mediaId: String) async throws -> [String: Double] {
        let body = try await send(get(token, "\(mediaId)/insights", [("metric", "reach,likes,comments,saved,shares,views")]))
        var out: [String: Double] = [:]
        for row in body.array("data") {
            guard let name = row.string("name"), let first = row.array("values").first, let v = first.string("value").flatMap(Double.init) else { continue }
            out[name] = v
        }
        return out
    }

    public func refreshToken(token: String) async throws -> IgToken {
        // A Facebook user token cannot be refreshed from the token alone; an empty answer leaves it as it is until it expires.
        if isFacebookToken(token) { return IgToken(accessToken: "", expiresInSeconds: nil) }
        // The refresh endpoint has no API version in its path.
        var c = URLComponents(string: "\(graph)/refresh_access_token")!
        c.queryItems = [URLQueryItem(name: "grant_type", value: "ig_refresh_token")]
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let body = try await send(r)
        return IgToken(accessToken: body.string("access_token") ?? "", expiresInSeconds: body.int64("expires_in"))
    }

    public func exchangeCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken {
        let cleaned = code.hasSuffix("#_") ? String(code.dropLast(2)) : code
        let short = try await send(post(nil, "\(oauth)/oauth/access_token", [
            ("client_id", appId), ("client_secret", appSecret), ("grant_type", "authorization_code"), ("redirect_uri", redirectUri), ("code", cleaned),
        ]))
        // Meta now wraps the answer as {"data":[{access_token,user_id,permissions}]}; the older flat shape is still accepted.
        let first = short.array("data").first ?? short
        guard let shortToken = first.string("access_token") else { throw InstagramException(Msg.igNoToken(), delivered: true) }
        var c = URLComponents(string: "\(graph)/access_token")!
        c.queryItems = [URLQueryItem(name: "grant_type", value: "ig_exchange_token"), URLQueryItem(name: "client_secret", value: appSecret)]
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(shortToken)", forHTTPHeaderField: "Authorization")
        let long = try await send(r)
        return IgToken(accessToken: long.string("access_token") ?? "", expiresInSeconds: long.int64("expires_in"), userId: first.string("user_id"))
    }

    public func exchangeFacebookCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken {
        let short = try await send(post(nil, "\(facebookGraph)/\(version)/oauth/access_token", [
            ("client_id", appId), ("client_secret", appSecret), ("redirect_uri", redirectUri), ("code", code),
        ]))
        guard let shortToken = short.string("access_token") else { throw InstagramException(Msg.igNoToken(), delivered: true) }
        // The short-lived token is traded for one that lasts about 60 days.
        let long = try await send(post(nil, "\(facebookGraph)/\(version)/oauth/access_token", [
            ("grant_type", "fb_exchange_token"), ("client_id", appId), ("client_secret", appSecret), ("fb_exchange_token", shortToken),
        ]))
        return IgToken(accessToken: long.string("access_token") ?? shortToken, expiresInSeconds: long.int64("expires_in"))
    }
}
