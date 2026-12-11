import Foundation
import NexioDomain

public typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func string(_ k: String) -> String? {
        switch self[k] { case let s as String: s; case let n as NSNumber: n.stringValue; default: nil }
    }
    func int64(_ k: String) -> Int64? { string(k).flatMap { Int64($0) } }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func array(_ k: String) -> [JSON] { (self[k] as? [Any])?.compactMap { $0 as? JSON } ?? [] }
}

public enum SharedHttp {
    public static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 300      // Non-streaming generation can legitimately take minutes.
        c.timeoutIntervalForResource = 600
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
}

/// JSON over HTTP for provider adapters. There is deliberately no logging here:
/// requests carry keys and business data, and neither belongs in a log.
struct HttpJson: Sendable {
    let session: URLSession
    let baseUrl: String
    let headers: [String: String]

    init(session: URLSession, baseUrl: String, headers: [String: String]) {
        self.session = session
        self.baseUrl = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
        self.headers = headers
    }

    func get(_ path: String) async throws -> JSON { try parse(await send(request(path, method: "GET", body: nil)).0) }
    /// For endpoints whose answer is a JSON array at the top level.
    func getArray(_ path: String) async throws -> [JSON] {
        let data = try await send(request(path, method: "GET", body: nil)).0
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw AiException(.server, Msg.providerUnreadable()) }
        return list.compactMap { $0 as? JSON }
    }
    func post(_ path: String, _ body: JSON) async throws -> JSON {
        try parse(await send(request(path, method: "POST", body: try JSONSerialization.data(withJSONObject: body))).0)
    }
    /// One text field and one file, as multipart/form-data (used to upload a voice sample).
    func postMultipart(_ path: String, fields: [String: String], fileField: String, fileName: String, mimeType: String, file: Data) async throws -> JSON {
        let boundary = "nexio-\(UUID().uuidString)"
        var body = Data()
        func add(_ s: String) { body.append(Data(s.utf8)) }
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) { add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n") }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\r\nContent-Type: \(mimeType)\r\n\r\n")
        body.append(file); add("\r\n--\(boundary)--\r\n")
        var r = try request(path, method: "POST", body: nil)
        r.httpBody = body; r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return try parse(await send(r).0)
    }
    func delete(_ path: String) async throws { _ = try await send(request(path, method: "DELETE", body: nil)) }
    func postForBytes(_ path: String, _ body: JSON) async throws -> (Data, String?) {
        let (data, response) = try await send(request(path, method: "POST", body: try JSONSerialization.data(withJSONObject: body)))
        return (data, response.value(forHTTPHeaderField: "Content-Type"))
    }
    func getBytes(_ pathOrUrl: String) async throws -> Data { try await send(request(pathOrUrl, method: "GET", body: nil)).0 }

    private func request(_ pathOrUrl: String, method: String, body: Data?) throws -> URLRequest {
        let absolute = pathOrUrl.hasPrefix("https://")
        guard let url = URL(string: absolute ? pathOrUrl : baseUrl + pathOrUrl) else { throw AiException(.invalidRequest, Msg.providerUnreadable()) }
        var r = URLRequest(url: url)
        r.httpMethod = method
        // A URL taken from a provider response may point at a CDN or another host; the key must never go there.
        if !absolute || isSameHost(baseUrl, pathOrUrl) { headers.forEach { r.setValue($1, forHTTPHeaderField: $0) } }
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch let e as URLError { throw AiException(.network, Msg.networkError(String(describing: e.code.rawValue))) }
        guard let http = response as? HTTPURLResponse else { throw AiException(.server, Msg.providerUnreadable()) }
        if !(200..<300).contains(http.statusCode) { throw failure(http.statusCode, data) }
        return (data, http)
    }

    private func parse(_ data: Data) throws -> JSON {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { throw AiException(.server, Msg.providerUnreadable()) }
        return obj
    }

    private func failure(_ code: Int, _ body: Data) -> AiException {
        let message = errorMessage(body) ?? Msg.providerHttp(code)
        let lower = message.lowercased()
        let kind: AiError
        switch code {
        case 401, 403: kind = .auth
        case 402: kind = .quota
        case 429 where lower.contains("quota") || lower.contains("credit") || lower.contains("billing"): kind = .quota
        case 429: kind = .rateLimited
        case 404: kind = .notFound
        case 408, 500...: kind = .server
        default: kind = .invalidRequest
        }
        return AiException(kind, String(message.prefix(300)), httpCode: code)
    }

    private func errorMessage(_ body: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? JSON else { return nil }
        guard let error = root["error"] else { return root.string("message") }
        if let o = error as? JSON { return o.string("message") }
        return error as? String
    }
}

/// True only when both URLs parse and their hosts are identical (case-insensitive); look-alike hosts do not match.
func isSameHost(_ baseUrl: String, _ url: String) -> Bool {
    guard let a = URL(string: baseUrl)?.host?.lowercased(), let b = URL(string: url)?.host?.lowercased() else { return false }
    return a == b
}
