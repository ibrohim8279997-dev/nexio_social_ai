import Foundation
import Testing
@testable import NexioDomain
@testable import NexioStore

/// A Managed Agents account in memory: it records what was asked and answers from a script of session states.
final class FakeManagedAgents: ManagedAgentsApi, ManagedAgentsApiFactory, @unchecked Sendable {
    private let lock = NSLock()
    var environments = 0, agents = 0, sessions = 0
    var uploads: [String] = []
    var prompts: [String] = []
    var states: [CloudSessionState] = [.finished]
    var denied: [[String]] = []
    var interrupted = 0
    var outputs = [CloudFile(id: "file_1", name: "video.mp4")]
    var cents: Int? = 340
    var keysSeen: [String] = []
    var vaults = 0
    var secrets: [String: CloudSecret] = [:]
    var deletedSecrets: [String] = []
    var vaultIdsUsed: [[String]] = []

    func make(baseUrl: String, apiKey: String) -> ManagedAgentsApi { lock.withLock { keysSeen.append(apiKey) }; return self }
    func createEnvironment(name: String) async throws -> String { lock.withLock { environments += 1; return "env_\(environments)" } }
    func createAgent(name: String, model: String, system: String) async throws -> String { lock.withLock { agents += 1; return "agent_\(agents)" } }
    func createVault(name: String) async throws -> String { lock.withLock { vaults += 1; return "vlt_\(vaults)" } }
    func addSecret(vaultId: String, _ secret: CloudSecret) async throws -> String { lock.withLock { let id = "cred_\(secrets.count + deletedSecrets.count + 1)"; secrets[id] = secret; return id } }
    func deleteSecret(vaultId: String, credentialId: String) async throws { lock.withLock { secrets[credentialId] = nil; deletedSecrets.append(credentialId) } }
    func uploadFile(name: String, mimeType: String, bytes: Data) async throws -> String { lock.withLock { uploads.append(name); return "file_up_\(uploads.count)" } }
    func startSession(agentId: String, environmentId: String, vaultIds: [String], title: String, prompt: String, files: [(String, String)], budgetCents: Int) async throws -> String {
        lock.withLock { sessions += 1; prompts.append(prompt); vaultIdsUsed.append(vaultIds); return "sesn_\(sessions)" }
    }
    func state(_ sessionId: String) async throws -> CloudSessionState { lock.withLock { states.count > 1 ? states.removeFirst() : states[0] } }
    func costCents(_ sessionId: String) async throws -> Int? { cents }
    func deny(_ sessionId: String, eventIds: [String]) async throws { lock.withLock { denied.append(eventIds) } }
    func interrupt(_ sessionId: String) async throws { lock.withLock { interrupted += 1 } }
    func lastAgentText(_ sessionId: String) async throws -> String? { "ffmpeg is missing" }
    func outputFiles(_ sessionId: String) async throws -> [CloudFile] { outputs }
    func download(_ fileId: String) async throws -> Data { Data("mp4".utf8) }
}

@Suite(.serialized) struct CloudStudioTests {
    private func studio(_ rig: Rig, _ api: FakeManagedAgents, withAnthropic: Bool = true) async throws -> CloudStudio {
        if withAnthropic {
            let pid = try await rig.providers.saveProvider(AIProvider(type: .anthropic, name: "Claude", baseUrl: ""))
            try await rig.credentials.put(CredentialAlias.provider(pid), "sk-ant-test")
        }
        return CloudStudio(providers: rig.providers, credentials: rig.credentials, settings: SqlSettingsRepository(rig.db), expenses: rig.expenses,
                           factory: api, pollMillis: 1, maxPolls: 20)
    }

    private func job(_ kind: CloudStudioKind = .explainer, voice: Bool = true) -> CloudStudio.Job {
        CloudStudio.Job(kind: kind, title: "Latte", brief: "Our new oat latte", width: 1080, height: 1920, seconds: 25,
                        voiceover: voice ? (Data("wav".utf8), "audio/wav") : nil, images: [("presenter", ImageInput(mimeType: "image/jpeg", bytes: Data([1])))], textLanguage: "Uzbek")
    }

    @Test func withoutAnAnthropicKeyNothingIsCreated() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        let s = try await studio(rig, api, withAnthropic: false)
        #expect(await s.isAvailable() == false)
        await #expect(throws: AiException.self) { try await s.prepare() }
        #expect(api.environments == 0 && api.agents == 0)
    }

    @Test func theStudioIsSetUpOnceAndReused() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        let s = try await studio(rig, api)
        let a = try await s.prepare(), b = try await s.prepare()
        #expect(a == b && api.environments == 1 && api.agents == 1 && api.vaults == 1)
        #expect(api.keysSeen.allSatisfy { $0 == "sk-ant-test" })
    }

    @Test func aVideoIsStartedWithItsFilesWaitedForDownloadedAndItsCostRecorded() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        api.states = [.working, .waiting(eventIds: ["sevt_1"]), .working, .finished]
        let s = try await studio(rig, api)
        let session = try await s.start(job(.remotion))
        let bytes = try await s.finish(session)
        #expect(bytes == Data("mp4".utf8))
        #expect(api.uploads == ["voiceover.wav", "presenter.jpg"])
        #expect(api.denied == [["sevt_1"]])                                                      // nobody watches, so a paused call is refused
        let prompt = try #require(api.prompts.first)
        #expect(prompt.contains("Use Remotion") && prompt.contains("1080x1920") && prompt.contains("/mnt/session/uploads/voiceover.wav"))
        #expect(prompt.contains("/mnt/session/outputs/video.mp4") && prompt.contains("No paid service keys"))
        #expect(api.vaultIdsUsed == [["vlt_1"]])
        let ledger = await rig.ledger()
        #expect(ledger.count == 1 && ledger[0].actualCost == 3.4 && ledger[0].succeeded)
    }

    @Test func withoutAVoiceThePromptSaysSo() {
        let prompt = CloudStudio.prompt(job(voice: false), voicePath: nil, imagePaths: [])
        #expect(prompt.contains("without a voice") && prompt.contains("explainroo"))
    }

    @Test func theToolboxTeachesEveryTool() {
        for name in ["explainroo", "onetake", "remotion-dev/skills", "heygen-com/hyperframes", "browser-use/video-use", "kajisho5/ffmpeg-skill", "VIZARDAI_API_KEY", "FIREFLY_SERVICES_CLIENT_ID", "blender -b", "Cycles"] {
            #expect(CloudStudio.system.contains(name), "\(name) is missing from the toolbox")
        }
    }

    @Test func everyVideoMustLookRealUnlessADrawnStyleIsAskedFor() {
        #expect(CloudStudio.system.contains("photorealistic and cinematic") && CloudStudio.system.contains("Never flat vector shapes, cartoon"))
        #expect(CloudStudio.system.contains("never model or draw a person"))
        #expect(CloudStudioKind.realistic3D.shootsRealFootage && !CloudStudioKind.auto.shootsRealFootage)
        let prompt = CloudStudio.prompt(job(.realistic3D), voicePath: nil, imagePaths: [])
        #expect(prompt.contains("photorealistic commercial") && prompt.contains("Blender"))
    }

    @Test func paidKeysGoToTheVaultScopedToTheirHostsAndFollowChanges() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        let s = try await studio(rig, api)
        try await rig.credentials.put(CloudKeys.vizard, "viz-1")
        try await rig.credentials.put(CloudKeys.adobeClientId, "adobe-id")
        try await rig.credentials.put(CloudKeys.adobeClientSecret, "adobe-secret")
        _ = try await s.start(job())
        #expect(Set(api.secrets.values.map(\.name)) == ["VIZARDAI_API_KEY", "FIREFLY_SERVICES_CLIENT_ID", "FIREFLY_SERVICES_CLIENT_SECRET"])
        #expect(api.secrets.values.first { $0.name == "VIZARDAI_API_KEY" }?.hosts == ["elb-api.vizard.ai"])
        let secret = try #require(api.secrets.values.first { $0.name == "FIREFLY_SERVICES_CLIENT_SECRET" })
        #expect(secret.body && !secret.header && secret.hosts == ["ims-na1.adobelogin.com"])
        #expect(api.prompts.last?.contains("VIZARDAI_API_KEY") == true && api.prompts.last?.contains("viz-1") == false)   // names only, never values

        // Unchanged keys are not sent again; a changed one replaces the old, a removed one is deleted.
        _ = try await s.start(job())
        #expect(api.deletedSecrets.isEmpty && api.secrets.count == 3)
        try await rig.credentials.put(CloudKeys.vizard, "viz-2")
        try await rig.credentials.delete(CloudKeys.adobeClientSecret)
        _ = try await s.start(job())
        #expect(api.deletedSecrets.count == 3)
        #expect(api.secrets.values.map(\.name) == ["VIZARDAI_API_KEY"] && api.secrets.values.first?.value == "viz-2")
    }

    @Test func clippingNeedsALinkAndAVizardKey() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        let s = try await studio(rig, api)
        var clip = job(.clipLongVideo)
        await #expect(throws: AiException.self) { try await s.start(clip) }
        clip.link = "https://youtu.be/abc"
        await #expect { try await s.start(clip) } throws: { ($0 as? AiException)?.error == .notConfigured }
        try await rig.credentials.put(CloudKeys.vizard, "viz")
        _ = try await s.start(clip)
        #expect(api.prompts.last?.contains("https://youtu.be/abc") == true)
    }

    @Test func footageIsUploadedInOrderUnderItsOwnFolder() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        let s = try await studio(rig, api)
        let dir = try tempDirectory()
        let a = dir.appendingPathComponent("a.mov"), b = dir.appendingPathComponent("b.jpg")
        try Data([1]).write(to: a); try Data([2]).write(to: b)
        var edit = job(.editFootage)
        await #expect(throws: AiException.self) { try await s.start(edit) }
        edit.footage = [("take.mov", a.path), ("photo.jpg", b.path)]
        _ = try await s.start(edit)
        #expect(api.uploads.suffix(2) == ["01-take.mov", "02-photo.jpg"])
        #expect(api.prompts.last?.contains("/mnt/session/uploads/footage/01-take.mov, /mnt/session/uploads/footage/02-photo.jpg") == true)
    }

    @Test func aSessionThatLeavesNoVideoFailsWithTheAgentsReason() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        api.outputs = []
        let s = try await studio(rig, api)
        let session = try await s.start(job())
        await #expect { try await s.finish(session) } throws: { ($0 as? AiException)?.message.contains("ffmpeg is missing") == true }
        #expect(await rig.ledger().first?.succeeded == false)
    }

    @Test func theSpendingCapStopsTheSession() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        api.states = [.budgetReached]
        let s = try await studio(rig, api)
        let session = try await s.start(job())
        await #expect { try await s.finish(session) } throws: { ($0 as? AiException)?.error == .quota }
        #expect(api.interrupted == 1)
        #expect(await s.isOver(session))
    }

    @Test func aSessionStillWorkingIsNotOver() async throws {
        let rig = try Rig(), api = FakeManagedAgents()
        api.states = [.working]
        let s = try await studio(rig, api)
        #expect(await s.isOver("sesn_1") == false)
    }
}
