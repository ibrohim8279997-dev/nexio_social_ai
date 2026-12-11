import Testing
import Foundation
import NexioDomain

struct BackupCryptoTests {
    /// Few KDF iterations keep the tests fast; the file records the count, so decrypt does not need to be told.
    private let fast = 1_000

    private func roundTrip(_ plain: Data, secret: BackupSecret = .password("correct horse")) throws -> (encrypted: URL, decrypted: Data) {
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in.bin"), enc = dir.appendingPathComponent("out.nxb"), dec = dir.appendingPathComponent("back.bin")
        try plain.write(to: input)
        try BackupCrypto.encrypt(input: input, output: enc, secret: secret, iterations: fast)
        try BackupCrypto.decrypt(input: enc, output: dec, secret: secret)
        return (enc, try Data(contentsOf: dec))
    }

    private func randomData(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }

    @Test(arguments: [0, 1, 1000, (1 << 20) - 1, 1 << 20, (1 << 20) + 1, 2 << 20, 2_600_000])
    func roundTripsAcrossChunkBoundaries(_ size: Int) throws {
        // Empty input, exact chunk multiples and off-by-one sizes are where a STREAM "last chunk" flag goes wrong.
        let plain = randomData(size)
        #expect(try roundTrip(plain).decrypted == plain)
    }

    @Test func rawKeyRoundTripAndWrongKey() throws {
        let key = randomData(32), other = randomData(32), plain = randomData(5000)
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in"), enc = dir.appendingPathComponent("enc"), dec = dir.appendingPathComponent("dec")
        try plain.write(to: input)
        try BackupCrypto.encrypt(input: input, output: enc, secret: .rawKey(key))
        try BackupCrypto.decrypt(input: enc, output: dec, secret: .rawKey(key))
        #expect(try Data(contentsOf: dec) == plain)
        #expect(throws: BackupException.self) { try BackupCrypto.decrypt(input: enc, output: dir.appendingPathComponent("x"), secret: .rawKey(other)) }
    }

    @Test func wrongPasswordFailsAndLooksLikeADamagedFile() throws {
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in"), enc = dir.appendingPathComponent("enc")
        try randomData(3000).write(to: input)
        try BackupCrypto.encrypt(input: input, output: enc, secret: .password("right"), iterations: fast)
        let error = #expect(throws: BackupException.self) { try BackupCrypto.decrypt(input: enc, output: dir.appendingPathComponent("o"), secret: .password("wrong")) }
        #expect(error?.message == Msg.backupWrongPassword())   // same message either way, by design
    }

    @Test func thePasswordNeverAppearsInTheFile() throws {
        let password = "S3cret-passphrase-123"
        let (encrypted, _) = try roundTrip(Data("hello world".utf8), secret: .password(password))
        let bytes = try Data(contentsOf: encrypted)
        #expect(bytes.range(of: Data(password.utf8)) == nil)
        #expect(bytes.range(of: Data("hello world".utf8)) == nil)   // and the content is not stored in the clear
    }

    @Test func anyChangedByteIsDetected() throws {
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in"), enc = dir.appendingPathComponent("enc")
        try randomData(4000).write(to: input)
        try BackupCrypto.encrypt(input: input, output: enc, secret: .password("pw"), iterations: fast)
        let original = try Data(contentsOf: enc)

        // Header (salt, iteration count) and body both: every flip must fail authentication, none may decrypt to garbage.
        for offset in [9, 10, 13, 14, 20, 30, 40, original.count / 2, original.count - 1] {
            var bad = original
            bad[offset] ^= 0x01
            let file = dir.appendingPathComponent("bad-\(offset)")
            try bad.write(to: file)
            #expect(throws: BackupException.self, "flipping byte \(offset)") {
                try BackupCrypto.decrypt(input: file, output: dir.appendingPathComponent("o-\(offset)"), secret: .password("pw"))
            }
        }
    }

    @Test func truncatedFilesAreRejected() throws {
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in"), enc = dir.appendingPathComponent("enc")
        try randomData((1 << 20) + 500).write(to: input)    // two chunks
        try BackupCrypto.encrypt(input: input, output: enc, secret: .password("pw"), iterations: fast)
        let original = try Data(contentsOf: enc)

        for cut in [1, 16, 100, 600_000] {
            let file = dir.appendingPathComponent("cut-\(cut)")
            try original.dropLast(cut).write(to: file)
            #expect(throws: BackupException.self, "cut \(cut) bytes") {
                try BackupCrypto.decrypt(input: file, output: dir.appendingPathComponent("o-\(cut)"), secret: .password("pw"))
            }
        }
    }

    @Test func filesThatAreNotBackupsAreRefused() throws {
        let dir = try tempDirectory()
        let junk = dir.appendingPathComponent("junk")
        try randomData(200).write(to: junk)
        let error = #expect(throws: BackupException.self) { try BackupCrypto.decrypt(input: junk, output: dir.appendingPathComponent("o"), secret: .password("pw")) }
        #expect(error?.message == Msg.notNexioBackup())
    }

    @Test func absurdIterationCountsInAHeaderAreRefusedNotRun() throws {
        let dir = try tempDirectory()
        let input = dir.appendingPathComponent("in"), enc = dir.appendingPathComponent("enc")
        try randomData(100).write(to: input)
        try BackupCrypto.encrypt(input: input, output: enc, secret: .password("pw"), iterations: fast)
        var bytes = try Data(contentsOf: enc)
        bytes.replaceSubrange(10..<14, with: [0xFF, 0xFF, 0xFF, 0xFF])   // ~4 billion PBKDF2 rounds would hang the app
        let file = dir.appendingPathComponent("huge")
        try bytes.write(to: file)
        #expect(throws: BackupException.self) { try BackupCrypto.decrypt(input: file, output: dir.appendingPathComponent("o"), secret: .password("pw")) }
    }
}

struct PathValidatorTests {
    @Test(arguments: ["db/nexio.db", "media/a.jpg", "media/sub/photo-1_final.png", "db/nexio.db-wal"])
    func acceptsPlainPathsUnderKnownFolders(_ path: String) { #expect(PathValidator.isSafe(path)) }

    @Test(arguments: ["", "../x", "db/../../etc/passwd", "/etc/passwd", "media//a.jpg", "other/file", "db", "media/", "db/a b", "db/é.txt",
                      "media/./a", "media/..", "db/a\u{0}b", "media/a;rm", "C:\\x", String(repeating: "a", count: 600)])
    func rejectsTraversalAbsoluteAndOddNames(_ path: String) { #expect(!PathValidator.isSafe(path)) }

    @Test func resolveStaysInsideTheRoot() throws {
        let root = try tempDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("media"), withIntermediateDirectories: true)
        let url = try PathValidator.resolve(root: root, path: "media/a.jpg")
        #expect(url.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"))
        #expect(throws: BackupException.self) { try PathValidator.resolve(root: root, path: "../escape") }
    }

    @Test func aSymlinkInsideTheRootCannotPointOutside() throws {
        let root = try tempDirectory(), outside = try tempDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("media"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("media/link"), withDestinationURL: outside)
        #expect(throws: BackupException.self) { try PathValidator.resolve(root: root, path: "media/link/stolen.txt") }
    }
}

struct PairingCodeTests {
    @Test func freshCodeParsesAndCarriesOnlySessionKeyAndExpiry() throws {
        let now: Int64 = 1_000_000
        let code = PairingCode.create(now: now)
        let parsed = try PairingCode.parse(code.encode(), now: now + 1)
        #expect(parsed == code)
        #expect(parsed.keyBytes?.count == 32)
        #expect(parsed.expiresAt == now + PairingCode.lifetimeMillis)

        let json = String(code.encode().dropFirst("NEXIOPAIR:".count))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["version", "session", "key", "expiresAt"])   // no tokens, passwords or data in the QR
    }

    @Test func expiredCodesAreRefused() throws {
        let code = PairingCode.create(now: 0)
        #expect(throws: BackupException.self) { try PairingCode.parse(code.encode(), now: code.expiresAt) }
        #expect(throws: BackupException.self) { try PairingCode.parse(code.encode(), now: code.expiresAt + 1) }
    }

    @Test func malformedCodesAreRefused() throws {
        let now: Int64 = 5
        #expect(throws: BackupException.self) { try PairingCode.parse("hello", now: now) }
        #expect(throws: BackupException.self) { try PairingCode.parse("NEXIOPAIR:not json", now: now) }
        var short = PairingCode.create(now: now)
        short.key = Data(repeating: 1, count: 8).base64EncodedString()       // key of the wrong length
        #expect(throws: BackupException.self) { try PairingCode.parse(short.encode(), now: now) }
        var oddSession = PairingCode.create(now: now)
        oddSession.session = "../../zz"
        #expect(throws: BackupException.self) { try PairingCode.parse(oddSession.encode(), now: now) }
    }

    @Test func eachCodeIsDifferent() {
        #expect(PairingCode.create(now: 0).key != PairingCode.create(now: 0).key)
    }
}
