import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioData
@testable import NexioUI

/// Answers requests from a closure and keeps what it saw, with the body readable for multipart checks.
@Suite(.serialized) struct ElevenLabsClientTests {
    private func client() -> ElevenLabsClient { ElevenLabsClient(session: StubProtocol.session(), baseUrl: "https://api.elevenlabs.io", apiKey: "xi-secret") }

    @Test func onlyModelsThatCanSpeakAreListed() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"[{"model_id":"eleven_multilingual_v2","name":"Multilingual v2","can_do_text_to_speech":true},{"model_id":"eleven_sts_old","name":"Speech to speech","can_do_text_to_speech":false}]"#) }
        let models = try await client().listModels()
        #expect(models.map(\.id) == ["eleven_multilingual_v2"])
        let req = try #require(StubProtocol.seen.first)
        #expect(req.url?.absoluteString == "https://api.elevenlabs.io/v1/models" && req.value(forHTTPHeaderField: "xi-api-key") == "xi-secret")
    }

    @Test func speechPostsTextAndModelToTheVoiceAndReturnsTheAudio() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, "AUDIO-BYTES") }
        let out = try await client().speech(SpeechRequest(model: "eleven_multilingual_v2", voice: "abc123XYZ", text: "Salom dunyo"))
        #expect(String(decoding: out.bytes, as: UTF8.self) == "AUDIO-BYTES" && out.mimeType == "audio/mpeg")
        let req = try #require(StubProtocol.seen.first)
        #expect(req.httpMethod == "POST" && req.url?.path == "/v1/text-to-speech/abc123XYZ" && req.url?.query == "output_format=mp3_44100_128")
        let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["text"] as? String == "Salom dunyo" && body["model_id"] as? String == "eleven_multilingual_v2")
    }

    @Test func aVoiceIdThatCouldChangeThePathIsRefusedBeforeAnyRequest() async throws {
        StubProtocol.seen = []
        for bad in ["", "  ", "../models", "a/b", "id?x=1", "id with space"] {
            await #expect(throws: (any Error).self) { try await client().speech(SpeechRequest(model: "m", voice: bad, text: "x")) }
        }
        #expect(StubProtocol.seen.isEmpty)
    }

    @Test func aSampleIsUploadedAsMultipartAndTheVoiceIdComesBack() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"voice_id":"VOICE42","requires_verification":false}"#) }
        let id = try await client().cloneVoice(name: "My voice", sample: Data("RIFFsample".utf8), fileName: "me.m4a", mimeType: "audio/mp4")
        #expect(id == "VOICE42")
        let req = try #require(StubProtocol.seen.first)
        #expect(req.url?.path == "/v1/voices/add" && req.value(forHTTPHeaderField: "xi-api-key") == "xi-secret")
        #expect(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains(#"name="name""#) && body.contains("My voice"))
        #expect(body.contains(#"name="files"; filename="me.m4a""#) && body.contains("Content-Type: audio/mp4") && body.contains("RIFFsample"))
    }

    @Test func aVoiceThatNeedsVerificationIsNotTreatedAsReady() async throws {
        StubProtocol.handler = { _ in (200, #"{"voice_id":"V","requires_verification":true}"#) }
        await #expect(throws: (any Error).self) { try await client().cloneVoice(name: "n", sample: Data("x".utf8), fileName: "a.m4a", mimeType: "audio/mp4") }
    }

    @Test func aRefusalFromTheProviderIsPassedOnAsAnError() async throws {
        StubProtocol.handler = { _ in (401, #"{"detail":{"status":"invalid_api_key","message":"Invalid API key"}}"#) }
        let error = await #expect(throws: AiException.self) { try await client().listModels() }
        #expect(error?.error == .auth)
    }

    @Test func deletingAVoiceUsesDeleteAndAGuardedPath() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, "{}") }
        try await client().deleteVoice("VOICE42")
        try await client().deleteVoice("../x")   // refused silently, nothing sent
        #expect(StubProtocol.seen.count == 1 && StubProtocol.seen[0].httpMethod == "DELETE" && StubProtocol.seen[0].url?.path == "/v1/voices/VOICE42")
    }

    @Test func elevenLabsModelsAreMarkedAsSpeechNotText() {
        let c = ModelHeuristics.capabilities(of: "eleven_multilingual_v2")
        #expect(c.speech && !c.text)
        #expect(!ModelHeuristics.capabilities(of: "scribe_v1").text)
    }

    @Test func theFactoryBuildsAnElevenLabsClientForThatProviderType() throws {
        let p = AIProvider(type: .elevenlabs, name: "EL", baseUrl: "")
        #expect(try DefaultAiClientFactory().create(provider: p, apiKey: "k") is ElevenLabsClient)
        #expect(ProviderType.elevenlabs.defaultBaseUrl == "https://api.elevenlabs.io")
    }
}

private final class SpeechSpy: AiClient, @unchecked Sendable {
    private let lock = NSLock(); private var voices: [String] = []
    var calls: [String] { lock.withLock { voices } }
    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion { throw AiException.unsupported(.text) }
    func speech(_ request: SpeechRequest) async throws -> GeneratedSpeech {
        lock.withLock { voices.append(request.voice) }
        return GeneratedSpeech(bytes: Data("ok".utf8), mimeType: "audio/mpeg")
    }
}

struct ClonedVoiceRoutingTests {
    private func setUp() async throws -> (Rig, other: SpeechSpy, eleven: SpeechSpy) {
        let rig = try Rig()
        let other = SpeechSpy(), eleven = SpeechSpy()
        // A speech-capable provider that comes first, and ElevenLabs second.
        for (type, name, spy, model) in [(ProviderType.openaiCompatible, "OpenAI", other, "tts-1"), (.elevenlabs, "EL", eleven, "eleven_multilingual_v2")] as [(ProviderType, String, SpeechSpy, String)] {
            let pid = try await rig.providers.saveProvider(AIProvider(type: type, name: name, baseUrl: "https://\(name.lowercased()).example"))
            try await rig.credentials.put(CredentialAlias.provider(pid), "k")
            var m = AIModel(providerId: pid, modelId: model); m.supportsText = false; m.supportsSpeech = true
            _ = try await rig.providers.saveModel(m)
            rig.factory.set(spy, for: pid)
        }
        return (rig, other, eleven)
    }

    @Test func aClonedVoiceIsNeverSentToAnotherProvider() async throws {
        let (rig, other, eleven) = try await setUp()
        _ = try await rig.gateway.speech(role: .video, voice: "MYCLONE", text: "hello", only: .elevenlabs)
        #expect(eleven.calls == ["MYCLONE"] && other.calls.isEmpty)
    }

    @Test func withoutAnElevenLabsProviderAClonedVoiceFailsInsteadOfFallingBack() async throws {
        let rig = try Rig()
        let spy = SpeechSpy()
        let pid = try await rig.providers.saveProvider(AIProvider(type: .openaiCompatible, name: "OpenAI", baseUrl: "https://o.example"))
        try await rig.credentials.put(CredentialAlias.provider(pid), "k")
        var m = AIModel(providerId: pid, modelId: "tts-1"); m.supportsText = false; m.supportsSpeech = true
        _ = try await rig.providers.saveModel(m); rig.factory.set(spy, for: pid)
        await #expect(throws: AiException.self) { try await rig.gateway.speech(role: .video, voice: "MYCLONE", text: "hello", only: .elevenlabs) }
        #expect(spy.calls.isEmpty)
    }

    @Test func cloningNeedsAnElevenLabsProviderWithAKey() async throws {
        let rig = try Rig()
        await #expect(throws: AiException.self) { try await rig.gateway.cloneVoice(name: "n", sample: Data("x".utf8), fileName: "a.m4a", mimeType: "audio/mp4") }
    }
}
