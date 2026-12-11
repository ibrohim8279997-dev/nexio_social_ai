import Foundation
import NexioDomain
import NexioStore

/// Credentials kept in memory, so tests never touch the real Keychain.
final class MemoryCredentials: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    func put(_ alias: String, _ secret: String) async throws { lock.withLock { items[alias] = secret } }
    func get(_ alias: String) async throws -> String? { lock.withLock { items[alias] } }
    func has(_ alias: String) async throws -> Bool { lock.withLock { items[alias] != nil } }
    func delete(_ alias: String) async throws { lock.withLock { items[alias] = nil } }
    func masked(_ alias: String) async throws -> String? { lock.withLock { items[alias] }.map { _ in "••••" } }
}

/// A provider whose answers are scripted: each call gets the call number (1, 2, ...) and returns or throws.
final class FakeClient: AiClient, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let behaviour: @Sendable (Int) throws -> Completion
    init(_ behaviour: @escaping @Sendable (Int) throws -> Completion) { self.behaviour = behaviour }
    var calls: Int { lock.withLock { count } }

    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let n = lock.withLock { count += 1; return count }
        return try behaviour(n)
    }
}

final class FakeFactory: AiClientFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [Int64: AiClient] = [:]
    func set(_ client: AiClient, for providerId: Int64) { lock.withLock { clients[providerId] = client } }
    func create(provider: AIProvider, apiKey: String) throws -> AiClient {
        guard let c = lock.withLock({ clients[provider.id] }) else { throw AiException(.notConfigured, "no fake client") }
        return c
    }
}

/// Everything a gateway test needs, on a fresh in-memory database.
struct Rig {
    let db: NexioDatabase
    let providers: SqlProviderRepository
    let agents: SqlAgentRepository
    let expenses: SqlExpenseRepository
    let activity: SqlActivityRepository
    let credentials: MemoryCredentials
    let factory: FakeFactory
    let gateway: AiGateway

    init() throws {
        db = try NexioDatabase.inMemory()
        credentials = MemoryCredentials()
        factory = FakeFactory()
        providers = SqlProviderRepository(db, credentials: credentials)
        agents = SqlAgentRepository(db)
        expenses = SqlExpenseRepository(db)
        activity = SqlActivityRepository(db)
        gateway = AiGateway(providers: providers, agents: agents, credentials: credentials, clients: factory,
                            expenses: expenses, activity: activity, retryDelayMillis: 0)
    }

    /// Adds a provider with one selected, priced text model and returns (provider id, model row id).
    @discardableResult
    func addProvider(_ name: String, client: FakeClient, withKey: Bool = true, priced: Bool = true) async throws -> (provider: Int64, model: Int64) {
        let pid = try await providers.saveProvider(AIProvider(type: .openaiCompatible, name: name, baseUrl: "https://\(name.lowercased()).example"))
        if withKey { try await credentials.put(CredentialAlias.provider(pid), "test-key") }
        var model = AIModel(providerId: pid, modelId: "\(name.lowercased())-model")
        if priced { model.inputPricePerMTok = 1; model.outputPricePerMTok = 2 }
        let mid = try await providers.saveModel(model)
        factory.set(client, for: pid)
        return (pid, mid)
    }

    func assign(_ role: AgentRole, model: Int64, fallback: Int64? = nil) async throws {
        var a = Agent(role: role)
        a.modelId = model; a.fallbackModelId = fallback
        try await agents.saveAgent(a)
    }

    func ledger() async -> [ExpenseRecord] { await first(expenses.observeSince(0)) ?? [] }
}

/// First value of a feed (feeds emit the current state first).
func first<T: Sendable>(_ feed: AsyncStream<T>) async -> T? {
    for await value in feed { return value }
    return nil
}

func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nexio-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
