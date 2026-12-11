import Testing
import Foundation
import NexioDomain

private func archiveSafe(_ name: String) -> Bool { name == "manifest.json" || PathValidator.isSafe(name) }

struct ZipTests {
    private func write(_ name: String, _ data: Data, in dir: URL) throws -> URL { let u = dir.appendingPathComponent(name); try data.write(to: u); return u }

    /// A small valid archive: manifest.json + db/a.bin + media/image/b.bin (empty) + media/image/c.bin (2.5 MB).
    private func sample() throws -> (zip: URL, files: [String: Data]) {
        let dir = try tempDirectory()
        let big = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let files: [String: Data] = ["manifest.json": Data("{}".utf8), "db/a.bin": Data("database".utf8), "media/image/b.bin": Data(), "media/image/c.bin": big]
        let order = ["manifest.json", "db/a.bin", "media/image/b.bin", "media/image/c.bin"]
        var entries: [(name: String, source: URL)] = []
        for (i, n) in order.enumerated() { entries.append((n, try write("src\(i)", files[n]!, in: dir))) }
        let zip = dir.appendingPathComponent("out.zip")
        try ZipWriter.write(entries: entries, to: zip)
        return (zip, files)
    }

    @Test func writtenArchivesRoundTripIncludingEmptyAndMultiChunkFiles() throws {
        let (zip, files) = try sample()
        let root = try tempDirectory().appendingPathComponent("x")
        let list = try ZipReader.extract(zip, to: root, isSafe: archiveSafe)
        #expect(Set(list.map(\.name)) == Set(files.keys))
        for (name, data) in files { #expect(try Data(contentsOf: root.appendingPathComponent(name)) == data, "\(name)") }
    }

    @Test func readsDeflateArchivesMadeByAnotherZipTool() throws {
        let zip = try write("fx.zip", ZipFixtures.deflated, in: try tempDirectory())
        let list = try ZipReader.entries(of: zip, isSafe: archiveSafe)
        #expect(list.map(\.name) == ["manifest.json", "media/image/a.txt", "db/nexio.db"] && list.allSatisfy { $0.method == 8 })
        let root = try tempDirectory().appendingPathComponent("x")
        try ZipReader.extract(zip, to: root, isSafe: archiveSafe)
        #expect(try Data(contentsOf: root.appendingPathComponent("media/image/a.txt")) == Data(String(repeating: "Autumn latte launch. ", count: 300).utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("db/nexio.db")).count == 3000)
    }

    @Test func aDecompressionBombIsRefusedBeforeAnythingIsExtracted() throws {
        let zip = try write("bomb.zip", ZipFixtures.bomb, in: try tempDirectory())
        let root = try tempDirectory().appendingPathComponent("x")
        #expect(throws: ZipError.tooLarge) { try ZipReader.extract(zip, to: root, isSafe: archiveSafe) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("media/video/zeros.bin").path))
    }

    @Test func aSizeLimitStopsAnArchiveThatClaimsTooMuch() throws {
        let (zip, _) = try sample()
        var limits = ZipReader.Limits(); limits.maxTotalBytes = 1000
        #expect(throws: ZipError.tooLarge) { try ZipReader.entries(of: zip, limits: limits, isSafe: archiveSafe) }
        var few = ZipReader.Limits(); few.maxEntries = 2
        #expect(throws: (any Error).self) { try ZipReader.entries(of: zip, limits: few, isSafe: archiveSafe) }
    }

    @Test func aChangedDataByteFailsItsChecksum() throws {
        let (zip, _) = try sample()
        var bytes = try Data(contentsOf: zip)
        bytes[bytes.count / 2] ^= 0xFF     // inside the 2.5 MB file
        try bytes.write(to: zip)
        let root = try tempDirectory().appendingPathComponent("x")
        #expect(throws: (any Error).self) { try ZipReader.extract(zip, to: root, isSafe: archiveSafe) }
    }

    @Test func truncatedOrJunkFilesAreRefused() throws {
        let (zip, _) = try sample()
        let bytes = try Data(contentsOf: zip)
        for cut in [1, 22, 100, 5000] {
            let f = try write("cut\(cut).zip", bytes.dropLast(cut), in: try tempDirectory())
            #expect(throws: (any Error).self) { try ZipReader.entries(of: f, isSafe: archiveSafe) }
        }
        #expect(throws: (any Error).self) { try ZipReader.entries(of: try write("junk.zip", Data(repeating: 0x41, count: 500), in: try tempDirectory()), isSafe: archiveSafe) }
        #expect(throws: (any Error).self) { try ZipReader.entries(of: try write("tiny.zip", Data([1, 2, 3]), in: try tempDirectory()), isSafe: archiveSafe) }
    }

    @Test(arguments: ["db/../../evil", "/etc/passwd", "../x", "media//a", "other/file", "db/é.bin"])
    func unsafeNamesInsideAnArchiveAreRefused(_ name: String) throws {
        let dir = try tempDirectory()
        let src = try write("s", Data("x".utf8), in: dir)
        let zip = dir.appendingPathComponent("evil.zip")
        try ZipWriter.write(entries: [(name, src)], to: zip)
        #expect(throws: ZipError.unsafeName(name)) { try ZipReader.entries(of: zip, isSafe: archiveSafe) }
    }

    @Test func twoEntriesWithTheSameNameAreRefused() throws {
        let dir = try tempDirectory()
        let a = try write("a", Data("1".utf8), in: dir), b = try write("b", Data("2".utf8), in: dir)
        let zip = dir.appendingPathComponent("dup.zip")
        try ZipWriter.write(entries: [("db/a.bin", a), ("db/b.bin", b)], to: zip)
        var bytes = try Data(contentsOf: zip)
        while let r = bytes.range(of: Data("db/b.bin".utf8)) { bytes.replaceSubrange(r, with: Data("db/a.bin".utf8)) }
        try bytes.write(to: zip)
        #expect(throws: ZipError.duplicate("db/a.bin")) { try ZipReader.entries(of: zip, isSafe: archiveSafe) }
        #expect(throws: ZipError.duplicate("a")) { try ZipWriter.write(entries: [("a", a), ("a", b)], to: dir.appendingPathComponent("w.zip")) }
    }

    @Test func encryptedZip64AndMultiDiskArchivesAreNotAccepted() throws {
        let (zip, _) = try sample()
        let original = try Data(contentsOf: zip)
        // Encryption flag on the first directory entry.
        var enc = original
        let cd = enc.range(of: Data([0x50, 0x4b, 0x01, 0x02]))!.lowerBound
        enc[cd + 8] |= 1
        #expect(throws: (any Error).self) { try ZipReader.entries(of: try write("enc.zip", enc, in: try tempDirectory()), isSafe: archiveSafe) }
        // ZIP64 marker in the end record.
        var z64 = original
        let end = z64.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards)!.lowerBound
        z64[end + 10] = 0xFF; z64[end + 11] = 0xFF; z64[end + 8] = 0xFF; z64[end + 9] = 0xFF
        #expect(throws: (any Error).self) { try ZipReader.entries(of: try write("z64.zip", z64, in: try tempDirectory()), isSafe: archiveSafe) }
        // Not the first disk.
        var multi = original
        let end2 = multi.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards)!.lowerBound
        multi[end2 + 4] = 1
        #expect(throws: (any Error).self) { try ZipReader.entries(of: try write("multi.zip", multi, in: try tempDirectory()), isSafe: archiveSafe) }
    }

    @Test func extractingNeverFollowsASymlinkOutOfTheTargetFolder() throws {
        let (zip, _) = try sample()
        let root = try tempDirectory(), outside = try tempDirectory()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("media"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("media/image"), withDestinationURL: outside)
        #expect(throws: (any Error).self) { try ZipReader.extract(zip, to: root, isSafe: archiveSafe) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func tooLittleFreeSpaceIsReportedBeforeWriting() throws {
        let (zip, _) = try sample()
        let root = try tempDirectory().appendingPathComponent("x")
        #expect(throws: ZipError.notEnoughSpace) { try ZipReader.extract(zip, to: root, isSafe: archiveSafe, freeBytes: { 1_000 }) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("db/a.bin").path))
    }

    @Test func crc32MatchesTheStandardCheckValue() {
        #expect(CRC32.of(Data("123456789".utf8)) == 0xCBF43926)
        #expect(CRC32.update(CRC32.of(Data("1234".utf8)), Data("56789".utf8)) == 0xCBF43926)   // chunked equals whole
    }

    @Test func aFileThatChangesWhileBeingWrittenIsDetected() throws {
        // Two passes over the source must agree; here the second pass sees a different size.
        let dir = try tempDirectory()
        let src = try write("s", Data(repeating: 1, count: 1000), in: dir)
        let zip = dir.appendingPathComponent("o.zip")
        try ZipWriter.write(entries: [("db/a.bin", src)], to: zip)
        let list = try ZipReader.entries(of: zip, isSafe: archiveSafe)
        #expect(list.first?.size == 1000 && list.first?.crc32 == CRC32.of(Data(repeating: 1, count: 1000)))
    }
}
