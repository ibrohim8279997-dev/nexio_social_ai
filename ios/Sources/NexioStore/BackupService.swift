import Foundation
import GRDB
import NexioDomain

public struct BackupSummary: Sendable, Equatable {
    public var fileCount: Int
    public var totalBytes: Int64
    public var archiveBytes: Int64
    public var missingMedia: Int
}

/// An archive that was decrypted, unpacked, and checked. Nothing here is active yet: it sits in a staging folder until the
/// journal swaps it in on the next launch.
public struct StagedRestore: Codable, Sendable, Equatable {
    public var id: String
    public var fileCount: Int
    public var mediaCount: Int
    public var contentCount: Int
    public var totalBytes: Int64
    public var createdAt: Int64

    public init(id: String, fileCount: Int, mediaCount: Int, contentCount: Int, totalBytes: Int64, createdAt: Int64) {
        self.id = id; self.fileCount = fileCount; self.mediaCount = mediaCount; self.contentCount = contentCount
        self.totalBytes = totalBytes; self.createdAt = createdAt
    }
}

/// Encrypted, versioned backups of the whole workspace: the database and the media files. API keys are not included:
/// they live in the Keychain, which does not travel; they are entered again on the new phone.
public struct BackupService: Sendable {
    public let baseDirectory: URL
    public let database: NexioDatabase
    public let appVersion: String
    public let clock: NexioClock
    public var freeBytes: @Sendable () -> Int64

    public static let manifestName = "manifest.json"
    public static let databaseName = "db/\(NexioDatabase.fileName)"
    private static let maxManifestBytes = 8 << 20

    public init(baseDirectory: URL, database: NexioDatabase, appVersion: String, clock: NexioClock = .system,
                freeBytes: @escaping @Sendable () -> Int64 = BackupService.systemFreeBytes) {
        self.baseDirectory = baseDirectory; self.database = database; self.appVersion = appVersion; self.clock = clock; self.freeBytes = freeBytes
    }

    public static let systemFreeBytes: @Sendable () -> Int64 = {
        (try? URL(fileURLWithPath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }

    /// Names allowed inside an archive: the manifest at the top, and plain paths under `db/` and `media/`.
    public static func archiveSafe(_ name: String) -> Bool { name == manifestName || PathValidator.isSafe(name) }

    // MARK: Create

    /// Writes one encrypted archive to `output`. The live data is only read; nothing in it changes.
    @discardableResult
    public func create(secret: BackupSecret, to output: URL, iterations: Int = BackupCrypto.iterations, progress: (@Sendable (Double) -> Void)? = nil) async throws -> BackupSummary {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let dbCopy = work.appendingPathComponent("db").appendingPathComponent(NexioDatabase.fileName)
        try database.snapshot(to: dbCopy)
        progress?(0.05)

        // Media rows come from the snapshot, so they always match the database copy. A row whose file is gone from the disk is
        // removed from the copy only (never from the live data); otherwise the restored workspace would point at nothing.
        var entries: [(name: String, source: URL)] = [(Self.databaseName, dbCopy)]
        var missingIds: [Int64] = []
        let snap = try DatabaseQueue(path: dbCopy.path)
        let rows = try await snap.read { try MediaFile.fetchAll($0, sql: "SELECT * FROM media_file ORDER BY id") }
        for row in rows {
            let source = baseDirectory.appendingPathComponent("media").appendingPathComponent(row.relativePath)
            guard FileManager.default.fileExists(atPath: source.path) else { missingIds.append(row.id); continue }
            entries.append(("media/\(row.relativePath)", source))
        }
        let toDelete = missingIds
        if !toDelete.isEmpty { try await snap.write { db in for id in toDelete { try db.execute(sql: "DELETE FROM media_file WHERE id = ?", arguments: [id]) } } }
        try snap.close()
        let missing = missingIds.count
        guard entries.allSatisfy({ PathValidator.isSafe($0.name) }) else { throw BackupException(Msg.archiveUnsafeName()) }

        var files: [ManifestFile] = []
        var total: Int64 = 0
        for (i, entry) in entries.enumerated() {
            let size = (try FileManager.default.attributesOfItem(atPath: entry.source.path)[.size] as? Int64) ?? 0
            files.append(ManifestFile(path: entry.name, size: size, sha256: try Hashing.sha256(fileAt: entry.source)))
            total += size
            progress?(0.05 + 0.25 * Double(i + 1) / Double(entries.count))
        }
        if freeBytes() < total * 2 + (16 << 20) { throw BackupException(Msg.notEnoughStorage()) }

        let manifest = BackupManifest(schemaVersion: NexioDatabase.version, appVersion: appVersion, createdAt: clock.now(), files: files)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let manifestFile = work.appendingPathComponent(Self.manifestName)
        try encoder.encode(manifest).write(to: manifestFile)

        let zip = work.appendingPathComponent("archive.zip")
        try ZipWriter.write(entries: [(Self.manifestName, manifestFile)] + entries, to: zip) { written in
            progress?(0.30 + 0.5 * min(Double(written) / Double(max(total, 1)), 1))
        }
        try BackupCrypto.encrypt(input: zip, output: output, secret: secret, iterations: iterations) { done in
            progress?(0.80 + 0.2 * min(Double(done) / Double(max((try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int64) ?? 1, 1)), 1))
        }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
        progress?(1)
        let archiveBytes = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
        return BackupSummary(fileCount: files.count, totalBytes: total, archiveBytes: archiveBytes, missingMedia: missing)
    }

    // MARK: Stage

    /// Decrypts and unpacks an archive into `stagingRoot` and checks all of it before anything can be activated:
    /// authentication, names, the manifest and its version, every file's size and SHA-256, no extra and no missing files,
    /// and that the database opens, is sound, and is not from a newer version of the app.
    public static func stage(archive: URL, secret: BackupSecret, into stagingRoot: URL, freeBytes: @escaping @Sendable () -> Int64 = BackupService.systemFreeBytes,
                             clock: NexioClock = .system, progress: (@Sendable (Double) -> Void)? = nil) throws -> StagedRestore {
        let fm = FileManager.default
        let id = UUID().uuidString
        let folder = stagingRoot.appendingPathComponent(id)
        let payload = folder.appendingPathComponent("payload")
        var ok = false
        defer { if !ok { try? fm.removeItem(at: folder) } }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        // Authenticated decryption: a wrong password and a changed file both fail here.
        let archiveSize = (try fm.attributesOfItem(atPath: archive.path)[.size] as? Int64) ?? 0
        if freeBytes() < archiveSize * 2 + (16 << 20) { throw BackupException(Msg.notEnoughStorage()) }
        let zip = folder.appendingPathComponent("archive.zip")
        try BackupCrypto.decrypt(input: archive, output: zip, secret: secret)
        progress?(0.3)

        let entries: [ZipEntry]
        do { entries = try ZipReader.extract(zip, to: payload, isSafe: archiveSafe, freeBytes: freeBytes) { done in progress?(0.3 + 0.4 * Double(done) / Double(max(archiveSize, 1))) } }
        catch let e as ZipError { throw BackupException(e.errorDescription ?? Msg.backupDamaged()) }
        try? fm.removeItem(at: zip)

        // The manifest.
        let manifestURL = payload.appendingPathComponent(manifestName)
        guard fm.fileExists(atPath: manifestURL.path) else { throw BackupException(Msg.archiveNoManifest()) }
        guard ((try fm.attributesOfItem(atPath: manifestURL.path)[.size] as? Int64) ?? 0) <= Int64(maxManifestBytes) else { throw BackupException(Msg.manifestTooLarge()) }
        guard let manifest = try? JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL)) else { throw BackupException(Msg.manifestUnreadable()) }
        guard manifest.formatVersion <= BackupManifest.formatVersion else { throw BackupException(Msg.backupNewerVersion()) }
        guard manifest.schemaVersion <= NexioDatabase.version else { throw BackupException(Msg.dataNewerVersion()) }

        // What the manifest lists must be exactly what the archive holds.
        let listed = Dictionary(manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        guard listed.count == manifest.files.count else { throw BackupException(Msg.archiveDuplicateFile()) }
        guard listed[databaseName] != nil else { throw BackupException(Msg.archiveNoDatabase()) }
        let present = Set(entries.map(\.name).filter { $0 != manifestName })
        if let extra = present.subtracting(listed.keys).first { _ = extra; throw BackupException(Msg.archiveUnexpectedFile()) }
        let missing = Set(listed.keys).subtracting(present)
        if !missing.isEmpty { throw BackupException(Msg.archiveFilesMissing(missing.count)) }
        for (i, file) in manifest.files.enumerated() {
            guard PathValidator.isSafe(file.path) else { throw BackupException(Msg.archiveUnsafeName()) }
            let url = payload.appendingPathComponent(file.path)
            let size = (try fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
            guard size == file.size else { throw BackupException(Msg.archiveFileTooLarge()) }
            guard try Hashing.sha256(fileAt: url) == file.sha256 else { throw BackupException(Msg.archiveIntegrityFailed(file.path)) }
            progress?(0.7 + 0.2 * Double(i + 1) / Double(max(manifest.files.count, 1)))
        }

        // The database, opened on the staged copy (older ones are migrated forward there, never in the live data).
        let staged: NexioDatabase
        do { staged = try NexioDatabase(path: payload.appendingPathComponent(databaseName).path) } catch { throw BackupException(Msg.databaseCannotOpen()) }
        guard (try? staged.integrityProblems())?.isEmpty == true else { throw BackupException(Msg.databaseDamaged()) }
        let counts = try staged.pool.read { db -> (Int, Int) in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM content_item") ?? 0, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media_file") ?? 0)
        }
        // Every media row must have its file in the archive, or the restored workspace would point at nothing.
        let rows = try staged.pool.read { try MediaFile.fetchAll($0, sql: "SELECT * FROM media_file") }
        if rows.contains(where: { listed["media/\($0.relativePath)"] == nil }) { throw BackupException(Msg.databaseIncomplete()) }
        try? staged.pool.close()

        ok = true
        progress?(1)
        return StagedRestore(id: id, fileCount: manifest.files.count, mediaCount: counts.1, contentCount: counts.0, totalBytes: manifest.totalBytes, createdAt: clock.now())
    }
}

/// Swaps a staged restore in at the next launch, before the database is opened, and puts the old data back if anything fails.
/// Source data is never deleted: the replaced workspace is kept in `rollback` until the owner removes it.
public enum RestoreJournal {
    public struct Outcome: Codable, Sendable, Equatable {
        public var ok: Bool
        public var rolledBack: Bool
        public var message: String?
        public var fileCount: Int
        public var mediaCount: Int
        public var contentCount: Int
        public var at: Int64
    }

    static let marker = "restore-ready.json", result = "restore-result.json", staging = "restore-staging", rollback = "rollback"

    public static func stagingRoot(_ base: URL) -> URL { base.appendingPathComponent(staging) }

    public static func markReady(_ staged: StagedRestore, baseDirectory base: URL) throws {
        let data = try JSONEncoder().encode(staged)
        try data.write(to: base.appendingPathComponent(marker), options: .atomic)
    }

    public static func cancelPending(baseDirectory base: URL) {
        try? FileManager.default.removeItem(at: base.appendingPathComponent(marker))
        try? FileManager.default.removeItem(at: stagingRoot(base))
    }

    public static func pending(baseDirectory base: URL) -> StagedRestore? {
        (try? Data(contentsOf: base.appendingPathComponent(marker))).flatMap { try? JSONDecoder().decode(StagedRestore.self, from: $0) }
    }

    public static func lastOutcome(baseDirectory base: URL) -> Outcome? {
        (try? Data(contentsOf: base.appendingPathComponent(result))).flatMap { try? JSONDecoder().decode(Outcome.self, from: $0) }
    }

    public static func clearOutcome(baseDirectory base: URL) { try? FileManager.default.removeItem(at: base.appendingPathComponent(result)) }

    public static func previousDataBytes(baseDirectory base: URL) -> Int64 {
        var total: Int64 = 0
        let dir = base.appendingPathComponent(rollback)
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
        return total
    }

    public static func deletePreviousData(baseDirectory base: URL) { try? FileManager.default.removeItem(at: base.appendingPathComponent(rollback)) }

    /// Call at launch, before opening the database. Returns nil when nothing was waiting.
    @discardableResult
    public static func applyPending(baseDirectory base: URL, clock: NexioClock = .system) -> Outcome? {
        guard let staged = pending(baseDirectory: base) else { return nil }
        let fm = FileManager.default
        let payload = stagingRoot(base).appendingPathComponent(staged.id).appendingPathComponent("payload")
        func finish(ok: Bool, rolledBack: Bool, message: String?) -> Outcome {
            let outcome = Outcome(ok: ok, rolledBack: rolledBack, message: message, fileCount: staged.fileCount, mediaCount: staged.mediaCount, contentCount: staged.contentCount, at: clock.now())
            if let data = try? JSONEncoder().encode(outcome) { try? data.write(to: base.appendingPathComponent(result), options: .atomic) }
            try? fm.removeItem(at: base.appendingPathComponent(marker))
            try? fm.removeItem(at: stagingRoot(base))
            return outcome
        }
        guard fm.fileExists(atPath: payload.appendingPathComponent(BackupService.databaseName).path) else {
            return finish(ok: false, rolledBack: false, message: Msg.nothingToRestore())
        }
        let old = base.appendingPathComponent(rollback)
        try? fm.removeItem(at: old)
        do { try fm.createDirectory(at: old, withIntermediateDirectories: true) } catch { return finish(ok: false, rolledBack: false, message: Msg.restorePlaceFailed()) }
        let names = [NexioDatabase.fileName, NexioDatabase.fileName + "-wal", NexioDatabase.fileName + "-shm", "media"]

        func putBack() {
            for n in names { try? fm.removeItem(at: base.appendingPathComponent(n)) }
            for n in names where fm.fileExists(atPath: old.appendingPathComponent(n).path) { try? fm.moveItem(at: old.appendingPathComponent(n), to: base.appendingPathComponent(n)) }
        }
        do {
            for n in names where fm.fileExists(atPath: base.appendingPathComponent(n).path) { try fm.moveItem(at: base.appendingPathComponent(n), to: old.appendingPathComponent(n)) }
            try fm.moveItem(at: payload.appendingPathComponent(BackupService.databaseName), to: base.appendingPathComponent(NexioDatabase.fileName))
            let media = payload.appendingPathComponent("media")
            if fm.fileExists(atPath: media.path) { try fm.moveItem(at: media, to: base.appendingPathComponent("media")) }
            else { try fm.createDirectory(at: base.appendingPathComponent("media"), withIntermediateDirectories: true) }
            // The new workspace must open and be sound; otherwise the old one goes back.
            let probe = try NexioDatabase(path: base.appendingPathComponent(NexioDatabase.fileName).path)
            let problems = try probe.integrityProblems()
            try? probe.pool.close()
            if !problems.isEmpty { throw BackupException(Msg.databaseDamaged()) }
        } catch {
            putBack()
            return finish(ok: false, rolledBack: true, message: Msg.restoreRolledBack())
        }
        return finish(ok: true, rolledBack: false, message: nil)
    }
}
