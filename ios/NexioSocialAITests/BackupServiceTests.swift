import Testing
import Foundation
import GRDB
import NexioDomain
import NexioStore

@Suite(.serialized) struct BackupServiceTests {
    // MARK: Workspace helpers

    /// A real workspace on disk: a database, media files, some content and a brand profile.
    private struct Workspace {
        let base: URL
        let db: NexioDatabase
        let media: LocalMediaRepository

        init(items: Int = 2, images: Int = 2) async throws {
            base = try tempDirectory()
            db = try NexioDatabase(path: base.appendingPathComponent(NexioDatabase.fileName).path)
            media = try LocalMediaRepository(db, root: base.appendingPathComponent("media"))
            for i in 0..<images {
                _ = try await media.store(bytes: Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 3)) }), kind: .image, mimeType: "image/jpeg", name: "photo\(i).jpg", source: .uploaded)
            }
            let content = SqlContentRepository(db)
            for i in 0..<items { var c = ContentItem(title: "Post \(i)", createdAt: Int64(i), updatedAt: Int64(i)); c.caption = "Caption \(i)"; _ = try await content.save(c) }
            var brand = BrandProfile(); brand.businessName = "Nexio Cafe"
            try await SqlBrandRepository(db).save(brand)
        }

        func service(free: @escaping @Sendable () -> Int64 = { Int64.max }) -> BackupService {
            BackupService(baseDirectory: base, database: db, appVersion: "1.0", freeBytes: free)
        }
        func mediaHashes() throws -> [String: String] { try Self.hashes(of: base) }
        static func hashes(of base: URL) throws -> [String: String] {
            let root = base.appendingPathComponent("media")
            let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            return Dictionary(uniqueKeysWithValues: try files.map { ($0.path.replacingOccurrences(of: root.path, with: ""), try Hashing.sha256(fileAt: $0)) })
        }
        func contentCount() async throws -> Int { try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content_item") ?? 0 } }
    }

    private let password = BackupSecret.password("correct horse battery")
    private let fast = 1_000

    private func backup(_ w: Workspace, secret: BackupSecret? = nil) async throws -> (url: URL, summary: BackupSummary) {
        let url = try tempDirectory().appendingPathComponent("backup.nexiobk")
        let summary = try await w.service().create(secret: secret ?? password, to: url, iterations: fast)
        return (url, summary)
    }

    /// An archive with exactly the entries and manifest given, for testing what restore refuses.
    private func craft(files: [(String, Data)], manifest: BackupManifest?, rawManifest: Data? = nil, secret: BackupSecret? = nil) throws -> URL {
        let dir = try tempDirectory()
        var entries: [(name: String, source: URL)] = []
        for (i, f) in files.enumerated() { let u = dir.appendingPathComponent("f\(i)"); try f.1.write(to: u); entries.append((f.0, u)) }
        if let data = rawManifest ?? manifest.map({ try! JSONEncoder().encode($0) }) { let u = dir.appendingPathComponent("m"); try data.write(to: u); entries.insert((BackupService.manifestName, u), at: 0) }
        let zip = dir.appendingPathComponent("a.zip")
        try ZipWriter.write(entries: entries, to: zip)
        let out = dir.appendingPathComponent("a.nexiobk")
        try BackupCrypto.encrypt(input: zip, output: out, secret: secret ?? password, iterations: fast)
        return out
    }

    /// A real, valid database file to put in crafted archives.
    private func validDatabase() throws -> Data {
        let dir = try tempDirectory(); let db = try NexioDatabase(path: dir.appendingPathComponent("x.db").path)
        let copy = dir.appendingPathComponent("copy.db"); try db.snapshot(to: copy); try? db.pool.close()
        return try Data(contentsOf: copy)
    }

    private func manifest(_ files: [(String, Data)], schema: Int = NexioDatabase.version, format: Int = 1) -> BackupManifest {
        var m = BackupManifest(schemaVersion: schema, appVersion: "t", createdAt: 1, files: files.map { ManifestFile(path: $0.0, size: Int64($0.1.count), sha256: Hashing.sha256($0.1)) })
        m.formatVersion = format
        return m
    }

    private func stage(_ archive: URL, secret: BackupSecret? = nil, into root: URL? = nil) throws -> StagedRestore {
        try BackupService.stage(archive: archive, secret: secret ?? password, into: root ?? tempDirectory().appendingPathComponent("staging"))
    }

    private func expectRefused(_ archive: URL, _ message: String, secret: BackupSecret? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let root = try tempDirectory().appendingPathComponent("staging")
        let error = #expect(throws: BackupException.self, sourceLocation: sourceLocation) { try BackupService.stage(archive: archive, secret: secret ?? password, into: root) }
        #expect(error?.message == message, sourceLocation: sourceLocation)
        #expect(!FileManager.default.fileExists(atPath: root.path) || ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty, "staging is cleaned up", sourceLocation: sourceLocation)
    }

    // MARK: The whole cycle

    @Test func aBackupRestoresOnAnotherWorkspaceWithTheSameDataAndFiles() async throws {
        let source = try await Workspace(items: 3, images: 3)
        let (archive, summary) = try await backup(source)
        #expect(summary.fileCount == 1 + 3 && summary.missingMedia == 0)   // the database + 3 media files

        let target = try await Workspace(items: 1, images: 1)               // already holds different data
        let oldHashes = try target.mediaHashes()
        try? target.db.pool.close()
        let staged = try BackupService.stage(archive: archive, secret: password, into: RestoreJournal.stagingRoot(target.base))
        #expect(staged.contentCount == 3 && staged.mediaCount == 3)
        try RestoreJournal.markReady(staged, baseDirectory: target.base)

        let outcome = try #require(RestoreJournal.applyPending(baseDirectory: target.base))
        #expect(outcome.ok && !outcome.rolledBack && outcome.contentCount == 3)

        let restored = try NexioDatabase(path: target.base.appendingPathComponent(NexioDatabase.fileName).path)
        #expect(try await restored.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content_item") } == 3)
        #expect(try await SqlBrandRepository(restored).get()?.businessName == "Nexio Cafe")
        let restoredHashes = try Workspace.hashes(of: target.base)
        #expect(restoredHashes == (try source.mediaHashes()))                // byte for byte
        // The replaced workspace is kept, not deleted.
        #expect(FileManager.default.fileExists(atPath: target.base.appendingPathComponent("rollback/nexio.db").path))
        #expect(try Workspace.hashes(of: target.base.appendingPathComponent("rollback")) == oldHashes)
        #expect(RestoreJournal.pending(baseDirectory: target.base) == nil && RestoreJournal.lastOutcome(baseDirectory: target.base)?.ok == true)
    }

    @Test func makingABackupChangesNothingInTheLiveWorkspace() async throws {
        let w = try await Workspace(items: 2, images: 2)
        let before = try w.mediaHashes(), countBefore = try await w.contentCount()
        _ = try await backup(w)
        #expect(try w.mediaHashes() == before)
        #expect(try await w.contentCount() == countBefore)
        #expect(try await SqlBrandRepository(w.db).get()?.businessName == "Nexio Cafe")
    }

    @Test func theArchiveIsEncryptedAndNeverContainsThePassphrase() async throws {
        let w = try await Workspace()
        let (url, _) = try await backup(w)
        let bytes = try Data(contentsOf: url)
        #expect(bytes.range(of: Data("correct horse battery".utf8)) == nil)
        #expect(bytes.range(of: Data("Nexio Cafe".utf8)) == nil && bytes.range(of: Data("SQLite format".utf8)) == nil)
        #expect(bytes.prefix(8) == Data("NEXIOBK1".utf8))
    }

    @Test func progressOnlyMovesForwardAndEndsAtOne() async throws {
        let w = try await Workspace()
        let log = ProgressLog()
        _ = try await w.service().create(secret: password, to: try tempDirectory().appendingPathComponent("b"), iterations: fast) { log.add(Int($0 * 100)) }
        #expect(log.values == log.values.sorted() && log.values.last == 100)
    }

    @Test func aMediaRowWithoutItsFileIsLeftOutOfTheCopyOnlyAndStillRestores() async throws {
        let w = try await Workspace(items: 1, images: 3)
        let rows = try await w.db.pool.read { try MediaFile.fetchAll($0, sql: "SELECT * FROM media_file ORDER BY id") }
        try FileManager.default.removeItem(at: w.base.appendingPathComponent("media").appendingPathComponent(rows[1].relativePath))
        let (archive, summary) = try await backup(w)
        #expect(summary.missingMedia == 1)
        #expect(try await w.db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM media_file") } == 3)   // live rows untouched
        let staged = try stage(archive)
        #expect(staged.mediaCount == 2)
    }

    @Test func tooLittleStorageStopsABackupBeforeItWritesAnything() async throws {
        let w = try await Workspace()
        let out = try tempDirectory().appendingPathComponent("b")
        let error = await #expect(throws: BackupException.self) { try await w.service(free: { 1_000 }).create(secret: password, to: out, iterations: fast) }
        #expect(error?.message == Msg.notEnoughStorage())
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Refusals

    @Test func aWrongPasswordIsRefusedAndNothingIsLeftBehind() async throws {
        let (archive, _) = try await backup(try await Workspace())
        try expectRefused(archive, Msg.backupWrongPassword(), secret: .password("wrong"))
    }

    @Test func aChangedByteAnywhereInTheArchiveIsRefused() async throws {
        let (archive, _) = try await backup(try await Workspace())
        var bytes = try Data(contentsOf: archive)
        for offset in [20, bytes.count / 2, bytes.count - 3] {
            var bad = bytes; bad[offset] ^= 0x01
            let f = try tempDirectory().appendingPathComponent("bad-\(offset)"); try bad.write(to: f)
            let root = try tempDirectory().appendingPathComponent("staging")
            #expect(throws: BackupException.self, "byte \(offset)") { try BackupService.stage(archive: f, secret: password, into: root) }
        }
        bytes.removeLast(40)
        let cut = try tempDirectory().appendingPathComponent("cut"); try bytes.write(to: cut)
        #expect(throws: BackupException.self) { try stage(cut) }
    }

    @Test func aFileThatIsNotABackupIsRefused() throws {
        let junk = try tempDirectory().appendingPathComponent("junk"); try Data(repeating: 7, count: 400).write(to: junk)
        try expectRefused(junk, Msg.notNexioBackup())
    }

    @Test func anArchiveWithoutAManifestIsRefused() throws {
        try expectRefused(try craft(files: [("db/nexio.db", try validDatabase())], manifest: nil), Msg.archiveNoManifest())
    }

    @Test func anUnreadableManifestIsRefused() throws {
        try expectRefused(try craft(files: [("db/nexio.db", try validDatabase())], manifest: nil, rawManifest: Data("not json".utf8)), Msg.manifestUnreadable())
    }

    @Test func aNewerFormatOrNewerDatabaseIsRefusedWithoutTouchingAnything() throws {
        let db = try validDatabase(), files = [("db/nexio.db", db)]
        try expectRefused(try craft(files: files, manifest: manifest(files, format: 2)), Msg.backupNewerVersion())
        try expectRefused(try craft(files: files, manifest: manifest(files, schema: NexioDatabase.version + 1)), Msg.dataNewerVersion())
    }

    @Test func aFileWhoseContentDoesNotMatchTheManifestIsRefused() throws {
        let db = try validDatabase()
        var m = manifest([("db/nexio.db", db)]); m.files[0].sha256 = String(repeating: "0", count: 64)
        try expectRefused(try craft(files: [("db/nexio.db", db)], manifest: m), Msg.archiveIntegrityFailed("db/nexio.db"))
        var sized = manifest([("db/nexio.db", db)]); sized.files[0].size += 1
        try expectRefused(try craft(files: [("db/nexio.db", db)], manifest: sized), Msg.archiveFileTooLarge())
    }

    @Test func aFileTheManifestDoesNotListIsRefused() throws {
        let db = try validDatabase()
        try expectRefused(try craft(files: [("db/nexio.db", db), ("media/image/extra.jpg", Data("x".utf8))], manifest: manifest([("db/nexio.db", db)])), Msg.archiveUnexpectedFile())
    }

    @Test func aListedFileThatIsMissingIsRefused() throws {
        let db = try validDatabase()
        let listed = [("db/nexio.db", db), ("media/image/gone.jpg", Data("x".utf8))]
        try expectRefused(try craft(files: [("db/nexio.db", db)], manifest: manifest(listed)), Msg.archiveFilesMissing(1))
    }

    @Test func aManifestWithoutTheDatabaseOrWithDuplicatesIsRefused() throws {
        let other = [("media/image/a.jpg", Data("x".utf8))]
        try expectRefused(try craft(files: other, manifest: manifest(other)), Msg.archiveNoDatabase())
        let db = try validDatabase()
        var dup = manifest([("db/nexio.db", db)]); dup.files.append(dup.files[0])
        try expectRefused(try craft(files: [("db/nexio.db", db)], manifest: dup), Msg.archiveDuplicateFile())
    }

    @Test func aPathTraversalNameIsRefused() throws {
        let db = try validDatabase()
        let files = [("db/nexio.db", db), ("media/../../escape.txt", Data("x".utf8))]
        try expectRefused(try craft(files: files, manifest: manifest(files)), Msg.archiveUnsafeName())
    }

    @Test func aDamagedDatabaseIsRefusedEvenWithAMatchingHash() throws {
        let junk = Data((0..<6000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let files = [("db/nexio.db", junk)]
        let root = try tempDirectory().appendingPathComponent("staging")
        #expect(throws: BackupException.self) { try BackupService.stage(archive: try craft(files: files, manifest: manifest(files)), secret: password, into: root) }
    }

    @Test func aMediaRowPointingAtAFileNotInTheArchiveIsRefused() async throws {
        // The source database lists three images; the archive carries only the database.
        let w = try await Workspace(items: 1, images: 3)
        let copy = try tempDirectory().appendingPathComponent("db.sqlite"); try w.db.snapshot(to: copy)
        let db = try Data(contentsOf: copy)
        try expectRefused(try craft(files: [("db/nexio.db", db)], manifest: manifest([("db/nexio.db", db)])), Msg.databaseIncomplete())
    }

    // MARK: Journal

    @Test func aStagedDatabaseThatBreaksBeforeTheSwapPutsTheOldWorkspaceBack() async throws {
        let source = try await Workspace(items: 3, images: 1)
        let (archive, _) = try await backup(source)
        let target = try await Workspace(items: 1, images: 1)
        let targetHashes = try target.mediaHashes()
        try? target.db.pool.close()
        let staged = try BackupService.stage(archive: archive, secret: password, into: RestoreJournal.stagingRoot(target.base))
        // Something damages the staged database after it was checked (a crash, a full disk, a bad write).
        let payloadDb = RestoreJournal.stagingRoot(target.base).appendingPathComponent(staged.id).appendingPathComponent("payload/db/nexio.db")
        try Data((0..<9000).map { UInt8(truncatingIfNeeded: $0) }).write(to: payloadDb)
        try RestoreJournal.markReady(staged, baseDirectory: target.base)

        let outcome = try #require(RestoreJournal.applyPending(baseDirectory: target.base))

        #expect(!outcome.ok && outcome.rolledBack && outcome.message == Msg.restoreRolledBack())
        let again = try NexioDatabase(path: target.base.appendingPathComponent(NexioDatabase.fileName).path)
        #expect(try await again.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content_item") } == 1)   // the old data is back
        #expect(try target.mediaHashes() == targetHashes)
        #expect(RestoreJournal.pending(baseDirectory: target.base) == nil)
    }

    @Test func nothingHappensWhenNoRestoreIsWaiting() async throws {
        let w = try await Workspace()
        #expect(RestoreJournal.applyPending(baseDirectory: w.base) == nil)
        #expect(try await w.contentCount() == 2)
    }

    @Test func aMarkerWithoutItsStagedFilesFailsCleanlyAndLeavesTheWorkspaceAlone() async throws {
        let w = try await Workspace()
        try RestoreJournal.markReady(StagedRestore(id: "missing", fileCount: 1, mediaCount: 0, contentCount: 0, totalBytes: 1, createdAt: 1), baseDirectory: w.base)
        let outcome = try #require(RestoreJournal.applyPending(baseDirectory: w.base))
        #expect(!outcome.ok && !outcome.rolledBack)
        #expect(try await w.contentCount() == 2)
        #expect(RestoreJournal.pending(baseDirectory: w.base) == nil)
    }

    @Test func cancellingAPendingRestoreDiscardsTheStagedFiles() async throws {
        let source = try await Workspace(); let (archive, _) = try await backup(source)
        let target = try await Workspace()
        let staged = try BackupService.stage(archive: archive, secret: password, into: RestoreJournal.stagingRoot(target.base))
        try RestoreJournal.markReady(staged, baseDirectory: target.base)
        RestoreJournal.cancelPending(baseDirectory: target.base)
        #expect(RestoreJournal.pending(baseDirectory: target.base) == nil)
        #expect(!FileManager.default.fileExists(atPath: RestoreJournal.stagingRoot(target.base).path))
        #expect(RestoreJournal.applyPending(baseDirectory: target.base) == nil)
    }

    @Test func thePreviousWorkspaceCanBeDeletedOnRequest() async throws {
        let source = try await Workspace(); let (archive, _) = try await backup(source)
        let target = try await Workspace(); try? target.db.pool.close()
        let staged = try BackupService.stage(archive: archive, secret: password, into: RestoreJournal.stagingRoot(target.base))
        try RestoreJournal.markReady(staged, baseDirectory: target.base)
        _ = RestoreJournal.applyPending(baseDirectory: target.base)
        #expect(RestoreJournal.previousDataBytes(baseDirectory: target.base) > 0)
        RestoreJournal.deletePreviousData(baseDirectory: target.base)
        #expect(RestoreJournal.previousDataBytes(baseDirectory: target.base) == 0)
    }
}
