import GRDB
import NexioDomain

// Retroactive conformances: the domain types stay free of GRDB.

extension AgentRole: DatabaseValueConvertible {}
extension ProviderType: DatabaseValueConvertible {}
extension TaskStatus: DatabaseValueConvertible {}
extension ContentStatus: DatabaseValueConvertible {}
extension ContentType: DatabaseValueConvertible {}
extension MediaKind: DatabaseValueConvertible {}
extension MediaSource: DatabaseValueConvertible {}
extension VideoMode: DatabaseValueConvertible {}
extension VideoStatus: DatabaseValueConvertible {}
extension VideoTransition: DatabaseValueConvertible {}
extension PublishState: DatabaseValueConvertible {}
extension CostConfidence: DatabaseValueConvertible {}
extension RequestType: DatabaseValueConvertible {}
extension NoticeSeverity: DatabaseValueConvertible {}

extension UserProfile: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "user_profile" } }
extension BrandProfile: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "brand_profile" } }
extension AIProvider: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "ai_provider" } }
extension AIModel: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "ai_model" } }
extension Agent: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "agent" } }
extension AgentTask: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "agent_task" } }
extension ContentPlan: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "content_plan" } }
extension ContentItem: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "content_item" } }
extension ContentItemMedia: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "content_item_media" } }
extension MediaFile: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "media_file" } }
extension VideoProject: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "video_project" } }
extension VideoProjectPhoto: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "video_project_photo" } }
extension InstagramAccount: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "instagram_account" } }
extension InstagramPost: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "instagram_post" } }
extension AnalyticsRecord: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "analytics_record" } }
extension ExpenseRecord: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "expense_record" } }
extension MonthlyBudget: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "monthly_budget" } }
extension ProviderBudget: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "provider_budget" } }
extension AppSetting: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "app_setting" } }
extension ActivityEntry: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "activity_entry" } }
extension AppNotice: FetchableRecord, PersistableRecord, TableRecord { public static var databaseTableName: String { "app_notice" } }

extension Database {
    /// Insert, or update the row with the same key. A zero `id` becomes NULL, so SQLite assigns the next
    /// one (Room's @Upsert). Unlike INSERT OR REPLACE this never deletes the row, so cascades stay quiet.
    @discardableResult
    func upsert<R: PersistableRecord>(_ record: R, key: [String] = ["id"], assignId: Bool = false) throws -> Int64 {
        var values = try record.databaseDictionary
        if assignId, let id = values["id"], id == 0.databaseValue { values["id"] = .null }
        let cols = values.keys.sorted()
        let names = cols.map { "\"\($0)\"" }.joined(separator: ", ")
        let marks = cols.map { _ in "?" }.joined(separator: ", ")
        let updates = cols.filter { !key.contains($0) }.map { "\"\($0)\" = excluded.\"\($0)\"" }.joined(separator: ", ")
        let conflict = key.map { "\"\($0)\"" }.joined(separator: ", ")
        let action = updates.isEmpty ? "DO NOTHING" : "DO UPDATE SET \(updates)"
        try execute(sql: "INSERT INTO \(R.databaseTableName) (\(names)) VALUES (\(marks)) ON CONFLICT(\(conflict)) \(action)",
                    arguments: StatementArguments(cols.map { values[$0]! }))
        return lastInsertedRowID
    }
}

/// A GRDB observation as an AsyncStream; it stops when the consumer does.
func watch<T: Sendable>(_ db: NexioDatabase, _ read: @escaping @Sendable (Database) throws -> T) -> AsyncStream<T> {
    AsyncStream { continuation in
        let task = Task {
            do { for try await value in ValueObservation.tracking(read).values(in: db.pool) { continuation.yield(value) } } catch {}
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}
