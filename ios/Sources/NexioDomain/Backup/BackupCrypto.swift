import Foundation
import CryptoKit
import CommonCrypto

public struct BackupException: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// What unlocks an archive: the owner's password, or a one-time key from a pairing QR code.
public enum BackupSecret: Sendable {
    case password(String)
    case rawKey(Data)
}

/// Streaming authenticated encryption: AES-256-GCM over fixed chunks, using the STREAM construction.
/// Each nonce holds a counter and a last-chunk flag and the header is authenticated with every chunk,
/// so reordering, truncating or editing any part of the file fails to decrypt. The password never
/// enters the file; only the salt and the iteration count do. The byte layout equals the Android app's,
/// so a backup made on one platform opens on the other.
public enum BackupCrypto {
    private static let magic = Data("NEXIOBK1".utf8)
    private static let format: UInt8 = 1
    private static let kdfNone: UInt8 = 0
    private static let kdfPbkdf2: UInt8 = 1
    private static let saltBytes = 16
    private static let noncePrefixBytes = 7
    private static let tagBytes = 16
    private static let chunk = 1 << 20
    private static let maxIterations = 5_000_000
    private static let headerBytes = 8 + 1 + 1 + 4 + saltBytes + noncePrefixBytes
    public static let iterations = 600_000

    private static func key(_ secret: BackupSecret, salt: Data, iterations: Int) throws -> SymmetricKey {
        switch secret {
        case .rawKey(let k): return SymmetricKey(data: k)
        case .password(let p):
            var derived = [UInt8](repeating: 0, count: 32)
            let status = salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p, p.utf8.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count)
            }
            guard status == kCCSuccess else { throw BackupException(Msg.backupDamaged()) }
            return SymmetricKey(data: derived)
        }
    }

    private static func nonce(_ prefix: Data, _ counter: UInt32, _ last: Bool) throws -> AES.GCM.Nonce {
        var d = prefix
        withUnsafeBytes(of: counter.bigEndian) { d.append(contentsOf: $0) }
        d.append(last ? 1 : 0)
        return try AES.GCM.Nonce(data: d)
    }

    private static func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    private static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }

    /// Encrypts `input` into `output`. `onBytes` reports plaintext bytes done.
    public static func encrypt(input: URL, output: URL, secret: BackupSecret, iterations: Int = BackupCrypto.iterations,
                               onBytes: ((Int64) -> Void)? = nil) throws {
        let salt = random(saltBytes), prefix = random(noncePrefixBytes)
        var header = Data(); header.append(magic); header.append(format)
        header.append({ if case .password = secret { return kdfPbkdf2 } else { return kdfNone } }())
        header.append(be32(UInt32(iterations))); header.append(salt); header.append(prefix)
        let k = try key(secret, salt: salt, iterations: iterations)

        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output), src = try FileHandle(forReadingFrom: input)
        defer { try? out.close(); try? src.close() }
        try out.write(contentsOf: header)

        var counter: UInt32 = 0, done: Int64 = 0
        // A full buffer is held back until more data proves it is not the last chunk.
        var current = try src.read(upToCount: chunk) ?? Data()
        while true {
            let next = try src.read(upToCount: chunk) ?? Data()
            let last = next.isEmpty
            let box = try AES.GCM.seal(current, using: k, nonce: nonce(prefix, counter, last), authenticating: header)
            let sealed = box.ciphertext + box.tag
            try out.write(contentsOf: be32(UInt32(sealed.count)) + sealed)
            counter += 1; done += Int64(current.count); onBytes?(done)
            if last { break }
            current = next
        }
    }

    /// Decrypts `input` into `output`. Wrong password and a damaged file are indistinguishable, by design.
    public static func decrypt(input: URL, output: URL, secret: BackupSecret) throws {
        let src = try FileHandle(forReadingFrom: input)
        defer { try? src.close() }
        guard let header = try src.read(upToCount: headerBytes), header.count == headerBytes else { throw BackupException(Msg.notNexioBackup()) }
        guard header.prefix(8) == magic else { throw BackupException(Msg.notNexioBackup()) }
        guard header[8] == format else { throw BackupException(Msg.backupNewerVersion()) }
        let kdf = header[9]
        let iters = Int(header[10..<14].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard kdf <= kdfPbkdf2, (1...maxIterations).contains(iters) else { throw BackupException(Msg.backupDamaged()) }
        let salt = Data(header[14..<(14 + saltBytes)]), prefix = Data(header[(14 + saltBytes)...])
        let k = try key(secret, salt: salt, iterations: iters)

        func readSealed() throws -> Data? {
            guard let lenData = try src.read(upToCount: 4), !lenData.isEmpty else { return nil }
            guard lenData.count == 4 else { throw BackupException(Msg.backupDamaged()) }
            let size = Int(lenData.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard size >= tagBytes, size <= chunk + tagBytes else { throw BackupException(Msg.backupDamaged()) }
            guard let body = try src.read(upToCount: size), body.count == size else { throw BackupException(Msg.backupIncomplete()) }
            return body
        }

        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }
        guard var sealed = try readSealed() else { throw BackupException(Msg.backupIncomplete()) }
        var counter: UInt32 = 0
        while true {
            // The last chunk can only be recognised by looking one chunk ahead.
            let next = try readSealed()
            let last = next == nil
            do {
                let box = try AES.GCM.SealedBox(nonce: nonce(prefix, counter, last), ciphertext: sealed.dropLast(tagBytes), tag: sealed.suffix(tagBytes))
                try out.write(contentsOf: AES.GCM.open(box, using: k, authenticating: header))
            } catch is BackupException { throw BackupException(Msg.backupWrongPassword())
            } catch let e as CryptoKitError { _ = e; throw BackupException(Msg.backupWrongPassword()) }
            counter += 1
            guard let n = next else { break }
            sealed = n
        }
    }
}

public struct ManifestFile: Codable, Sendable, Equatable { public var path: String; public var size: Int64; public var sha256: String
    public init(path: String, size: Int64, sha256: String) { self.path = path; self.size = size; self.sha256 = sha256 } }

public struct BackupManifest: Codable, Sendable, Equatable {
    public static let formatVersion = 1
    public var formatVersion = BackupManifest.formatVersion
    public var schemaVersion: Int
    public var appVersion: String
    public var createdAt: Int64
    public var files: [ManifestFile]
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    public init(schemaVersion: Int, appVersion: String, createdAt: Int64, files: [ManifestFile]) {
        self.schemaVersion = schemaVersion; self.appVersion = appVersion; self.createdAt = createdAt; self.files = files
    }
}

/// Names from another device are untrusted. Only plain relative paths under known folders pass.
public enum PathValidator {
    private static let allowedRoots: Set<String> = ["db", "media"]

    public static func isSafe(_ path: String) -> Bool {
        if path.isEmpty || path.count > 512 { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, allowedRoots.contains(parts[0]) else { return false }
        return parts.allSatisfy { p in
            p != "." && p != ".." && !p.isEmpty && p.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains(Character($0)))) || "._-".unicodeScalars.contains($0) }
        }
    }

    /// Second line of defence: the resolved file must still sit inside `root`, also when a folder on the way is a
    /// symbolic link. `resolvingSymlinksInPath` skips links in a path that does not exist yet, so the deepest part
    /// that exists (a link itself counts, even a dangling one) is resolved first and the rest is appended.
    public static func resolve(root: URL, path: String) throws -> URL {
        guard isSafe(path) else { throw BackupException(Msg.archiveUnsafeName()) }
        let fm = FileManager.default
        var existing = root.appendingPathComponent(path).standardizedFileURL
        var rest: [String] = []
        // attributesOfItem uses lstat, so it sees a symbolic link even when its destination is missing.
        while (try? fm.attributesOfItem(atPath: existing.path)) == nil, existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var target = existing.resolvingSymlinksInPath()
        for part in rest { target.appendPathComponent(part) }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard target.path.hasPrefix(base + "/") else { throw BackupException(Msg.archiveUnsafeName()) }
        return target
    }
}

/// What the transfer QR code holds: a session name, one random key and an expiry. It carries no API
/// key, token, password or user data; the key only opens this one transfer and dies with it.
public struct PairingCode: Codable, Sendable, Equatable {
    public var version = 1
    public var session: String
    public var key: String
    public var expiresAt: Int64

    private static let prefix = "NEXIOPAIR:"
    public static let lifetimeMillis: Int64 = 10 * 60 * 1000

    public var keyBytes: Data? { Data(base64Encoded: key) }

    public func encode() -> String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + String(decoding: data, as: UTF8.self)
    }

    public static func create(now: Int64) -> PairingCode {
        var s = [UInt8](repeating: 0, count: 8), k = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 8, &s); _ = SecRandomCopyBytes(kSecRandomDefault, 32, &k)
        return PairingCode(session: Hashing.hex(s), key: Data(k).base64EncodedString(), expiresAt: now + lifetimeMillis)
    }

    public static func parse(_ text: String, now: Int64) throws -> PairingCode {
        guard text.hasPrefix(prefix) else { throw BackupException(Msg.notTransferCode()) }
        guard let code = try? JSONDecoder().decode(PairingCode.self, from: Data(text.dropFirst(prefix.count).utf8)) else {
            throw BackupException(Msg.transferCodeUnreadable())
        }
        let hex = code.session.count == 16 && code.session.allSatisfy { "0123456789abcdef".contains($0) }
        guard code.version == 1, hex, code.keyBytes?.count == 32 else { throw BackupException(Msg.transferCodeUnreadable()) }
        guard now < code.expiresAt else { throw BackupException(Msg.transferCodeExpired()) }
        return code
    }
}
