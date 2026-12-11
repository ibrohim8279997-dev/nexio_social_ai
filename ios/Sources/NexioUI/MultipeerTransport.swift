import Foundation
import MultipeerConnectivity
import NexioDomain
import NexioStore

/// The radio for phone-to-phone transfer. Apple's encryption is required on the session, and on top of that the peer must
/// prove it scanned this QR code (an HMAC in the invitation) before it is let in. The archive itself is encrypted with a key
/// derived from the QR key, so the radio only ever carries ciphertext.
final class MultipeerTransport: NSObject, MigrationTransport, @unchecked Sendable {
    static let serviceType = "nexio-xfer"

    let events: AsyncStream<MigrationEvent>
    private let continuation: AsyncStream<MigrationEvent>.Continuation
    private let peerID: MCPeerID
    private let session: MCSession
    private let keys: PairingKeys
    private let lock = NSLock()
    private var peer: MCPeerID?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var finished = false

    private init(keys: PairingKeys, deviceName: String) {
        var c: AsyncStream<MigrationEvent>.Continuation!
        events = AsyncStream { c = $0 }
        continuation = c
        self.keys = keys
        peerID = MCPeerID(displayName: String(deviceName.prefix(60)).isEmpty ? "Nexio" : String(deviceName.prefix(60)))
        session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    /// The old phone: advertises and lets in only a peer that proves it has the QR key.
    static func advertise(keys: PairingKeys, deviceName: String) -> MultipeerTransport {
        let t = MultipeerTransport(keys: keys, deviceName: deviceName)
        let a = MCNearbyServiceAdvertiser(peer: t.peerID, discoveryInfo: ["s": keys.session], serviceType: serviceType)
        a.delegate = t; t.advertiser = a; a.startAdvertisingPeer()
        return t
    }

    /// The new phone: looks for the phone showing this session and invites it.
    static func browse(keys: PairingKeys, deviceName: String) -> MultipeerTransport {
        let t = MultipeerTransport(keys: keys, deviceName: deviceName)
        let b = MCNearbyServiceBrowser(peer: t.peerID, serviceType: serviceType)
        b.delegate = t; t.browser = b; b.startBrowsingForPeers()
        return t
    }

    /// Waits until the other phone is connected, up to `timeout`.
    func waitConnected(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while lock.withLock({ peer }) == nil || session.connectedPeers.isEmpty {
            try Task.checkCancellation()
            if Date() > deadline { throw BackupException(localized("The other phone was not found. Keep both phones close, with Wi-Fi and Bluetooth on, and try again.", "Другой телефон не найден. Держите телефоны рядом, включите Wi-Fi и Bluetooth и повторите.", uz: "Boshqa telefon topilmadi. Telefonlarni yaqin tuting, Wi-Fi va Bluetooth'ni yoqing va qayta urining.")) }
            try await Task.sleep(for: .milliseconds(200))
        }
        advertiser?.stopAdvertisingPeer(); browser?.stopBrowsingForPeers()
    }

    func send(_ message: MigrationMessage) async throws {
        guard let peer = lock.withLock({ self.peer }) else { throw BackupException(MigrationText.disconnected()) }
        try session.send(try JSONEncoder().encode(message), toPeers: [peer], with: .reliable)
    }

    func sendFile(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let peer = lock.withLock({ self.peer }) else { throw BackupException(MigrationText.disconnected()) }
        let handle = ProgressHandle()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let p = session.sendResource(at: url, withName: "archive", toPeer: peer) { error in
                    handle.finish()
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
                handle.progress = p
                Task {   // Poll the byte count; Multipeer offers no callback for it.
                    while !handle.isFinished {
                        if let p { progress(p.completedUnitCount) }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
        } onCancel: { handle.progress?.cancel() }
    }

    func disconnect() {
        let already = lock.withLock { let was = finished; finished = true; return was }
        guard !already else { return }
        advertiser?.stopAdvertisingPeer(); browser?.stopBrowsingForPeers()
        session.disconnect()
        continuation.finish()
    }
}

private final class ProgressHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var progress: Progress?
    var isFinished: Bool { lock.withLock { done } }
    func finish() { lock.withLock { done = true } }
}

private struct InviteContext: Codable { var name: String; var proof: String }

extension MultipeerTransport: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        switch state {
        case .connected: lock.withLock { if peer == nil { peer = peerID } }
        case .notConnected: if lock.withLock({ peer == peerID }) { continuation.yield(.disconnected) }
        default: break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard lock.withLock({ peer == peerID }), let message = try? JSONDecoder().decode(MigrationMessage.self, from: data) else { return }
        continuation.yield(.message(message))
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        guard lock.withLock({ peer == peerID }), error == nil, let localURL else { continuation.yield(.disconnected); return }
        // The system deletes its copy when this returns, so keep our own.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("received-\(UUID().uuidString).nexiobk")
        do { try FileManager.default.copyItem(at: localURL, to: copy); continuation.yield(.file(copy)) } catch { continuation.yield(.disconnected) }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    /// There is no certificate to check: identity is proven by the HMAC in the invitation.
    func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID, certificateHandler: @escaping (Bool) -> Void) { certificateHandler(true) }
}

extension MultipeerTransport: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let allowed = lock.withLock { peer == nil }
        guard allowed, let context, let invite = try? JSONDecoder().decode(InviteContext.self, from: context),
              invite.name == peerID.displayName, keys.verifyInvite(deviceName: invite.name, proof: invite.proof) else { invitationHandler(false, nil); return }
        invitationHandler(true, session)
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) { continuation.yield(.disconnected) }
}

extension MultipeerTransport: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard info?["s"] == keys.session, let context = try? JSONEncoder().encode(InviteContext(name: self.peerID.displayName, proof: keys.inviteProof(deviceName: self.peerID.displayName))) else { return }
        browser.invitePeer(peerID, to: session, withContext: context, timeout: 30)
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) { continuation.yield(.disconnected) }
}
