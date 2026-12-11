import Foundation
import GRDB
import NexioDomain

/// The app's SQLite file. Tables and columns match the Android Room schema (version 2), so a database
/// is readable on either platform. Upgrades go in `migrator`; there is deliberately no destructive
/// fallback, because updates must keep user data.
public final class NexioDatabase: @unchecked Sendable {
    public static let version = 2
    public static let fileName = "nexio.db"
    public let pool: DatabasePool

    public init(path: String) throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        pool = try DatabasePool(path: path, configuration: config)
        try Self.migrator.migrate(pool)
        try pool.write { db in
            try db.execute(sql: "PRAGMA user_version = \(Self.version)")
            // The seven agents always exist, as on Android.
            for role in AgentRole.allCases {
                try db.execute(sql: "INSERT OR IGNORE INTO agent (role, enabled, extraInstructions) VALUES (?, 1, '')", arguments: [role.rawValue])
            }
        }
    }

    /// A consistent copy of the live database in one file (`VACUUM INTO`), taken while the app keeps running.
    public func snapshot(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pool.writeWithoutTransaction { db in try db.execute(sql: "VACUUM INTO ?", arguments: [url.path]) }
    }

    /// Anything SQLite finds wrong with the file: failed integrity checks and broken foreign keys. Empty means sound.
    public func integrityProblems() throws -> [String] {
        try pool.read { db in
            let integrity = try String.fetchAll(db, sql: "PRAGMA integrity_check").filter { $0 != "ok" }
            let keys = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").map { "foreign key: \($0["table"] as String? ?? "?")" }
            return integrity + keys
        }
    }

    /// A throwaway database for tests. `DatabasePool` needs a real file (it uses WAL, which `:memory:` cannot), so this is
    /// a new file in the temporary folder; iOS clears that folder on its own.
    public static func inMemory() throws -> NexioDatabase {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexio-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try NexioDatabase(path: dir.appendingPathComponent(fileName).path)
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v2-baseline") { db in
            for sql in Schema.statements { try db.execute(sql: sql) }
        }
        // Later schema changes: m.registerMigration("v3") { db in ... } and bump `version`.
        return m
    }
}
