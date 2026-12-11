import Foundation
import Compression

/// A small, strict ZIP implementation for backups.
///
/// Writing stores files without compression (photos and videos are already compressed, and a stored entry cannot be a
/// decompression bomb). Reading accepts stored and deflate entries, and refuses everything else: encrypted entries, ZIP64,
/// multi-disk archives, entries that overlap, names that are not safe, duplicate names, and sizes that do not add up.
/// Every extracted file is checked against its CRC-32 and its declared size.
public enum ZipError: Error, Equatable, LocalizedError {
    case malformed(String), unsupported(String), unsafeName(String), duplicate(String), tooLarge, crcMismatch(String), notEnoughSpace
    public var errorDescription: String? {
        switch self {
        case .malformed: Msg.backupDamaged()
        case .unsupported: Msg.backupNewerVersion()
        case .unsafeName: Msg.archiveUnsafeName()
        case .duplicate: Msg.archiveDuplicateFile()
        case .tooLarge: Msg.archiveFileTooLarge()
        case .crcMismatch(let name): Msg.archiveIntegrityFailed(name)
        case .notEnoughSpace: Msg.notEnoughStorage()
        }
    }
}

public struct ZipEntry: Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var compressedSize: Int64
    public var crc32: UInt32
    public var method: UInt16
    var headerOffset: Int64
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i); for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }; return c
    }
    public static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = ~crc
        data.withUnsafeBytes { buf in for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
        return ~c
    }
    public static func of(_ data: Data) -> UInt32 { update(0, data) }
}

public enum ZipWriter {
    private static let chunk = 1 << 20

    /// Writes `entries` (archive name, source file) into one ZIP. Sources are read twice (once for the CRC, once to copy), so
    /// they must not change meanwhile; backups write from a private snapshot.
    public static func write(entries: [(name: String, source: URL)], to output: URL, progress: ((Int64) -> Void)? = nil) throws {
        guard entries.count <= 65_534 else { throw ZipError.unsupported("too many entries") }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }
        var central = Data(), offset: Int64 = 0, written: Int64 = 0
        var seen = Set<String>()
        for (name, source) in entries {
            guard seen.insert(name).inserted else { throw ZipError.duplicate(name) }
            let nameBytes = Data(name.utf8)
            guard nameBytes.count <= 0xFFFF else { throw ZipError.unsafeName(name) }
            let (crc, size) = try measure(source)
            guard size < 0xFFFF_FFFF, offset < 0xFFFF_FFFF else { throw ZipError.unsupported("file over 4 GB") }

            var local = Data()
            local.le(UInt32(0x04034b50)); local.le(UInt16(20)); local.le(UInt16(0x0800)); local.le(UInt16(0)); local.le(UInt16(0)); local.le(UInt16(0x21))
            local.le(crc); local.le(UInt32(size)); local.le(UInt32(size)); local.le(UInt16(nameBytes.count)); local.le(UInt16(0)); local.append(nameBytes)
            try out.write(contentsOf: local)

            let src = try FileHandle(forReadingFrom: source)
            var copied: Int64 = 0, check: UInt32 = 0
            while let part = try src.read(upToCount: chunk), !part.isEmpty {
                check = CRC32.update(check, part); copied += Int64(part.count)
                try out.write(contentsOf: part); written += Int64(part.count); progress?(written)
            }
            try? src.close()
            guard copied == size, check == crc else { throw ZipError.malformed("\(name) changed while it was being written") }

            central.le(UInt32(0x02014b50)); central.le(UInt16(20)); central.le(UInt16(20)); central.le(UInt16(0x0800)); central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt16(0x21))
            central.le(crc); central.le(UInt32(size)); central.le(UInt32(size)); central.le(UInt16(nameBytes.count)); central.le(UInt16(0)); central.le(UInt16(0))
            central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt32(0)); central.le(UInt32(offset)); central.append(nameBytes)
            offset += Int64(local.count) + size
        }
        guard offset < 0xFFFF_FFFF, central.count < 0xFFFF_FFFF else { throw ZipError.unsupported("archive over 4 GB") }
        try out.write(contentsOf: central)
        var end = Data()
        end.le(UInt32(0x06054b50)); end.le(UInt16(0)); end.le(UInt16(0)); end.le(UInt16(entries.count)); end.le(UInt16(entries.count))
        end.le(UInt32(central.count)); end.le(UInt32(offset)); end.le(UInt16(0))
        try out.write(contentsOf: end)
    }

    private static func measure(_ url: URL) throws -> (UInt32, Int64) {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var crc: UInt32 = 0, size: Int64 = 0
        while let part = try h.read(upToCount: chunk), !part.isEmpty { crc = CRC32.update(crc, part); size += Int64(part.count) }
        return (crc, size)
    }
}

public enum ZipReader {
    public struct Limits: Sendable {
        public var maxEntries = 100_000
        public var maxTotalBytes: Int64 = 64 << 30
        /// Deflate can expand data enormously; an entry that expands more than this is refused.
        public var maxRatio: Int64 = 200
        public init() {}
    }

    private static let chunk = 1 << 20

    /// Reads the table of contents without extracting anything. Every entry is checked here, so a bad archive is refused up front.
    public static func entries(of url: URL, limits: Limits = Limits(), isSafe: (String) -> Bool = PathValidator.isSafe) throws -> [ZipEntry] {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let fileSize = Int64(try handle.seekToEnd())
        guard fileSize >= 22 else { throw ZipError.malformed("too small") }
        let tailLength = Int(min(fileSize, 22 + 65_535))
        try handle.seek(toOffset: UInt64(fileSize) - UInt64(tailLength))
        let tail = try handle.read(upToCount: tailLength) ?? Data()
        guard let eocd = (0...(tail.count - 22)).reversed().first(where: { tail.u32($0) == 0x06054b50 }) else { throw ZipError.malformed("no end record") }
        let disk = tail.u16(eocd + 4), cdDisk = tail.u16(eocd + 6), onDisk = Int(tail.u16(eocd + 8)), total = Int(tail.u16(eocd + 10))
        let cdSize = Int64(tail.u32(eocd + 12)), cdOffset = Int64(tail.u32(eocd + 16))
        guard disk == 0, cdDisk == 0, onDisk == total else { throw ZipError.unsupported("multi-disk") }
        guard total != 0xFFFF, cdSize != 0xFFFF_FFFF, cdOffset != 0xFFFF_FFFF else { throw ZipError.unsupported("zip64") }
        guard total <= limits.maxEntries, cdOffset + cdSize <= fileSize - Int64(tailLength - eocd) + 0, cdSize < (64 << 20) else { throw ZipError.malformed("directory out of range") }
        try handle.seek(toOffset: UInt64(cdOffset))
        let cd = try handle.read(upToCount: Int(cdSize)) ?? Data()
        guard cd.count == Int(cdSize) else { throw ZipError.malformed("short directory") }

        var result: [ZipEntry] = [], names = Set<String>(), pos = 0, sum: Int64 = 0
        for _ in 0..<total {
            guard pos + 46 <= cd.count, cd.u32(pos) == 0x02014b50 else { throw ZipError.malformed("bad directory entry") }
            let flags = cd.u16(pos + 8), method = cd.u16(pos + 10), crc = cd.u32(pos + 16)
            let csize = Int64(cd.u32(pos + 20)), size = Int64(cd.u32(pos + 24))
            let nameLen = Int(cd.u16(pos + 28)), extraLen = Int(cd.u16(pos + 30)), commentLen = Int(cd.u16(pos + 32)), offset = Int64(cd.u32(pos + 42))
            guard pos + 46 + nameLen + extraLen + commentLen <= cd.count else { throw ZipError.malformed("entry overruns directory") }
            guard let name = String(data: cd.subdata(in: (pos + 46)..<(pos + 46 + nameLen)), encoding: .utf8) else { throw ZipError.unsafeName("(not UTF-8)") }
            pos += 46 + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }                                   // a folder entry carries no data
            guard flags & 1 == 0 else { throw ZipError.unsupported("encrypted entry") }
            guard method == 0 || method == 8 else { throw ZipError.unsupported("method \(method)") }
            guard csize != 0xFFFF_FFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else { throw ZipError.unsupported("zip64") }
            guard isSafe(name) else { throw ZipError.unsafeName(name) }
            guard names.insert(name).inserted else { throw ZipError.duplicate(name) }
            if method == 0 { guard csize == size else { throw ZipError.malformed("\(name) sizes differ") } }
            else if size > 0 { guard csize > 0, size / max(csize, 1) <= limits.maxRatio else { throw ZipError.tooLarge } }
            guard offset + 30 + csize <= cdOffset else { throw ZipError.malformed("\(name) overlaps the directory") }
            sum += size
            guard sum <= limits.maxTotalBytes else { throw ZipError.tooLarge }
            result.append(ZipEntry(name: name, size: size, compressedSize: csize, crc32: crc, method: method, headerOffset: offset))
        }
        // Entries must not overlap one another: each one's data ends before the next one starts.
        let spans = result.map { ($0.headerOffset, $0.headerOffset + 30 + Int64(Data($0.name.utf8).count) + $0.compressedSize) }.sorted { $0.0 < $1.0 }
        if spans.count > 1 { for i in 1..<spans.count where spans[i].0 < spans[i - 1].1 { throw ZipError.malformed("overlapping entries") } }
        return result
    }

    /// Extracts every entry under `root`. Each target is resolved and must stay inside `root`; each file is verified
    /// against its CRC-32 and declared size, and extraction stops at the first failure (the caller discards `root`).
    @discardableResult
    public static func extract(_ url: URL, to root: URL, limits: Limits = Limits(), isSafe: (String) -> Bool = PathValidator.isSafe,
                               freeBytes: (() -> Int64)? = nil, progress: ((Int64) -> Void)? = nil) throws -> [ZipEntry] {
        let list = try entries(of: url, limits: limits, isSafe: isSafe)
        let total = list.reduce(Int64(0)) { $0 + $1.size }
        if let freeBytes, freeBytes() < total + total / 10 + (16 << 20) { throw ZipError.notEnoughSpace }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var done: Int64 = 0
        for entry in list {
            let target = try PathValidator.resolve(root: root, path: entry.name, allowing: isSafe)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try handle.seek(toOffset: UInt64(entry.headerOffset))
            guard let header = try handle.read(upToCount: 30), header.count == 30, header.u32(0) == 0x04034b50 else { throw ZipError.malformed("\(entry.name) header") }
            let skip = 30 + Int(header.u16(26)) + Int(header.u16(28))
            try handle.seek(toOffset: UInt64(entry.headerOffset) + UInt64(skip))
            FileManager.default.createFile(atPath: target.path, contents: nil)
            let out = try FileHandle(forWritingTo: target)
            do {
                var crc: UInt32 = 0, produced: Int64 = 0
                func emit(_ data: Data) throws {
                    produced += Int64(data.count)
                    guard produced <= entry.size else { throw ZipError.tooLarge }
                    crc = CRC32.update(crc, data); try out.write(contentsOf: data); done += Int64(data.count); progress?(done)
                }
                if entry.method == 0 {
                    var left = entry.compressedSize
                    while left > 0 { guard let part = try handle.read(upToCount: Int(min(Int64(chunk), left))), !part.isEmpty else { throw ZipError.malformed("\(entry.name) is short") }; left -= Int64(part.count); try emit(part) }
                } else {
                    try inflate(handle, compressed: entry.compressedSize, emit: emit)
                }
                try out.close()
                guard produced == entry.size else { throw ZipError.malformed("\(entry.name) size") }
                guard crc == entry.crc32 else { throw ZipError.crcMismatch(entry.name) }
            } catch { try? out.close(); throw error }
        }
        return list
    }

    /// Streaming raw-deflate decode with the system Compression framework.
    private static func inflate(_ handle: FileHandle, compressed: Int64, emit: (Data) throws -> Void) throws {
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk); defer { dst.deallocate() }
        let sentinel = UnsafeMutablePointer<UInt8>.allocate(capacity: 1); defer { sentinel.deallocate() }
        var stream = compression_stream(dst_ptr: dst, dst_size: chunk, src_ptr: UnsafePointer(sentinel), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ZipError.malformed("inflate init") }
        defer { compression_stream_destroy(&stream) }
        var left = compressed, finished = false
        while !finished {
            let part = left > 0 ? (try handle.read(upToCount: Int(min(Int64(chunk), left))) ?? Data()) : Data()
            left -= Int64(part.count)
            let last = left <= 0 || part.isEmpty
            try part.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(sentinel); stream.src_size = part.count
                repeat {
                    stream.dst_ptr = dst; stream.dst_size = chunk
                    let status = compression_stream_process(&stream, last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    guard status != COMPRESSION_STATUS_ERROR else { throw ZipError.malformed("inflate") }
                    let produced = chunk - stream.dst_size
                    if produced > 0 { try emit(Data(bytes: dst, count: produced)) }
                    if status == COMPRESSION_STATUS_END { finished = true; break }
                } while stream.src_size > 0 || (last && !finished && stream.dst_size == 0)
            }
            if last && !finished { finished = true }
        }
    }
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) { var v = value.littleEndian; Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) } }
    func u16(_ at: Int) -> UInt16 { UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
}

public extension PathValidator {
    /// Like `resolve`, but with the caller's name check (the archive's `manifest.json` sits at the root).
    static func resolve(root: URL, path: String, allowing check: (String) -> Bool) throws -> URL {
        guard check(path) else { throw BackupException(Msg.archiveUnsafeName()) }
        let fm = FileManager.default
        var existing = root.appendingPathComponent(path).standardizedFileURL
        var rest: [String] = []
        while (try? fm.attributesOfItem(atPath: existing.path)) == nil, existing.path != "/" { rest.insert(existing.lastPathComponent, at: 0); existing = existing.deletingLastPathComponent() }
        var target = existing.resolvingSymlinksInPath()
        for part in rest { target.appendPathComponent(part) }
        guard target.path.hasPrefix(root.standardizedFileURL.resolvingSymlinksInPath().path + "/") else { throw BackupException(Msg.archiveUnsafeName()) }
        return target
    }
}
