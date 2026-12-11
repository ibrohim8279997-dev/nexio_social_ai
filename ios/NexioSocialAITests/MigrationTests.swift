import Testing
import Foundation
import GRDB
import NexioDomain
import NexioStore

/// Two ends of an in-memory link, standing in for Multipeer Connectivity so the whole protocol can be run in a test.
private final class Loopback: MigrationTransport, @unchecked Sendable {
    let events: AsyncStream<MigrationEvent>
    private let continuation: AsyncStream<MigrationEvent>.Continuation
    private let lock = NSLock()
    private weak var peer: Loopback?
    /// Test hooks for what the radio could do to the file.
    var corruptFiles = false
    var dropBeforeFile = false
    private(set) var sent: [MigrationMessage] = []

    init() {
        var c: AsyncStream<MigrationEvent>.Continuation!
        events = AsyncStream { c = $0 }
        continuation = c
    }
    static func pair() -> (Loopback, Loopback) { let a = Loopback(), b = Loopback(); a.peer = b; b.peer = a; return (a, b) }

    func send(_ message: MigrationMessage) async throws { lock.withLock { sent.append(message) }; peer?.continuation.yield(.message(message)) }
    func sendFile(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if dropBeforeFile { peer?.continuation.yield(.disconnected); return }
        var data = try Data(contentsOf: url)
        progress(Int64(data.count / 2)); progress(Int64(data.count))
        if corruptFiles { data[data.count / 2] ^= 1 }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("recv-\(UUID().uuidString)")
        try data.write(to: copy)
        peer?.continuation.yield(.file(copy))
    }
    func disconnect() { peer?.continuation.yield(.disconnected); continuation.finish() }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { lock.withLock { v } }
    func set() { lock.withLock { v = true } }
}
private final class Phases: @unchecked Sendable {
    private let lock = NSLock(); private var all: [MigrationPhase] = []
    func add(_ p: MigrationPhase) { lock.withLock { all.append(p) } }
    var values: [MigrationPhase] { lock.withLock { all } }
    var codes: [String] { values.compactMap { if case .confirmCode(let c) = $0 { c } else { nil } } }
}

@Suite(.serialized) struct MigrationTests {
    private struct Source {
        let base: URL, db: NexioDatabase
        var service: BackupService { BackupService(baseDirectory: base, database: db, appVersion: "1.0") }
        static func make(items: Int = 3, images: Int = 2) async throws -> Source {
            let base = try tempDirectory()
            let db = try NexioDatabase(path: base.appendingPathComponent(NexioDatabase.fileName).path)
            let media = try LocalMediaRepository(db, root: base.appendingPathComponent("media"))
            for i in 0..<images { _ = try await media.store(bytes: Data((0..<30_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 5)) }), kind: .image, mimeType: "image/jpeg", name: "p\(i).jpg", source: .uploaded) }
            let content = SqlContentRepository(db)
            for i in 0..<items { var c = ContentItem(title: "Post \(i)", createdAt: Int64(i), updatedAt: Int64(i)); c.caption = "c\(i)"; _ = try await content.save(c) }
            return Source(base: base, db: db)
        }
    }

    private func keys() throws -> PairingKeys { try PairingKeys(PairingCode.create(now: NexioClock.system.now())) }

    private struct Outcome { var source: Result<MigrationReport, Error>; var destination: Result<MigrationReport, Error>; var sourcePhases: Phases; var destPhases: Phases }

    private func transfer(_ source: Source, to dest: URL, keys: PairingKeys, sourceAgrees: Bool = true, destAgrees: Bool = true, replace: Bool = true,
                          free: @escaping @Sendable () -> Int64 = { Int64.max }, tweak: (Loopback, Loopback) -> Void = { _, _ in }) async throws -> Outcome {
        let (a, b) = Loopback.pair(); tweak(a, b)
        let sp = Phases(), dp = Phases()
        let src = MigrationSource(service: source.service, keys: keys, deviceName: "Old")
        let dst = MigrationDestination(baseDirectory: dest, keys: keys, deviceName: "New", freeBytes: free)
        async let s: Result<MigrationReport, Error> = { do { return .success(try await src.run(over: a, confirmCode: { _ in sourceAgrees }, progress: { sp.add($0) })) } catch { return .failure(error) } }()
        async let d: Result<MigrationReport, Error> = { do { return .success(try await dst.run(over: b, confirmCode: { _ in destAgrees }, confirmReplace: { _ in replace }, progress: { dp.add($0) })) } catch { return .failure(error) } }()
        return Outcome(source: await s, destination: await d, sourcePhases: sp, destPhases: dp)
    }

    private func message(_ r: Result<MigrationReport, Error>) -> String? {
        if case .failure(let e) = r { return (e as? BackupException)?.message ?? "\(e)" }
        return nil
    }

    // MARK: Keys

    @Test func bothPhonesDeriveTheSameSecretsAndTheSameCodeInEitherOrder() throws {
        let code = PairingCode.create(now: 0)
        let a = try PairingKeys(code), b = try PairingKeys(code)
        #expect(a.transferKey == b.transferKey && a.transferKey.count == 32)
        #expect(a.matchingCode(nonceA: "aa", nonceB: "bb") == b.matchingCode(nonceA: "bb", nonceB: "aa"))
        let digits = a.matchingCode(nonceA: "aa", nonceB: "bb")
        #expect(digits.count == 6 && digits.allSatisfy(\.isNumber))
        #expect(a.matchingCode(nonceA: "aa", nonceB: "bb") != a.matchingCode(nonceA: "aa", nonceB: "bc"))   // a different peer nonce changes it
    }

    @Test func aDifferentQrKeyGivesADifferentCodeKeyAndInviteProof() throws {
        let a = try PairingKeys(PairingCode.create(now: 0)), other = try PairingKeys(PairingCode.create(now: 0))
        #expect(a.transferKey != other.transferKey)
        #expect(a.matchingCode(nonceA: "x", nonceB: "y") != other.matchingCode(nonceA: "x", nonceB: "y"))
        let proof = a.inviteProof(deviceName: "New")
        #expect(a.verifyInvite(deviceName: "New", proof: proof))
        #expect(!a.verifyInvite(deviceName: "Other phone", proof: proof))    // the proof is for this name only
        #expect(!other.verifyInvite(deviceName: "New", proof: proof))        // and for this QR code only
        #expect(!a.verifyInvite(deviceName: "New", proof: ""))
    }

    @Test func aMalformedKeyIsRefused() {
        var code = PairingCode.create(now: 0); code.key = Data([1, 2, 3]).base64EncodedString()
        #expect(throws: BackupException.self) { try PairingKeys(code) }
    }

    // MARK: The whole transfer

    @Test func theDataArrivesCompleteAndTheSourceIsUntouched() async throws {
        let source = try await Source.make(items: 4, images: 3)
        let dest = try tempDirectory()
        let before = source.service.baseDirectory.appendingPathComponent("media")
        let out = try await transfer(source, to: dest, keys: try keys())
        #expect(message(out.source) == nil && message(out.destination) == nil)
        #expect(try out.source.get().ok && out.destination.get().fileCount == 4)       // database + 3 media files
        #expect(out.sourcePhases.codes.count == 1 && out.sourcePhases.codes == out.destPhases.codes)   // both screens showed the same code

        let pending = try #require(RestoreJournal.pending(baseDirectory: dest))
        #expect(pending.contentCount == 4 && pending.mediaCount == 3)
        let outcome = try #require(RestoreJournal.applyPending(baseDirectory: dest))
        #expect(outcome.ok)
        let moved = try NexioDatabase(path: dest.appendingPathComponent(NexioDatabase.fileName).path)
        #expect(try await moved.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content_item") } == 4)
        #expect(try await source.db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM content_item") } == 4)   // nothing removed from the source
        #expect(FileManager.default.fileExists(atPath: before.path))
    }

    @Test func progressReportsBytesAndEndsComplete() async throws {
        let out = try await transfer(try await Source.make(), to: try tempDirectory(), keys: try keys())
        let sent = out.sourcePhases.values.compactMap { if case .transferring(let s, let t) = $0 { (s, t) } else { nil } }
        #expect(sent.count >= 3 && sent.first?.0 == 0 && sent.last?.0 == sent.last?.1)
        #expect(sent.map(\.0) == sent.map(\.0).sorted())
    }

    @Test func theTransferNeverCarriesTheSecretsInItsMessages() async throws {
        let k = PairingCode.create(now: 0), keys = try PairingKeys(k)
        let (a, b) = Loopback.pair()
        let source = try await Source.make(items: 1, images: 1)
        let src = MigrationSource(service: source.service, keys: keys, deviceName: "Old")
        let dst = MigrationDestination(baseDirectory: try tempDirectory(), keys: keys, deviceName: "New")
        async let s: Void = { _ = try? await src.run(over: a, confirmCode: { _ in true }, progress: { _ in }) }()
        async let d: Void = { _ = try? await dst.run(over: b, confirmCode: { _ in true }, confirmReplace: { _ in true }, progress: { _ in }) }()
        _ = await (s, d)
        let wire = (a.sent + b.sent).map { String(decoding: (try? JSONEncoder().encode($0)) ?? Data(), as: UTF8.self) }.joined()
        #expect(!wire.contains(k.key) && !wire.contains(k.session))
        #expect(!wire.contains(Hashing.hex(Array(keys.transferKey))))
    }

    // MARK: Refusals

    @Test func ifTheCodesDoNotMatchNothingIsSent() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), destAgrees: false)
        #expect(message(out.source) != nil && message(out.destination) != nil)
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
        #expect(!out.sourcePhases.values.contains { if case .transferring = $0 { true } else { false } })
    }

    @Test func ifTheSourceOwnerRejectsTheCodeTheDestinationStops() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), sourceAgrees: false)
        #expect(message(out.destination) != nil && RestoreJournal.pending(baseDirectory: dest) == nil)
    }

    @Test func ifTheNewPhoneOwnerDoesNotAgreeToReplaceNothingIsChanged() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), replace: false)
        #expect(message(out.source) != nil && message(out.destination) != nil)
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
        #expect(!out.sourcePhases.values.contains { if case .transferring = $0 { true } else { false } })
    }

    @Test func aPhoneWithTooLittleSpaceDeclinesBeforeAnythingIsSent() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), free: { 1_000 })
        #expect(message(out.destination) == Msg.notEnoughStorage() && message(out.source) == Msg.notEnoughStorage())
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
    }

    @Test func aChangedByteInTransitIsCaughtAndNothingIsStaged() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), tweak: { a, _ in a.corruptFiles = true })
        #expect(message(out.destination) != nil && message(out.source) != nil)
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
        #expect(!FileManager.default.fileExists(atPath: RestoreJournal.stagingRoot(dest).path) || ((try? FileManager.default.contentsOfDirectory(atPath: RestoreJournal.stagingRoot(dest).path)) ?? []).isEmpty)
    }

    @Test func aConnectionThatDropsBeforeTheFileFailsCleanly() async throws {
        let dest = try tempDirectory()
        let out = try await transfer(try await Source.make(), to: dest, keys: try keys(), tweak: { a, _ in a.dropBeforeFile = true })
        #expect(message(out.destination) != nil && RestoreJournal.pending(baseDirectory: dest) == nil)
    }

    @Test func aPhoneWithADifferentQrKeyCannotReadTheArchive() async throws {
        // Same protocol, but the two phones scanned different codes: the transfer key differs, so staging must refuse it.
        let source = try await Source.make()
        let dest = try tempDirectory()
        let (a, b) = Loopback.pair()
        let src = MigrationSource(service: source.service, keys: try keys(), deviceName: "Old")
        let dst = MigrationDestination(baseDirectory: dest, keys: try keys(), deviceName: "New")
        async let s: Result<MigrationReport, Error> = { do { return .success(try await src.run(over: a, confirmCode: { _ in true }, progress: { _ in })) } catch { return .failure(error) } }()
        async let d: Result<MigrationReport, Error> = { do { return .success(try await dst.run(over: b, confirmCode: { _ in true }, confirmReplace: { _ in true }, progress: { _ in })) } catch { return .failure(error) } }()
        let (rs, rd) = await (s, d)
        #expect(message(rd) != nil && message(rs) != nil)
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
    }

    @Test func cancellingStopsTheTransferAndLeavesTheDestinationUntouched() async throws {
        let source = try await Source.make()
        let dest = try tempDirectory()
        let (a, b) = Loopback.pair()
        let keys = try keys()
        let src = MigrationSource(service: source.service, keys: keys, deviceName: "Old")
        let dst = MigrationDestination(baseDirectory: dest, keys: keys, deviceName: "New")
        let asked = Flag()
        let task = Task { try await dst.run(over: b, confirmCode: { _ in asked.set(); try? await Task.sleep(for: .seconds(30)); return true }, confirmReplace: { _ in true }, progress: { _ in }) }
        let other = Task { try await src.run(over: a, confirmCode: { _ in true }, progress: { _ in }) }
        while !asked.value { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        await #expect(throws: (any Error).self) { try await other.value }
        #expect(RestoreJournal.pending(baseDirectory: dest) == nil)
    }
}
