import Foundation

public struct GatewayCompletion: Sendable { public var text: String; public var modelLabel: String; public var truncated: Bool; public var toolCalls: [ToolCall] = [] }

/// A started provider video job; poll with the same provider. `expenseId` is the ESTIMATED ledger row
/// written when the provider accepted the job (nil if none was written).
public struct VideoJob: Sendable, Equatable {
    public var jobId: String; public var providerId: Int64; public var modelRowId: Int64; public var expenseId: Int64?
    /// "Provider / Model" that took the job, so the owner can see who generated it.
    public var label: String
    public init(jobId: String, providerId: Int64, modelRowId: Int64, expenseId: Int64? = nil, label: String = "") {
        self.jobId = jobId; self.providerId = providerId; self.modelRowId = modelRowId; self.expenseId = expenseId; self.label = label
    }
}

/// The one door to every provider. Each call passes the budget stop, is written to the expense
/// ledger whether it succeeds or fails, and moves to the configured fallback when that makes sense.
public final class AiGateway: Sendable {
    private struct Route { let provider: AIProvider; let model: AIModel; let client: AiClient }

    private let providers: ProviderRepository
    private let agents: AgentRepository
    private let credentials: CredentialStore
    private let clients: AiClientFactory
    private let expenses: ExpenseRepository
    private let activity: ActivityRepository
    private let clock: NexioClock
    private let retryDelayMillis: UInt64
    private static let maxAttempts = 3

    public init(providers: ProviderRepository, agents: AgentRepository, credentials: CredentialStore, clients: AiClientFactory,
                expenses: ExpenseRepository, activity: ActivityRepository, clock: NexioClock = .system, retryDelayMillis: UInt64 = 1_500) {
        self.providers = providers; self.agents = agents; self.credentials = credentials; self.clients = clients
        self.expenses = expenses; self.activity = activity; self.clock = clock; self.retryDelayMillis = retryDelayMillis
    }

    /// `only` pins the provider, for the work that must be done by Claude (the shot list, the check of the clips).
    public func complete(role: AgentRole, system: String, messages: [ChatMessage], capability: Capability = .text, tools: [ToolSpec] = [], only: ProviderType? = nil) async throws -> GatewayCompletion {
        let agent = try await agents.agent(role)
        return try await withRoutes(agent, capability, only: only) { route in
            let request = CompletionRequest(model: route.model.modelId, system: system, messages: messages, temperature: agent.temperature, maxTokens: agent.maxTokens, tools: tools)
            let result = try await route.client.complete(request)
            let usage: Usage
            if result.usage.inputTokens + result.usage.outputTokens > 0 {
                usage = result.usage
            } else {
                let sent = system + messages.map { $0.text + $0.toolResults.map(\.content).joined() }.joined(separator: ", ")
                usage = Usage(inputTokens: CostCalculator.approximateTokens(sent), outputTokens: CostCalculator.approximateTokens(result.text), exact: false)
            }
            let cost = CostCalculator.text(route.model, usage)
            _ = try await self.record(route, role, capability.requestType, cost, inputTokens: usage.inputTokens, outputTokens: usage.outputTokens)
            return GatewayCompletion(text: result.text, modelLabel: "\(route.provider.name) / \(route.model.displayName)", truncated: result.truncated, toolCalls: result.toolCalls)
        }
    }

    public func image(role: AgentRole, prompt: String, aspectWidth: Int, aspectHeight: Int) async throws -> GeneratedImage {
        let agent = try await agents.agent(role)
        return try await withRoutes(agent, .image) { route in
            let image = try await route.client.generateImage(ImageRequest(model: route.model.modelId, prompt: prompt, aspectWidth: aspectWidth, aspectHeight: aspectHeight))
            _ = try await self.record(route, role, .image, CostCalculator.units(route.model.pricePerImage, units: 1, exact: true), images: 1)
            return image
        }
    }

    public func startVideo(role: AgentRole, prompt: String, aspectWidth: Int, aspectHeight: Int, seconds: Int, reference: ImageInput?, references: [VideoReference] = [],
                           elements: [VideoElement] = [], options: VideoRenderOptions = VideoRenderOptions()) async throws -> VideoJob {
        let agent = try await agents.agent(role)
        // Video is made by Kling alone; no other provider is asked, whatever its models claim to do.
        return try await withRoutes(agent, .video, only: .kling) { route in
            let id = try await route.client.startVideo(VideoRequest(model: route.model.modelId, prompt: prompt, aspectWidth: aspectWidth, aspectHeight: aspectHeight, durationSeconds: seconds,
                                                                    referenceImage: reference, references: references, elements: elements, options: options))
            // The provider may bill from here on, so the estimate goes into the ledger now, not at delivery.
            let cost = CostCalculator.units(route.model.pricePerVideoSecond, units: Double(seconds), exact: false)
            let expenseId = try await self.record(route, role, .video, cost, videos: 1, videoSeconds: Double(seconds))
            return VideoJob(jobId: id, providerId: route.provider.id, modelRowId: route.model.id, expenseId: expenseId, label: "\(route.provider.name) / \(route.model.displayName)")
        }
    }

    /// The estimate was written by `startVideo`. A finished video adds nothing; a job the provider
    /// reports as failed swaps the estimate for a failed row. A timeout or a dead process keeps the
    /// estimate, because the provider may have billed anyway.
    public func pollVideo(role: AgentRole, job: VideoJob, seconds: Int) async throws -> VideoJobState {
        guard let model = try await providers.model(job.modelRowId) else { throw AiException(.notConfigured, Msg.videoModelRemoved()) }
        guard let provider = try await providers.provider(job.providerId) else { throw AiException(.notConfigured, Msg.videoProviderRemoved()) }
        let route = Route(provider: provider, model: model, client: try await clientFor(provider))
        let state = try await route.client.pollVideo(job.jobId)
        switch state {
        case .finished:
            if job.expenseId == nil {
                let cost = CostCalculator.units(model.pricePerVideoSecond, units: Double(seconds), exact: false)
                _ = try await record(route, role, .video, cost, videos: 1, videoSeconds: Double(seconds))
            }
        case .failed:
            if let id = job.expenseId { try await expenses.delete(id) }
            try await recordFailure(route, role, .video, AiError.server.name)
        case .running: break
        }
        return state
    }

    // MARK: Kling Elements and scene frames

    /// The Kling client of the video agent's route, for the work that is not a clip. Elements and frames are tied to the account, so they
    /// are made with the same provider (and key) that makes the clips.
    private func klingStudio<T>(_ role: AgentRole, _ call: @Sendable (KlingStudioClient, AIProvider, AIModel) async throws -> T) async throws -> T {
        let agent = try await agents.agent(role)
        return try await withRoutes(agent, .video, only: .kling) { route in
            guard let client = route.client as? KlingStudioClient else { throw AiException.unsupported(.video) }
            return try await call(client, route.provider, route.model)
        }
    }

    /// Starts building a Kling Element from photos. Returns the provider's task id; poll it with `pollElement`.
    public func createElement(role: AgentRole, _ request: ElementRequest) async throws -> String {
        try await klingStudio(role) { client, _, _ in try await client.createElement(request) }
    }

    public func pollElement(role: AgentRole, taskId: String) async throws -> ElementJobState {
        try await klingStudio(role) { client, _, _ in try await client.pollElement(taskId) }
    }

    /// Starts a still of the scene, used as its first frame. `model` is the image model (Kling Image 3.0); the price of the video model's
    /// image, when set, is written to the ledger.
    public func startSceneFrame(role: AgentRole, model: String, prompt: String, aspectWidth: Int, aspectHeight: Int, elements: [VideoElement], resolution: String) async throws -> VideoJob {
        try await klingStudio(role) { client, provider, aiModel in
            let id = try await client.startSceneFrame(SceneFrameRequest(model: model, prompt: prompt, aspectWidth: aspectWidth, aspectHeight: aspectHeight, elements: elements, resolution: resolution))
            let route = Route(provider: provider, model: aiModel, client: client)
            let expenseId = try await self.record(route, role, .image, CostCalculator.units(aiModel.pricePerImage, units: 1, exact: false), images: 1)
            return VideoJob(jobId: id, providerId: provider.id, modelRowId: aiModel.id, expenseId: expenseId, label: "\(provider.name) / \(model)")
        }
    }

    public func pollSceneFrame(role: AgentRole, job: VideoJob) async throws -> ImageJobState {
        guard let provider = try await providers.provider(job.providerId) else { throw AiException(.notConfigured, Msg.videoProviderRemoved()) }
        guard let client = try await clientFor(provider) as? KlingStudioClient else { throw AiException.unsupported(.video) }
        return try await client.pollSceneFrame(job.jobId)
    }

    /// `only` pins the provider: a cloned voice id means nothing to any other provider, so it must never be sent to one.
    public func speech(role: AgentRole, voice: String, text: String, only: ProviderType? = nil, language: String? = nil) async throws -> GeneratedSpeech {
        let agent = try await agents.agent(role)
        return try await withRoutes(agent, .speech, only: only) { route in
            let speech = try await route.client.speech(SpeechRequest(model: route.model.modelId, voice: voice, text: text, language: language))
            let cost = CostCalculator.units(route.model.pricePerMChar, units: Double(text.count) / 1_000_000.0, exact: true)
            _ = try await self.record(route, role, .speech, cost, characters: Int64(text.count))
            return speech
        }
    }

    /// True when an enabled provider of this type has a key, so a call pinned to it can run.
    public func has(_ type: ProviderType) async -> Bool {
        guard let list = try? await providers.providers() else { return false }
        for p in list where p.enabled && p.type == type {
            if let key = try? await credentials.get(CredentialAlias.provider(p.id)), !key.isEmpty { return true }
        }
        return false
    }

    /// Which "Provider / Model" would do this kind of work for this agent right now, or nil when none is set up.
    /// It is the same choice the real call makes: the agent's model, its fallback, then other selected models that can do the job.
    public func route(role: AgentRole, capability: Capability) async -> String? {
        guard let agent = try? await agents.agent(role), let first = try? await candidates(agent, capability, only: capability == .video ? .kling : nil).first else { return nil }
        return "\(first.0.name) / \(first.1.displayName)"
    }

    /// The enabled provider that can clone a voice, with a key saved.
    private func cloner() async throws -> VoiceCloningClient {
        for provider in try await providers.providers() where provider.enabled && provider.type == .elevenlabs {
            if let client = try await clientFor(provider) as? VoiceCloningClient { return client }
        }
        throw AiException(.notConfigured, localized("Add an ElevenLabs provider with your key in API Manager first.", "Сначала добавьте провайдера ElevenLabs с вашим ключом в API Manager.", uz: "Avval API Manager'da ElevenLabs provayderini kalitingiz bilan qo'shing."))
    }

    /// Builds a voice from the owner's own recording. Returns the provider's voice id.
    public func cloneVoice(name: String, sample: Data, fileName: String, mimeType: String) async throws -> String {
        let id = try await cloner().cloneVoice(name: name, sample: sample, fileName: fileName, mimeType: mimeType)
        try? await activity.log(localized("Voice clone created", "Клон голоса создан", uz: "Ovoz klon yaratildi"), detail: name)
        return id
    }

    public func deleteClonedVoice(_ voiceId: String) async throws {
        try await cloner().deleteVoice(voiceId)
        try? await activity.log(localized("Voice clone deleted", "Клон голоса удалён", uz: "Ovoz klon o'chirildi"), detail: "")
    }

    /// Checks the key by listing models, which costs nothing, and stores the outcome on the provider.
    public func testConnection(_ provider: AIProvider) async -> Result<[DiscoveredModel], AiException> {
        let now = clock.now()
        var updated = provider
        do {
            let models = try await clientFor(provider).listModels()
            updated.lastTestAt = now; updated.lastTestOk = true; updated.lastError = nil
            _ = try? await providers.saveProvider(updated)
            return .success(models)
        } catch let e as AiException {
            updated.lastTestAt = now; updated.lastTestOk = false; updated.lastError = e.message
            _ = try? await providers.saveProvider(updated)
            return .failure(e)
        } catch {
            return .failure(AiException(.server, error.localizedDescription))
        }
    }

    private func clientFor(_ provider: AIProvider) async throws -> AiClient {
        guard let key = try await credentials.get(CredentialAlias.provider(provider.id)) else {
            throw AiException(.notConfigured, Msg.providerNoApiKey(provider.name))
        }
        return try clients.create(provider: provider, apiKey: key)
    }

    /// Agent's model, then its fallback, then other enabled providers' capable models in fallback order.
    private func candidates(_ agent: Agent, _ capability: Capability, only: ProviderType? = nil) async throws -> [(AIProvider, AIModel)] {
        var order: [Int64] = []
        var found: [Int64: (AIProvider, AIModel)] = [:]
        func add(_ modelRowId: Int64?) async throws {
            guard let modelRowId, let model = try await providers.model(modelRowId),
                  let provider = try await providers.provider(model.providerId) else { return }
            if provider.enabled && (only == nil || provider.type == only) && capability.supported(by: model) && found[model.id] == nil {
                found[model.id] = (provider, model); order.append(model.id)
            }
        }
        try await add(agent.modelId)
        try await add(agent.fallbackModelId)
        // Only models the user selected are eligible; an arbitrary model must never run on its own.
        for provider in try await providers.providers().filter({ $0.enabled && (only == nil || $0.type == only) }) {
            if let m = try await providers.modelsOf(provider.id).first(where: { $0.selected && capability.supported(by: $0) }), found[m.id] == nil {
                found[m.id] = (provider, m); order.append(m.id)
            }
        }
        return order.compactMap { found[$0] }
    }

    private func withRoutes<T>(_ agent: Agent, _ capability: Capability, only: ProviderType? = nil, _ call: @Sendable (Route) async throws -> T) async throws -> T {
        let options = try await candidates(agent, capability, only: only)
        if options.isEmpty { throw AiException(.notConfigured, Msg.noModelForCapability(capability.label)) }
        var last: AiException?
        for (provider, model) in options {
            try await checkBudget(provider, model, capability)
            let route: Route
            do { route = Route(provider: provider, model: model, client: try await clientFor(provider)) }
            catch let e as AiException { last = e; continue }
            do { return try await callWithRetry(route, agent.role, capability, call) }
            catch let e as AiException { last = e; if !e.error.tryFallback { throw e } }
        }
        throw last ?? AiException(.notConfigured, Msg.noProviderAvailable())
    }

    private func callWithRetry<T>(_ route: Route, _ role: AgentRole, _ capability: Capability, _ call: @Sendable (Route) async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do { return try await call(route) }
            catch let e as AiException {
                attempt += 1
                try await recordFailure(route, role, capability, e.httpCode.map(String.init) ?? e.error.name)
                if !e.error.retryable || attempt >= Self.maxAttempts { throw e }
                try await Task.sleep(nanoseconds: retryDelayMillis * UInt64(attempt) * 1_000_000)
            }
        }
    }

    private func checkBudget(_ provider: AIProvider, _ model: AIModel, _ capability: Capability) async throws {
        let month = clock.currentYearMonth().description
        let start = clock.monthStartMillis()
        let budget = try await expenses.budgetFor(month)
        let providerLimit = try await expenses.providerBudget(provider.id)
        // An unpriced request counts as 0 in the ledger, so a limit could never trigger; refuse instead of spending blind.
        if (budget?.maxSpending != nil || providerLimit != nil) && !CostCalculator.hasPrice(model, capability) {
            throw AiException(.budgetExceeded, Msg.budgetModelUnpriced(model.displayName, capability.label))
        }
        let spent = try await expenses.spentSince(start)
        if let budget, let max = budget.maxSpending, spent >= max {
            throw AiException(.budgetExceeded, Msg.monthlyLimitReached(max, budget.currency))
        }
        if let providerLimit, try await expenses.spentSince(start, providerId: provider.id) >= providerLimit.monthlyLimit {
            throw AiException(.budgetExceeded, Msg.providerLimitReached(provider.name))
        }
    }

    private func afterSpend() async throws {
        let month = clock.currentYearMonth().description
        guard let budget = try await expenses.budgetFor(month), budget.budget > 0 else { return }
        let spent = try await expenses.spentSince(clock.monthStartMillis())
        let percent = spent / budget.budget * 100
        if percent >= 100 {
            try await activity.notice(dedupeKey: "budget.over.\(month)", severity: .error, title: Msg.noticeBudgetUsed(),
                                      body: Msg.noticeBudgetSpent(spent, budget.budget, budget.currency))
        } else if percent >= Double(budget.warningPercent) {
            try await activity.notice(dedupeKey: "budget.warn.\(month)", severity: .warning, title: Msg.noticeBudgetAtPercent(percent),
                                      body: Msg.noticeBudgetSpent(spent, budget.budget, budget.currency))
        }
    }

    private func record(_ route: Route, _ role: AgentRole, _ type: RequestType, _ cost: Cost,
                        inputTokens: Int64 = 0, outputTokens: Int64 = 0, images: Int = 0, videos: Int = 0,
                        videoSeconds: Double = 0, characters: Int64 = 0) async throws -> Int64 {
        let model = route.model
        var row = ExpenseRecord(providerId: route.provider.id, providerName: route.provider.name, modelId: model.modelId,
                                agentRole: role, requestType: type, confidence: cost.confidence, createdAt: clock.now())
        row.inputTokens = inputTokens; row.outputTokens = outputTokens
        row.imageCount = images; row.videoCount = videos; row.videoSeconds = videoSeconds; row.characters = characters
        row.actualCost = cost.actual; row.estimatedCost = cost.estimated
        row.inputPricePerMTok = model.inputPricePerMTok; row.outputPricePerMTok = model.outputPricePerMTok
        switch type {
        case .image: row.unitPrice = model.pricePerImage
        case .video: row.unitPrice = model.pricePerVideoSecond
        case .speech: row.unitPrice = model.pricePerMChar
        default: row.unitPrice = nil
        }
        row.currency = model.currency
        let id = try await expenses.record(row)
        try await afterSpend()
        return id
    }

    private func recordFailure(_ route: Route, _ role: AgentRole, _ capability: Capability, _ errorCode: String) async throws {
        var row = ExpenseRecord(providerId: route.provider.id, providerName: route.provider.name, modelId: route.model.modelId,
                                agentRole: role, requestType: capability.requestType, confidence: .unpriced, createdAt: clock.now())
        row.succeeded = false; row.errorCode = errorCode; row.currency = route.model.currency
        _ = try await expenses.record(row)
    }
}
