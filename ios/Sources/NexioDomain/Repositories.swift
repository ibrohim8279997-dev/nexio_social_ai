import Foundation

public typealias Feed<T: Sendable> = AsyncStream<T>

public protocol BrandRepository: Sendable {
    func observe() -> Feed<BrandProfile?>
    func get() async throws -> BrandProfile?
    func save(_ profile: BrandProfile) async throws
}

public protocol SettingsRepository: Sendable {
    func observe(_ key: String) -> Feed<String?>
    func get(_ key: String) async throws -> String?
    func set(_ key: String, _ value: String) async throws
}

public protocol MediaRepository: Sendable {
    func observeAll() -> Feed<[MediaFile]>
    func byId(_ id: Int64) async throws -> MediaFile?
    /// Copies the file at `url` into private storage; returns the existing row for identical bytes.
    func importFile(at url: URL, source: MediaSource) async throws -> MediaFile
    func store(bytes: Data, kind: MediaKind, mimeType: String, name: String, source: MediaSource) async throws -> MediaFile
    func registerFile(path: String, kind: MediaKind, mimeType: String, name: String, source: MediaSource) async throws -> MediaFile
    func absolutePath(_ media: MediaFile) -> String
    func delete(_ media: MediaFile) async throws
}

public protocol ProviderRepository: Sendable {
    func observeProviders() -> Feed<[AIProvider]>
    func observeModels() -> Feed<[AIModel]>
    func provider(_ id: Int64) async throws -> AIProvider?
    func model(_ id: Int64) async throws -> AIModel?
    func providers() async throws -> [AIProvider]
    func modelsOf(_ providerId: Int64) async throws -> [AIModel]
    @discardableResult func saveProvider(_ provider: AIProvider) async throws -> Int64
    func removeProvider(_ provider: AIProvider) async throws
    func setDefault(_ providerId: Int64) async throws
    @discardableResult func saveModel(_ model: AIModel) async throws -> Int64
    func deleteModel(_ model: AIModel) async throws
    /// Adds identifiers the provider reported; rows the user already configured stay untouched.
    func addDiscoveredModels(providerId: Int64, modelIds: [String]) async throws
}

/// Secrets never enter the database; this is the only path to them (Keychain on iOS).
public protocol CredentialStore: Sendable {
    func put(_ alias: String, _ secret: String) async throws
    func get(_ alias: String) async throws -> String?
    func has(_ alias: String) async throws -> Bool
    func delete(_ alias: String) async throws
    /// A form safe to display.
    func masked(_ alias: String) async throws -> String?
}

public enum CredentialAlias {
    public static func provider(_ id: Int64) -> String { "provider.\(id)" }
    public static let instagramToken = "instagram.token"
    public static let metaAppSecret = "meta.app.secret"
    public static let hostingSecret = "hosting.secret"
    /// The owner's key for the web image search used to find product photos.
    public static let imageSearchKey = "imagesearch.key"
}

public protocol AgentRepository: Sendable {
    func observeAgents() -> Feed<[Agent]>
    func observeTasks(limit: Int) -> Feed<[AgentTask]>
    func observeTasks(role: AgentRole, limit: Int) -> Feed<[AgentTask]>
    func observeActive() -> Feed<[AgentTask]>
    func agent(_ role: AgentRole) async throws -> Agent
    func saveAgent(_ agent: Agent) async throws
    func createTask(_ task: AgentTask) async throws -> Int64
    func updateTask(_ task: AgentTask) async throws
    func task(_ id: Int64) async throws -> AgentTask?
    func setStatus(_ id: Int64, _ status: TaskStatus, output: String?, notes: String?) async throws
    /// Recent finished work for one role, used as that agent's memory.
    func recent(_ role: AgentRole, limit: Int) async throws -> [AgentTask]
}

public protocol ContentRepository: Sendable {
    func observePlans() -> Feed<[ContentPlan]>
    func observeBetween(from: Int64, to: Int64) -> Feed<[ContentItem]>
    func observeAll() -> Feed<[ContentItem]>
    func observeStatusCounts() -> Feed<[ContentStatus: Int]>
    func observeUpcoming(now: Int64, limit: Int) -> Feed<[ContentItem]>
    func item(_ id: Int64) async throws -> ContentItem?
    func plan(for yearMonth: String) async throws -> ContentPlan?
    @discardableResult func savePlan(_ plan: ContentPlan) async throws -> Int64
    /// Plan and items are stored together or not at all.
    @discardableResult func savePlanWithItems(_ plan: ContentPlan, _ items: [ContentItem]) async throws -> Int64
    @discardableResult func save(_ item: ContentItem) async throws -> Int64
    func delete(_ item: ContentItem) async throws
    /// The images of a carousel in the owner's order; empty for every other type.
    func carouselMedia(_ itemId: Int64) async throws -> [MediaFile]
    func setCarouselMedia(_ itemId: Int64, mediaIds: [Int64]) async throws
    func dueForPublishing(now: Int64) async throws -> [ContentItem]
    func recentCaptions(limit: Int) async throws -> [String]
}

public protocol ExpenseRepository: Sendable {
    func observeSince(_ from: Int64) -> Feed<[ExpenseRecord]>
    func observeBudget(_ yearMonth: String) -> Feed<MonthlyBudget?>
    func observeProviderBudgets() -> Feed<[ProviderBudget]>
    @discardableResult func record(_ expense: ExpenseRecord) async throws -> Int64
    func delete(_ id: Int64) async throws
    func spentSince(_ from: Int64) async throws -> Double
    func spentSince(_ from: Int64, providerId: Int64) async throws -> Double
    func budgetFor(_ yearMonth: String) async throws -> MonthlyBudget?
    func saveBudget(_ budget: MonthlyBudget) async throws
    func providerBudget(_ providerId: Int64) async throws -> ProviderBudget?
    func saveProviderBudget(_ budget: ProviderBudget) async throws
    func deleteProviderBudget(_ providerId: Int64) async throws
}

public protocol ActivityRepository: Sendable {
    func observeActivity(limit: Int) -> Feed<[ActivityEntry]>
    func observeNotices() -> Feed<[AppNotice]>
    func log(_ title: String, detail: String) async throws
    /// The key keeps a recurring condition from raising a notice more than once. Returns whether it was new.
    @discardableResult func notice(dedupeKey: String, severity: NoticeSeverity, title: String, body: String) async throws -> Bool
    func dismiss(_ id: Int64) async throws
}

public extension ActivityRepository {
    func log(_ title: String) async throws { try await log(title, detail: "") }
}
