import Foundation
import NexioDomain

/// Claude Managed Agents over HTTP: an environment and an agent in the owner's Anthropic account, then one session per video.
struct ManagedAgentsHttp: ManagedAgentsApi {
    private let http: HttpJson

    init(session: URLSession, baseUrl: String, apiKey: String) {
        http = HttpJson(session: session, baseUrl: baseUrl, headers: [
            "x-api-key": apiKey, "anthropic-version": "2026-10-21", "anthropic-beta": "managed-agents-2026-04-01"])
    }

    func createEnvironment(name: String) async throws -> String {
        // The tools fetch packages, models and browsers from many hosts that are not known in advance, so egress is open. The web tools of
        // the agent are off, and the container holds no keys: paid-service keys sit in a vault and are only put into requests to their own hosts.
        let response = try await http.post("/v1/environments", ["name": name, "config": ["type": "cloud", "networking": ["type": "unrestricted"]] as JSON])
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    func createAgent(name: String, model: String, system: String) async throws -> String {
        let toolset: JSON = [
            "type": "agent_toolset_20260401",
            // The container is a throw-away sandbox and nobody is there to approve each command.
            "default_config": ["enabled": true, "permission_policy": ["type": "always_allow"]] as JSON,
            "configs": [["name": "web_fetch", "enabled": false] as JSON, ["name": "web_search", "enabled": false] as JSON],
        ]
        let response = try await http.post("/v1/agents", ["name": name, "model": model, "system": system, "tools": [toolset]])
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    func createVault(name: String) async throws -> String {
        let response = try await http.post("/v1/vaults", ["display_name": name])
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    func addSecret(vaultId: String, _ secret: CloudSecret) async throws -> String {
        let auth: JSON = [
            "type": "environment_variable", "secret_name": secret.name, "secret_value": secret.value,
            // The key is put into requests to these hosts only, and only where the service reads it.
            "networking": ["type": "limited", "allowed_hosts": secret.hosts] as JSON,
            "injection_location": ["header": secret.header, "body": secret.body] as JSON,
        ]
        let response = try await http.post("/v1/vaults/\(Self.safe(vaultId))/credentials", ["display_name": secret.name, "auth": auth])
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    func deleteSecret(vaultId: String, credentialId: String) async throws {
        try await http.delete("/v1/vaults/\(Self.safe(vaultId))/credentials/\(Self.safe(credentialId))")
    }

    func uploadFile(name: String, mimeType: String, bytes: Data) async throws -> String {
        let response = try await http.postMultipart("/v1/files", fields: [:], fileField: "file", fileName: name, mimeType: mimeType, file: bytes)
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    func startSession(agentId: String, environmentId: String, vaultIds: [String], title: String, prompt: String, files: [(String, String)], budgetCents: Int) async throws -> String {
        let body: JSON = [
            "agent": agentId, "environment_id": environmentId, "vault_ids": vaultIds, "title": String(title.prefix(200)),
            "resources": files.map { ["type": "file", "file_id": $0.0, "mount_path": $0.1] as JSON },
            "budget": ["type": "limit", "max_list_cost": ["amount": String(budgetCents), "currency": "USD"] as JSON] as JSON,
            "initial_events": [["type": "user.message", "content": [["type": "text", "text": prompt] as JSON]] as JSON],
        ]
        let response = try await http.post("/v1/sessions", body)
        guard let id = response.string("id") else { throw AiException(.server, Msg.providerUnreadable()) }
        return id
    }

    /// The session's events, oldest first, page by page.
    private func events(_ sessionId: String) async throws -> [JSON] {
        var all: [JSON] = [], page: String?
        for _ in 0..<50 {
            let response = try await http.get("/v1/sessions/\(Self.safe(sessionId))/events" + (page.map { "?page=\(Self.safe($0))" } ?? ""))
            all += response.array("data")
            guard let next = response.string("next_page"), !next.isEmpty else { break }
            page = next
        }
        return all
    }

    func state(_ sessionId: String) async throws -> CloudSessionState {
        let session = try await http.get("/v1/sessions/\(Self.safe(sessionId))")
        switch session.string("status") {
        case "terminated": return .ended
        case "idle":
            // Why it stopped is on the last idle event.
            guard let idle = try await events(sessionId).last(where: { ($0.string("type") ?? "").hasSuffix("status_idle") }),
                  let reason = idle.obj("stop_reason") else { return .finished }
            switch reason.string("type") {
            case "requires_action": return .waiting(eventIds: (reason["event_ids"] as? [Any])?.compactMap { $0 as? String } ?? [])
            case "budget_reached": return .budgetReached
            default: return .finished
            }
        default: return .working
        }
    }

    func costCents(_ sessionId: String) async throws -> Int? {
        let session = try await http.get("/v1/sessions/\(Self.safe(sessionId))")
        return session.obj("usage")?.obj("list_cost")?.string("amount").flatMap { Int($0) }
    }

    func deny(_ sessionId: String, eventIds: [String]) async throws {
        guard !eventIds.isEmpty else { return }
        _ = try await http.post("/v1/sessions/\(Self.safe(sessionId))/events",
                                ["events": eventIds.map { ["type": "user.tool_confirmation", "tool_use_id": $0, "result": "deny"] as JSON }])
    }

    func interrupt(_ sessionId: String) async throws {
        _ = try await http.post("/v1/sessions/\(Self.safe(sessionId))/events", ["events": [["type": "user.interrupt"] as JSON]])
    }

    func lastAgentText(_ sessionId: String) async throws -> String? {
        guard let message = try await events(sessionId).last(where: { $0.string("type") == "agent.message" }) else { return nil }
        let text = message.array("content").compactMap { $0.string("text") }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    func outputFiles(_ sessionId: String) async throws -> [CloudFile] {
        try await http.get("/v1/files?scope_id=\(Self.safe(sessionId))").array("data").compactMap { f in
            guard let id = f.string("id") else { return nil }
            return CloudFile(id: id, name: f.string("filename") ?? "")
        }
    }

    func download(_ fileId: String) async throws -> Data { try await http.getBytes("/v1/files/\(Self.safe(fileId))/content") }

    /// Ids go into the path, so only the characters an id can have are let through.
    private static func safe(_ id: String) -> String { String(id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) }
}

public struct DefaultManagedAgentsFactory: ManagedAgentsApiFactory {
    private let session: URLSession
    public init(session: URLSession = SharedHttp.session) { self.session = session }
    public func make(baseUrl: String, apiKey: String) -> ManagedAgentsApi {
        ManagedAgentsHttp(session: session, baseUrl: DefaultAiClientFactory.normalizedBase(baseUrl), apiKey: apiKey)
    }
}
