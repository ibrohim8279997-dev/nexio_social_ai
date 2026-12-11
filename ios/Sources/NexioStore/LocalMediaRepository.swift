import Foundation
import GRDB
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import NexioDomain

/// Media lives in the app's private Application Support folder under `media`; the database only keeps the reference.
public final class LocalMediaRepository: MediaRepository, @unchecked Sendable {
    private let db: NexioDatabase
    public let root: URL

    public init(_ db: NexioDatabase, root: URL) throws {
        self.db = db; self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true  // Bulky and re-creatable; the app's own backup carries it.
        var r = root; try? r.setResourceValues(values)
        DataProtection.apply(to: root)
    }

    public func observeAll() -> Feed<[MediaFile]> { watch(db) { try MediaFile.fetchAll($0, sql: "SELECT * FROM media_file ORDER BY createdAt DESC") } }
    public func byId(_ id: Int64) async throws -> MediaFile? { try await db.pool.read { try MediaFile.fetchOne($0, key: id) } }
    public func absolutePath(_ media: MediaFile) -> String { root.appendingPathComponent(media.relativePath).path }

    public func importFile(at url: URL, source: MediaSource) async throws -> MediaFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let temp = root.appendingPathComponent("import-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        do { try FileManager.default.copyItem(at: url, to: temp) } catch { throw MediaError(Msg.fileOpenFailed()) }
        return try await adopt(temp, Self.kind(of: mime), mime, url.lastPathComponent, source)
    }

    public func store(bytes: Data, kind: MediaKind, mimeType: String, name: String, source: MediaSource) async throws -> MediaFile {
        let temp = root.appendingPathComponent("store-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        try bytes.write(to: temp)
        return try await adopt(temp, kind, mimeType, name, source)
    }

    public func registerFile(path: String, kind: MediaKind, mimeType: String, name: String, source: MediaSource) async throws -> MediaFile {
        let temp = URL(fileURLWithPath: path)
        defer { try? FileManager.default.removeItem(at: temp) }
        return try await adopt(temp, kind, mimeType, name, source)
    }

    private func adopt(_ temp: URL, _ kind: MediaKind, _ mime: String, _ name: String, _ source: MediaSource) async throws -> MediaFile {
        let sha = try Hashing.sha256(fileAt: temp)
        if let existing = try await db.pool.read({ try MediaFile.fetchOne($0, sql: "SELECT * FROM media_file WHERE sha256 = ? LIMIT 1", arguments: [sha]) }) { return existing }
        let ext = (name as NSString).pathExtension
        let safeExt = (1...5).contains(ext.count) && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext
            : String(mime.split(separator: "/").last?.filter { $0.isLetter || $0.isNumber }.prefix(5) ?? "bin")
        let relative = "\(kind.rawValue.lowercased())/\(UUID().uuidString).\(safeExt)"
        let target = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: temp, to: target)
        DataProtection.apply(to: target)
        let size = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
        var row = MediaFile(kind: kind, relativePath: relative, displayName: name, mimeType: mime, sizeBytes: size, sha256: sha, source: source, createdAt: Int64(Date().timeIntervalSince1970 * 1000))
        (row.width, row.height) = Self.dimensions(target, kind)
        row.durationMs = await Self.duration(target, kind)
        let pending = row
        row.id = try await db.pool.write { try $0.upsert(pending, assignId: true) }
        return row
    }

    public func delete(_ media: MediaFile) async throws {
        _ = try await db.pool.write { try $0.execute(sql: "DELETE FROM media_file WHERE id = ?", arguments: [media.id]) }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(media.relativePath))
    }

    private static func kind(of mime: String) -> MediaKind {
        if mime.hasPrefix("image/") { return .image }
        if mime.hasPrefix("video/") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        return .document
    }

    private static func dimensions(_ file: URL, _ kind: MediaKind) -> (Int?, Int?) {
        guard kind == .image, let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return (nil, nil) }
        return (w, h)
    }

    private static func duration(_ file: URL, _ kind: MediaKind) async -> Int64? {
        guard kind == .video || kind == .audio else { return nil }
        guard let d = try? await AVURLAsset(url: file).load(.duration), d.isNumeric else { return nil }
        return Int64(d.seconds * 1000)
    }
}

struct MediaError: Error, LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }
