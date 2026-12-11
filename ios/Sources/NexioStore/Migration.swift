import Foundation
import CryptoKit
import NexioDomain

// Phone-to-phone transfer. The two phones share one random key from a QR code (session, key and expiry only). The key proves
// the peer is the one that scanned the code, derives the encryption key of the transfer, and produces a short code that both
// screens show so the owner can check they are talking to the right phone. Everything below is independent of the radio
// (Multipeer Connectivity in the app), so the whole protocol is tested over an in-memory transport.

public struct MigrationMessage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case hello, confirmed, header, accept, decline, done }
    public var kind: Kind
    public var nonce: String?
    public var name: String?
    public var bytes: Int64?
    public var sha256: String?
    public var schema: Int?
    public var files: Int?
    public var media: Int?
    public var reason: String?
    public var ok: Bool?
    public init(_ kind: Kind) { self.kind = kind }
}

public enum MigrationEvent: Sendable {
    case message(MigrationMessage)
    /// A file that arrived completely; it already sits in a temporary location owned by the receiver.
    case file(URL)
    case disconnected
}

public protocol MigrationTransport: Sendable {
    var events: AsyncStream<MigrationEvent> { get }
    func send(_ message: MigrationMessage) async throws
    /// Returns when the whole file was handed over; `progress` reports bytes sent.
    func sendFile(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
    func disconnect()
}

/// Everything derived from the QR key.
public struct PairingKeys: Sendable {
    public let session: String
    private let key: SymmetricKey

    public init(_ code: PairingCode) throws {
        guard let bytes = code.keyBytes, bytes.count == 32 else { throw BackupException(Msg.transferCodeUnreadable()) }
        session = code.session; key = SymmetricKey(data: bytes)
    }

    private func mac(_ parts: [String]) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(parts.joined(separator: "|").utf8), using: key))
    }

    /// Sent with the invitation. A peer that never saw the QR code cannot produce it.
    public func inviteProof(deviceName: String) -> String { Hashing.hex(Array(mac(["invite", session, deviceName]))) }
    public func verifyInvite(deviceName: String, proof: String) -> Bool { inviteProof(deviceName: deviceName) == proof }

    /// The key that encrypts the archive; it never travels, both sides derive it.
    public var transferKey: Data {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(session.utf8), info: Data("nexio-transfer-v1".utf8), outputByteCount: 32)
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Six digits both phones show. Both nonces go in (in a fixed order) so neither side alone decides the code.
    public func matchingCode(nonceA: String, nonceB: String) -> String {
        let (x, y) = nonceA < nonceB ? (nonceA, nonceB) : (nonceB, nonceA)
        let tag = mac(["auth", session, x, y])
        let n = tag.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06d", n % 1_000_000)
    }

    public static func nonce() -> String {
        var b = [UInt8](repeating: 0, count: 16); _ = SecRandomCopyBytes(kSecRandomDefault, 16, &b); return Hashing.hex(b)
    }
}

public enum MigrationPhase: Sendable, Equatable {
    case connecting
    /// Show this code on screen; the owner confirms it matches the other phone.
    case confirmCode(String)
    case preparing(Double)
    case transferring(sent: Int64, total: Int64)
    case verifying
    case finishing
}

public struct MigrationReport: Sendable, Equatable {
    public var ok: Bool
    public var message: String
    public var fileCount: Int
    public var bytes: Int64
    public var seconds: Double
}

/// What the destination tells its owner before agreeing to receive: this replaces the data on the phone.
public struct MigrationOffer: Sendable, Equatable {
    public var peerName: String
    public var bytes: Int64
    public var fileCount: Int
    public var mediaCount: Int
}

/// Reads events one at a time, from a single task.
private final class Inbox: @unchecked Sendable {
    private var iterator: AsyncStream<MigrationEvent>.Iterator
    init(_ stream: AsyncStream<MigrationEvent>) { iterator = stream.makeAsyncIterator() }

    func message(_ kind: MigrationMessage.Kind) async throws -> MigrationMessage {
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .message(let m):
                if m.kind == .decline { throw BackupException(m.reason ?? MigrationText.peerDeclined()) }
                if m.kind == kind { return m }
                throw BackupException(MigrationText.unexpected())
            case .file: throw BackupException(MigrationText.unexpected())
            case .disconnected: throw BackupException(MigrationText.disconnected())
            }
        }
        throw CancellationError()
    }

    func file() async throws -> URL {
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .file(let url): return url
            case .message(let m) where m.kind == .decline: throw BackupException(m.reason ?? MigrationText.peerDeclined())
            case .message(let m) where m.kind == .done && m.ok == false: throw BackupException(m.reason ?? MigrationText.peerFailed())
            case .message: throw BackupException(MigrationText.unexpected())
            case .disconnected: throw BackupException(MigrationText.disconnected())
            }
        }
        throw CancellationError()
    }
}

public enum MigrationText {
    public static func peerDeclined() -> String { localized("The other phone declined the transfer.", "Другой телефон отклонил перенос.", uz: "Boshqa telefon ko'chirishni rad etdi.") }
    public static func peerFailed() -> String { localized("The other phone could not finish.", "Другой телефон не смог завершить.", uz: "Boshqa telefon yakunlay olmadi.") }
    public static func disconnected() -> String { localized("The connection to the other phone was lost.", "Связь с другим телефоном потеряна.", uz: "Boshqa telefon bilan aloqa uzildi.") }
    public static func unexpected() -> String { localized("The other phone sent something unexpected. Nothing was changed.", "Другой телефон прислал неожиданные данные. Ничего не изменено.", uz: "Boshqa telefon kutilmagan narsa yubordi. Hech narsa o'zgartirilmadi.") }
    public static func codeRejected() -> String { localized("The codes did not match. Nothing was transferred.", "Коды не совпали. Ничего не передано.", uz: "Kodlar mos kelmadi. Hech narsa ko'chirilmadi.") }
    public static func replaceRefused() -> String { localized("The owner of the other phone did not agree to replace its data.", "Владелец другого телефона не согласился заменить данные.", uz: "Boshqa telefon egasi ma'lumotlarni almashtirishga rozi bo'lmadi.") }
    public static func integrity() -> String { localized("The received file did not match what was sent. Nothing was changed.", "Полученный файл не совпал с отправленным. Ничего не изменено.", uz: "Qabul qilingan fayl yuborilganiga mos kelmadi. Hech narsa o'zgartirilmadi.") }
    public static func done() -> String { localized("Transfer complete. Close and reopen the app on the new phone to finish.", "Перенос завершён. Закройте и снова откройте приложение на новом телефоне.", uz: "Ko'chirish tugadi. Yangi telefonda ilovani yopib, qayta oching.") }
    public static func sourceDone() -> String { localized("Sent. Your data on this phone was not changed or deleted.", "Отправлено. Данные на этом телефоне не изменены и не удалены.", uz: "Yuborildi. Bu telefondagi ma'lumotlar o'zgartirilmadi va o'chirilmadi.") }
}

/// The phone that holds the data. It only reads: the data on it is never changed or deleted by a transfer.
public struct MigrationSource: Sendable {
    public let service: BackupService
    public let keys: PairingKeys
    public let deviceName: String

    public init(service: BackupService, keys: PairingKeys, deviceName: String) { self.service = service; self.keys = keys; self.deviceName = deviceName }

    public func run(over transport: MigrationTransport, confirmCode: @escaping @Sendable (String) async -> Bool,
                    progress: @escaping @Sendable (MigrationPhase) -> Void) async throws -> MigrationReport {
        let started = Date()
        let inbox = Inbox(transport.events)
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("transfer-\(UUID().uuidString).nexiobk")
        defer { try? FileManager.default.removeItem(at: archive); transport.disconnect() }
        do {
            progress(.connecting)
            let mine = PairingKeys.nonce()
            var hello = MigrationMessage(.hello); hello.nonce = mine; hello.name = deviceName
            try await transport.send(hello)
            let peer = try await inbox.message(.hello)
            guard let theirs = peer.nonce, !theirs.isEmpty else { throw BackupException(MigrationText.unexpected()) }

            let code = keys.matchingCode(nonceA: mine, nonceB: theirs)
            progress(.confirmCode(code))
            guard await confirmCode(code) else {
                var no = MigrationMessage(.decline); no.reason = MigrationText.codeRejected(); try? await transport.send(no)
                throw BackupException(MigrationText.codeRejected())
            }
            try await transport.send(MigrationMessage(.confirmed))
            _ = try await inbox.message(.confirmed)

            progress(.preparing(0))
            let summary = try await service.create(secret: .rawKey(keys.transferKey), to: archive) { progress(.preparing($0)) }
            let total = summary.archiveBytes
            var header = MigrationMessage(.header)
            header.bytes = total; header.sha256 = try Hashing.sha256(fileAt: archive)
            header.schema = NexioDatabase.version; header.files = summary.fileCount; header.media = max(summary.fileCount - 1, 0); header.name = deviceName
            try await transport.send(header)
            _ = try await inbox.message(.accept)

            progress(.transferring(sent: 0, total: total))
            try await transport.sendFile(archive) { progress(.transferring(sent: $0, total: total)) }
            progress(.finishing)
            let done = try await inbox.message(.done)
            guard done.ok == true else { throw BackupException(done.reason ?? MigrationText.peerFailed()) }
            return MigrationReport(ok: true, message: MigrationText.sourceDone(), fileCount: summary.fileCount, bytes: total, seconds: Date().timeIntervalSince(started))
        } catch is CancellationError {
            var no = MigrationMessage(.decline); no.reason = localized("The other owner cancelled.", "Владелец отменил.", uz: "Boshqa telefon egasi bekor qildi."); try? await transport.send(no)
            throw CancellationError()
        }
    }
}

/// The phone that receives. It asks its owner before anything is replaced, checks every byte, and only stages the data;
/// the swap happens at the next launch, like a restore from a file, and the replaced data is kept.
public struct MigrationDestination: Sendable {
    public let baseDirectory: URL
    public let keys: PairingKeys
    public let deviceName: String
    public var freeBytes: @Sendable () -> Int64

    public init(baseDirectory: URL, keys: PairingKeys, deviceName: String, freeBytes: @escaping @Sendable () -> Int64 = BackupService.systemFreeBytes) {
        self.baseDirectory = baseDirectory; self.keys = keys; self.deviceName = deviceName; self.freeBytes = freeBytes
    }

    public func run(over transport: MigrationTransport, confirmCode: @escaping @Sendable (String) async -> Bool,
                    confirmReplace: @escaping @Sendable (MigrationOffer) async -> Bool,
                    progress: @escaping @Sendable (MigrationPhase) -> Void) async throws -> MigrationReport {
        let started = Date()
        let inbox = Inbox(transport.events)
        var received: URL?
        defer { received.map { try? FileManager.default.removeItem(at: $0) }; transport.disconnect() }
        func refuse(_ reason: String) async -> BackupException {
            var no = MigrationMessage(.decline); no.reason = reason; try? await transport.send(no); return BackupException(reason)
        }
        do {
            progress(.connecting)
            let mine = PairingKeys.nonce()
            var hello = MigrationMessage(.hello); hello.nonce = mine; hello.name = deviceName
            try await transport.send(hello)
            let peer = try await inbox.message(.hello)
            guard let theirs = peer.nonce, !theirs.isEmpty else { throw BackupException(MigrationText.unexpected()) }

            let code = keys.matchingCode(nonceA: mine, nonceB: theirs)
            progress(.confirmCode(code))
            guard await confirmCode(code) else { throw await refuse(MigrationText.codeRejected()) }
            try await transport.send(MigrationMessage(.confirmed))
            _ = try await inbox.message(.confirmed)

            let header = try await inbox.message(.header)
            guard let bytes = header.bytes, bytes > 0, let hash = header.sha256, hash.count == 64, let schema = header.schema else { throw await refuse(MigrationText.unexpected()) }
            if schema > NexioDatabase.version { throw await refuse(Msg.dataNewerVersion()) }
            // The archive, its unpacked copy and the old data all sit on the phone for a while.
            if freeBytes() < bytes * 3 + (32 << 20) { throw await refuse(Msg.notEnoughStorage()) }
            let offer = MigrationOffer(peerName: header.name ?? peer.name ?? "", bytes: bytes, fileCount: header.files ?? 0, mediaCount: header.media ?? 0)
            guard await confirmReplace(offer) else { throw await refuse(MigrationText.replaceRefused()) }
            try await transport.send(MigrationMessage(.accept))

            progress(.transferring(sent: 0, total: bytes))
            let url = try await inbox.file()
            received = url
            progress(.verifying)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
            guard size == bytes, (try? Hashing.sha256(fileAt: url)) == hash else { throw await failed(transport, MigrationText.integrity()) }

            let secret = BackupSecret.rawKey(keys.transferKey), base = baseDirectory
            let staged: StagedRestore
            do {
                RestoreJournal.cancelPending(baseDirectory: base)
                staged = try await Task.detached { try BackupService.stage(archive: url, secret: secret, into: RestoreJournal.stagingRoot(base)) }.value
                try RestoreJournal.markReady(staged, baseDirectory: base)
            } catch {
                RestoreJournal.cancelPending(baseDirectory: base)
                throw await failed(transport, (error as? BackupException)?.message ?? error.localizedDescription)
            }
            progress(.finishing)
            var done = MigrationMessage(.done); done.ok = true
            try? await transport.send(done)
            return MigrationReport(ok: true, message: MigrationText.done(), fileCount: staged.fileCount, bytes: bytes, seconds: Date().timeIntervalSince(started))
        } catch is CancellationError {
            var no = MigrationMessage(.decline); no.reason = localized("The other owner cancelled.", "Владелец отменил.", uz: "Boshqa telefon egasi bekor qildi."); try? await transport.send(no)
            throw CancellationError()
        }
    }

    private func failed(_ transport: MigrationTransport, _ reason: String) async -> BackupException {
        var done = MigrationMessage(.done); done.ok = false; done.reason = reason
        try? await transport.send(done)
        return BackupException(reason)
    }
}
