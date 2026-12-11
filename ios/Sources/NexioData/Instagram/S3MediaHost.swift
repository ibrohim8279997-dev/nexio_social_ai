import Foundation
import CryptoKit
import NexioDomain

/// Temporary hosting on any S3-compatible bucket the owner controls (Cloudflare R2, AWS S3,
/// Backblaze B2). Meta only accepts public URLs, so a file is public while it publishes and is
/// deleted right after. Requests are signed with AWS Signature Version 4.
public struct S3MediaHost: MediaHost {
    private struct Config { let endpoint, region, bucket, accessKey, secret, publicBase: String }
    private static let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    private let settings: SettingsRepository
    private let credentials: CredentialStore
    private let session: URLSession

    public init(settings: SettingsRepository, credentials: CredentialStore, session: URLSession = SharedHttp.session) {
        self.settings = settings; self.credentials = credentials; self.session = session
    }

    private func trimmedSlash(_ s: String?) -> String { var t = s ?? ""; while t.hasSuffix("/") { t.removeLast() }; return t }

    private func config() async -> Config? {
        let endpoint = trimmedSlash(try? await settings.get(SettingKeys.hostingEndpoint))
        let bucket = (try? await settings.get(SettingKeys.hostingBucket)) ?? ""
        let access = (try? await settings.get(SettingKeys.hostingAccessKey)) ?? ""
        let base = trimmedSlash(try? await settings.get(SettingKeys.hostingPublicBase))
        let secret = (try? await credentials.get(CredentialAlias.hostingSecret)) ?? ""
        if [endpoint, bucket, access, base, secret].contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return nil }
        guard endpoint.hasPrefix("https://"), base.hasPrefix("https://") else { return nil }
        let region = ((try? await settings.get(SettingKeys.hostingRegion)) ?? "").trimmingCharacters(in: .whitespaces)
        return Config(endpoint: endpoint, region: region.isEmpty ? "auto" : region, bucket: bucket, accessKey: access, secret: secret, publicBase: base)
    }

    public func isConfigured() async -> Bool { await config() != nil }

    public func upload(path: String, mimeType: String, key: String) async throws -> String {
        guard let cfg = await config() else { throw HostingError(Msg.hostingNotConfigured()) }
        let file = URL(fileURLWithPath: path)
        let hash = try Hashing.sha256(fileAt: file)
        var request = try signed(cfg, method: "PUT", key: key, payloadHash: hash, contentType: mimeType)
        request.httpMethod = "PUT"
        let (_, response) = try await session.upload(for: request, fromFile: file)
        try check(response)
        return "\(cfg.publicBase)/\(key)"
    }

    public func delete(key: String) async throws {
        guard let cfg = await config() else { return }
        var request = try signed(cfg, method: "DELETE", key: key, payloadHash: Self.emptyHash, contentType: nil)
        request.httpMethod = "DELETE"
        let (_, response) = try await session.data(for: request)
        try check(response)
    }

    private func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(code) { throw HostingError(Msg.hostingHttp(code)) }
    }

    private func signed(_ cfg: Config, method: String, key: String, payloadHash: String, contentType: String?) throws -> URLRequest {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~/")
        let encodedPath = "/\(cfg.bucket)/\(key)".addingPercentEncoding(withAllowedCharacters: allowed) ?? "/"
        guard let url = URL(string: cfg.endpoint + encodedPath), let host = url.host else { throw HostingError(Msg.hostingNotConfigured()) }
        let headers = SigV4.sign(method: method, host: host, path: encodedPath, region: cfg.region, accessKey: cfg.accessKey, secret: cfg.secret,
                                 payloadHash: payloadHash, contentType: contentType, now: Date())
        var r = URLRequest(url: url)
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        return r
    }
}

struct HostingError: Error, LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

enum SigV4 {
    private static func hmac(_ key: Data, _ text: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
    }

    static func sign(method: String, host: String, path: String, region: String, accessKey: String, secret: String,
                     payloadHash: String, contentType: String?, now: Date, extraSignedHeaders: [String: String] = [:]) -> [String: String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; let amzDate = f.string(from: now)
        f.dateFormat = "yyyyMMdd"; let date = f.string(from: now)

        var headers = ["host": host, "x-amz-content-sha256": payloadHash, "x-amz-date": amzDate]
        if let contentType { headers["content-type"] = contentType }
        extraSignedHeaders.forEach { headers[$0] = $1 }
        let names = headers.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        let canonical = [method, path, "", canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(date)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, Hashing.sha256(Data(canonical.utf8))].joined(separator: "\n")
        var key = hmac(Data("AWS4\(secret)".utf8), date)
        for part in [region, "s3", "aws4_request"] { key = hmac(key, part) }
        let signature = Hashing.hex(hmac(key, toSign))
        return [
            "x-amz-date": amzDate,
            "x-amz-content-sha256": payloadHash,
            "Authorization": "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
        ]
    }
}
