import Foundation
import GRDB
import NexioDomain

private func millis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

public final class SqlBrandRepository: BrandRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    public func observe() -> Feed<BrandProfile?> { watch(db) { try BrandProfile.fetchOne($0, sql: "SELECT * FROM brand_profile WHERE id = 1") } }
    public func get() async throws -> BrandProfile? { try await db.pool.read { try BrandProfile.fetchOne($0, sql: "SELECT * FROM brand_profile WHERE id = 1") } }
    public func save(_ profile: BrandProfile) async throws {
        var p = profile; p.updatedAt = millis()
        let saved = p
        try await db.pool.write { _ = try $0.upsert(saved) }
    }
}

public final class SqlSettingsRepository: SettingsRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    public func observe(_ key: String) -> Feed<String?> { watch(db) { try String.fetchOne($0, sql: "SELECT value FROM app_setting WHERE key = ?", arguments: [key]) } }
    public func get(_ key: String) async throws -> String? { try await db.pool.read { try String.fetchOne($0, sql: "SELECT value FROM app_setting WHERE key = ?", arguments: [key]) } }
    public func set(_ key: String, _ value: String) async throws { try await db.pool.write { _ = try $0.upsert(AppSetting(key: key, value: value), key: ["key"]) } }
}

public final class SqlProviderRepository: ProviderRepository, @unchecked Sendable {
    let db: NexioDatabase
    let credentials: CredentialStore
    public init(_ db: NexioDatabase, credentials: CredentialStore) { self.db = db; self.credentials = credentials }

    public func observeProviders() -> Feed<[AIProvider]> { watch(db) { try AIProvider.fetchAll($0, sql: "SELECT * FROM ai_provider ORDER BY isDefault DESC, fallbackOrder, id") } }
    public func observeModels() -> Feed<[AIModel]> { watch(db) { try AIModel.fetchAll($0, sql: "SELECT * FROM ai_model ORDER BY providerId, displayName") } }
    public func provider(_ id: Int64) async throws -> AIProvider? { try await db.pool.read { try AIProvider.fetchOne($0, key: id) } }
    public func model(_ id: Int64) async throws -> AIModel? { try await db.pool.read { try AIModel.fetchOne($0, key: id) } }
    public func providers() async throws -> [AIProvider] { try await db.pool.read { try AIProvider.fetchAll($0, sql: "SELECT * FROM ai_provider ORDER BY isDefault DESC, fallbackOrder, id") } }
    public func modelsOf(_ providerId: Int64) async throws -> [AIModel] {
        try await db.pool.read { try AIModel.fetchAll($0, sql: "SELECT * FROM ai_model WHERE providerId = ? ORDER BY displayName", arguments: [providerId]) }
    }
    public func saveProvider(_ provider: AIProvider) async throws -> Int64 {
        try await db.pool.write { let rowid = try $0.upsert(provider, assignId: true); return provider.id != 0 ? provider.id : rowid }
    }
    public func removeProvider(_ provider: AIProvider) async throws {
        _ = try await db.pool.write { try $0.execute(sql: "DELETE FROM ai_provider WHERE id = ?", arguments: [provider.id]) }
        try await credentials.delete(CredentialAlias.provider(provider.id))
    }
    public func setDefault(_ providerId: Int64) async throws {
        try await db.pool.write { try $0.execute(sql: "UPDATE ai_provider SET isDefault = (id = ?)", arguments: [providerId]) }
    }
    public func saveModel(_ model: AIModel) async throws -> Int64 {
        try await db.pool.write { let rowid = try $0.upsert(model, assignId: true); return model.id != 0 ? model.id : rowid }
    }
    public func deleteModel(_ model: AIModel) async throws { _ = try await db.pool.write { try $0.execute(sql: "DELETE FROM ai_model WHERE id = ?", arguments: [model.id]) } }

    public func addDiscoveredModels(providerId: Int64, modelIds: [String]) async throws {
        try await db.pool.write { db in
            for id in modelIds {
                let can = ModelHeuristics.capabilities(of: id)
                var m = AIModel(providerId: providerId, modelId: id)
                m.selected = false; m.supportsText = can.text; m.supportsImage = can.image; m.supportsVideo = can.video; m.supportsSpeech = can.speech
                // The unique (providerId, modelId) index makes an already configured model win.
                try db.execute(sql: "INSERT OR IGNORE INTO ai_model (providerId, modelId, displayName, selected, supportsText, supportsVision, supportsImage, supportsVideo, supportsSpeech, currency) VALUES (?, ?, ?, 0, ?, ?, ?, ?, ?, 'USD')",
                               arguments: [providerId, id, id, can.text, can.vision, can.image, can.video, can.speech])
            }
        }
    }
}

public final class SqlAgentRepository: AgentRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    public func observeAgents() -> Feed<[Agent]> { watch(db) { try Agent.fetchAll($0, sql: "SELECT * FROM agent") } }
    public func observeTasks(limit: Int) -> Feed<[AgentTask]> { watch(db) { try AgentTask.fetchAll($0, sql: "SELECT * FROM agent_task ORDER BY id DESC LIMIT ?", arguments: [limit]) } }
    public func observeTasks(role: AgentRole, limit: Int) -> Feed<[AgentTask]> {
        watch(db) { try AgentTask.fetchAll($0, sql: "SELECT * FROM agent_task WHERE role = ? ORDER BY id DESC LIMIT ?", arguments: [role.rawValue, limit]) }
    }
    public func observeActive() -> Feed<[AgentTask]> {
        watch(db) { try AgentTask.fetchAll($0, sql: "SELECT * FROM agent_task WHERE status IN ('QUEUED','RUNNING','NEEDS_CORRECTION','WAITING_APPROVAL') ORDER BY id DESC") }
    }
    public func agent(_ role: AgentRole) async throws -> Agent {
        try await db.pool.read { try Agent.fetchOne($0, sql: "SELECT * FROM agent WHERE role = ?", arguments: [role.rawValue]) } ?? Agent(role: role)
    }
    public func saveAgent(_ agent: Agent) async throws { try await db.pool.write { _ = try $0.upsert(agent, key: ["role"]) } }
    public func createTask(_ task: AgentTask) async throws -> Int64 {
        try await db.pool.write { try $0.upsert(task, assignId: true) }
    }
    public func updateTask(_ task: AgentTask) async throws {
        var t = task; t.updatedAt = millis()
        let saved = t
        try await db.pool.write { _ = try $0.upsert(saved) }
    }
    public func task(_ id: Int64) async throws -> AgentTask? { try await db.pool.read { try AgentTask.fetchOne($0, key: id) } }
    public func setStatus(_ id: Int64, _ status: TaskStatus, output: String?, notes: String?) async throws {
        try await db.pool.write { db in
            guard var t = try AgentTask.fetchOne(db, key: id) else { return }
            t.status = status; t.output = output ?? t.output; t.reviewNotes = notes ?? t.reviewNotes; t.updatedAt = millis()
            try db.upsert(t)
        }
    }
    public func recent(_ role: AgentRole, limit: Int) async throws -> [AgentTask] {
        try await db.pool.read { try AgentTask.fetchAll($0, sql: "SELECT * FROM agent_task WHERE role = ? AND status = 'COMPLETED' ORDER BY id DESC LIMIT ?", arguments: [role.rawValue, limit]) }
    }
}

public final class SqlContentRepository: ContentRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }

    public func observePlans() -> Feed<[ContentPlan]> { watch(db) { try ContentPlan.fetchAll($0, sql: "SELECT * FROM content_plan ORDER BY yearMonth DESC") } }
    public func observeBetween(from: Int64, to: Int64) -> Feed<[ContentItem]> {
        watch(db) { try ContentItem.fetchAll($0, sql: "SELECT * FROM content_item WHERE scheduledAt >= ? AND scheduledAt < ? ORDER BY scheduledAt", arguments: [from, to]) }
    }
    public func observeAll() -> Feed<[ContentItem]> {
        watch(db) { try ContentItem.fetchAll($0, sql: "SELECT * FROM content_item ORDER BY COALESCE(scheduledAt, createdAt) DESC") }
    }
    public func observeStatusCounts() -> Feed<[ContentStatus: Int]> {
        watch(db) { db in
            var out: [ContentStatus: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT status, COUNT(*) AS total FROM content_item GROUP BY status") {
                if let s = ContentStatus(rawValue: row["status"]) { out[s] = row["total"] }
            }
            return out
        }
    }
    public func observeUpcoming(now: Int64, limit: Int) -> Feed<[ContentItem]> {
        watch(db) { try ContentItem.fetchAll($0, sql: "SELECT * FROM content_item WHERE scheduledAt >= ? AND status IN ('APPROVED','SCHEDULED') ORDER BY scheduledAt LIMIT ?", arguments: [now, limit]) }
    }
    public func item(_ id: Int64) async throws -> ContentItem? { try await db.pool.read { try ContentItem.fetchOne($0, key: id) } }
    public func plan(for yearMonth: String) async throws -> ContentPlan? {
        try await db.pool.read { try ContentPlan.fetchOne($0, sql: "SELECT * FROM content_plan WHERE yearMonth = ?", arguments: [yearMonth]) }
    }
    public func savePlan(_ plan: ContentPlan) async throws -> Int64 { try await db.pool.write { try $0.upsert(plan, assignId: true) } }

    /// Posts the owner approved or that went out are never touched by a new plan.
    public func savePlanWithItems(_ plan: ContentPlan, _ items: [ContentItem]) async throws -> Int64 {
        try await db.pool.write { db in
            let existing = try ContentPlan.fetchOne(db, sql: "SELECT * FROM content_plan WHERE yearMonth = ?", arguments: [plan.yearMonth])
            let planId: Int64
            if let existing {
                var p = plan; p.id = existing.id
                try db.upsert(p)
                try db.execute(sql: "DELETE FROM content_item WHERE planId = ? AND status IN ('DRAFT','REVIEW')", arguments: [existing.id])
                planId = existing.id
            } else {
                planId = try db.upsert(plan, assignId: true)
            }
            for var item in items { item.planId = planId; item.id = 0; try db.upsert(item, assignId: true) }
            return planId
        }
    }

    public func save(_ item: ContentItem) async throws -> Int64 {
        var stamped = item; stamped.updatedAt = millis()
        let saved = stamped
        return try await db.pool.write { let rowid = try $0.upsert(saved, assignId: true); return saved.id != 0 ? saved.id : rowid }
    }
    public func delete(_ item: ContentItem) async throws { _ = try await db.pool.write { try $0.execute(sql: "DELETE FROM content_item WHERE id = ?", arguments: [item.id]) } }
    public func carouselMedia(_ itemId: Int64) async throws -> [MediaFile] {
        try await db.pool.read { try MediaFile.fetchAll($0, sql: "SELECT m.* FROM media_file m JOIN content_item_media c ON c.mediaId = m.id WHERE c.contentItemId = ? ORDER BY c.position", arguments: [itemId]) }
    }
    public func setCarouselMedia(_ itemId: Int64, mediaIds: [Int64]) async throws {
        try await db.pool.write { db in
            try db.execute(sql: "DELETE FROM content_item_media WHERE contentItemId = ?", arguments: [itemId])
            for (position, id) in mediaIds.enumerated() { try ContentItemMedia(contentItemId: itemId, mediaId: id, position: position).insert(db) }
        }
    }
    public func dueForPublishing(now: Int64) async throws -> [ContentItem] {
        try await db.pool.read { try ContentItem.fetchAll($0, sql: "SELECT * FROM content_item WHERE status = 'SCHEDULED' AND scheduledAt <= ? ORDER BY scheduledAt", arguments: [now]) }
    }
    public func recentCaptions(limit: Int) async throws -> [String] {
        try await db.pool.read { try String.fetchAll($0, sql: "SELECT caption FROM content_item WHERE caption != '' ORDER BY id DESC LIMIT ?", arguments: [limit]) }
    }
}

public final class SqlExpenseRepository: ExpenseRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    private static let budgetSql = "SELECT * FROM monthly_budget WHERE yearMonth IN (?, 'default') ORDER BY yearMonth = 'default' LIMIT 1"

    public func observeSince(_ from: Int64) -> Feed<[ExpenseRecord]> {
        watch(db) { try ExpenseRecord.fetchAll($0, sql: "SELECT * FROM expense_record WHERE createdAt >= ? ORDER BY createdAt DESC", arguments: [from]) }
    }
    public func observeBudget(_ yearMonth: String) -> Feed<MonthlyBudget?> {
        watch(db) { try MonthlyBudget.fetchOne($0, sql: Self.budgetSql, arguments: [yearMonth]) }
    }
    public func observeProviderBudgets() -> Feed<[ProviderBudget]> { watch(db) { try ProviderBudget.fetchAll($0, sql: "SELECT * FROM provider_budget") } }
    public func record(_ expense: ExpenseRecord) async throws -> Int64 { try await db.pool.write { try $0.upsert(expense, assignId: true) } }
    public func delete(_ id: Int64) async throws { try await db.pool.write { try $0.execute(sql: "DELETE FROM expense_record WHERE id = ?", arguments: [id]) } }
    public func spentSince(_ from: Int64) async throws -> Double {
        try await db.pool.read { try Double.fetchOne($0, sql: "SELECT COALESCE(SUM(COALESCE(actualCost, estimatedCost, 0)), 0) FROM expense_record WHERE createdAt >= ?", arguments: [from]) ?? 0 }
    }
    public func spentSince(_ from: Int64, providerId: Int64) async throws -> Double {
        try await db.pool.read { try Double.fetchOne($0, sql: "SELECT COALESCE(SUM(COALESCE(actualCost, estimatedCost, 0)), 0) FROM expense_record WHERE createdAt >= ? AND providerId = ?", arguments: [from, providerId]) ?? 0 }
    }
    public func budgetFor(_ yearMonth: String) async throws -> MonthlyBudget? { try await db.pool.read { try MonthlyBudget.fetchOne($0, sql: Self.budgetSql, arguments: [yearMonth]) } }
    public func saveBudget(_ budget: MonthlyBudget) async throws { try await db.pool.write { _ = try $0.upsert(budget, key: ["yearMonth"]) } }
    public func providerBudget(_ providerId: Int64) async throws -> ProviderBudget? {
        try await db.pool.read { try ProviderBudget.fetchOne($0, sql: "SELECT * FROM provider_budget WHERE providerId = ?", arguments: [providerId]) }
    }
    public func saveProviderBudget(_ budget: ProviderBudget) async throws { try await db.pool.write { _ = try $0.upsert(budget, key: ["providerId"]) } }
    public func deleteProviderBudget(_ providerId: Int64) async throws {
        try await db.pool.write { try $0.execute(sql: "DELETE FROM provider_budget WHERE providerId = ?", arguments: [providerId]) }
    }
}

public final class SqlActivityRepository: ActivityRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    public func observeActivity(limit: Int) -> Feed<[ActivityEntry]> {
        watch(db) { try ActivityEntry.fetchAll($0, sql: "SELECT * FROM activity_entry ORDER BY id DESC LIMIT ?", arguments: [limit]) }
    }
    public func observeNotices() -> Feed<[AppNotice]> { watch(db) { try AppNotice.fetchAll($0, sql: "SELECT * FROM app_notice WHERE readAt IS NULL ORDER BY id DESC") } }
    public func log(_ title: String, detail: String) async throws {
        try await db.pool.write { _ = try $0.upsert(ActivityEntry(title: title, detail: detail, createdAt: millis()), assignId: true) }
    }
    public func notice(dedupeKey: String, severity: NoticeSeverity, title: String, body: String) async throws -> Bool {
        try await db.pool.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO app_notice (dedupeKey, severity, title, body, createdAt) VALUES (?, ?, ?, ?, ?)",
                           arguments: [dedupeKey, severity.rawValue, title, body, millis()])
            return db.changesCount > 0
        }
    }
    public func dismiss(_ id: Int64) async throws {
        try await db.pool.write { try $0.execute(sql: "UPDATE app_notice SET readAt = ? WHERE id = ?", arguments: [millis(), id]) }
    }
}

public final class SqlVideoRepository: VideoRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    private static let photosSql = "SELECT m.* FROM media_file m JOIN video_project_photo p ON p.mediaId = m.id WHERE p.projectId = ? ORDER BY p.position"
    public func observeAll() -> Feed<[VideoProject]> { watch(db) { try VideoProject.fetchAll($0, sql: "SELECT * FROM video_project ORDER BY updatedAt DESC") } }
    public func observe(_ id: Int64) -> Feed<VideoProject?> { watch(db) { try VideoProject.fetchOne($0, key: id) } }
    public func observePhotos(_ id: Int64) -> Feed<[MediaFile]> { watch(db) { try MediaFile.fetchAll($0, sql: Self.photosSql, arguments: [id]) } }
    public func byId(_ id: Int64) async throws -> VideoProject? { try await db.pool.read { try VideoProject.fetchOne($0, key: id) } }
    public func save(_ project: VideoProject) async throws -> Int64 {
        try await db.pool.write { let rowid = try $0.upsert(project, assignId: true); return project.id != 0 ? project.id : rowid }
    }
    public func delete(_ project: VideoProject) async throws { _ = try await db.pool.write { try $0.execute(sql: "DELETE FROM video_project WHERE id = ?", arguments: [project.id]) } }
    public func photos(_ id: Int64) async throws -> [MediaFile] { try await db.pool.read { try MediaFile.fetchAll($0, sql: Self.photosSql, arguments: [id]) } }
    public func setPhotos(_ id: Int64, mediaIds: [Int64]) async throws {
        try await db.pool.write { db in
            try db.execute(sql: "DELETE FROM video_project_photo WHERE projectId = ?", arguments: [id])
            for (i, m) in mediaIds.enumerated() { try VideoProjectPhoto(projectId: id, mediaId: m, position: i).insert(db) }
        }
    }
}

public final class SqlInstagramRepository: InstagramRepository, @unchecked Sendable {
    let db: NexioDatabase
    public init(_ db: NexioDatabase) { self.db = db }
    public func observeAccount() -> Feed<InstagramAccount?> { watch(db) { try InstagramAccount.fetchOne($0, sql: "SELECT * FROM instagram_account LIMIT 1") } }
    public func observePosts() -> Feed<[InstagramPost]> { watch(db) { try InstagramPost.fetchAll($0, sql: "SELECT * FROM instagram_post ORDER BY id DESC") } }
    public func account() async throws -> InstagramAccount? { try await db.pool.read { try InstagramAccount.fetchOne($0, sql: "SELECT * FROM instagram_account LIMIT 1") } }
    public func saveAccount(_ account: InstagramAccount) async throws { try await db.pool.write { _ = try $0.upsert(account, key: ["igUserId"]) } }
    public func clearAccount() async throws { try await db.pool.write { try $0.execute(sql: "DELETE FROM instagram_account") } }
    public func post(_ id: Int64) async throws -> InstagramPost? { try await db.pool.read { try InstagramPost.fetchOne($0, key: id) } }
    public func byKey(_ key: String) async throws -> InstagramPost? {
        try await db.pool.read { try InstagramPost.fetchOne($0, sql: "SELECT * FROM instagram_post WHERE idempotencyKey = ?", arguments: [key]) }
    }
    public func latestFor(_ contentItemId: Int64) async throws -> InstagramPost? {
        try await db.pool.read { try InstagramPost.fetchOne($0, sql: "SELECT * FROM instagram_post WHERE contentItemId = ? ORDER BY id DESC LIMIT 1", arguments: [contentItemId]) }
    }
    /// A plain INSERT: a second row with the same idempotency key must fail on the unique index, not overwrite.
    public func insert(_ post: InstagramPost) async throws -> Int64 {
        try await db.pool.write { db in
            var p = post; p.id = 0
            let values = try p.databaseDictionary.filter { $0.key != "id" }
            let cols = values.keys.sorted()
            try db.execute(sql: "INSERT INTO instagram_post (\(cols.map { "\"\($0)\"" }.joined(separator: ", "))) VALUES (\(cols.map { _ in "?" }.joined(separator: ", ")))",
                           arguments: StatementArguments(cols.map { values[$0]! }))
            return db.lastInsertedRowID
        }
    }
    public func save(_ post: InstagramPost) async throws { try await db.pool.write { _ = try $0.upsert(post) } }
    public func published(limit: Int) async throws -> [InstagramPost] {
        try await db.pool.read { try InstagramPost.fetchAll($0, sql: "SELECT * FROM instagram_post WHERE state = 'PUBLISHED' AND publishedMediaId IS NOT NULL ORDER BY publishedAt DESC LIMIT ?", arguments: [limit]) }
    }
    public func observeAnalytics(since: Int64) -> Feed<[AnalyticsRecord]> {
        watch(db) { try AnalyticsRecord.fetchAll($0, sql: "SELECT * FROM analytics_record WHERE capturedAt >= ? ORDER BY capturedAt, id", arguments: [since]) }
    }
    public func saveAnalytics(_ records: [AnalyticsRecord]) async throws {
        try await db.pool.write { db in for var r in records { r.id = 0; try db.upsert(r, assignId: true) } }
    }
}
