import Testing
import Foundation
import NexioDomain
@testable import NexioData

/// Records what the provider adapters send and answers with a fixed body, so no real network is used.
final class RecordingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seen: [(url: String, body: [String: Any])] = []
    nonisolated(unsafe) static var answer = #"{"data":{"id":"task1"}}"#
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        }
        Self.seen.append((request.url?.absoluteString ?? "", ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func factory() -> DefaultAiClientFactory {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [RecordingProtocol.self]
        return DefaultAiClientFactory(session: URLSession(configuration: c))
    }
}

@Suite(.serialized) struct PresenterAndVoiceTests {
    private let face = VideoReference(id: "presenter", role: "the presenter", image: ImageInput(mimeType: "image/jpeg", bytes: Data([1, 2, 3])))

    private func kling(model: String, references: [VideoReference], firstFrame: ImageInput? = nil) async throws -> (url: String, body: [String: Any]) {
        RecordingProtocol.seen = []; RecordingProtocol.answer = #"{"data":{"id":"task1","task_id":"t1"},"code":0}"#
        let client = try RecordingProtocol.factory().create(provider: AIProvider(id: 1, type: .kling, name: "Kling", baseUrl: "https://api-singapore.klingai.com"), apiKey: model.hasPrefix("kling-v") ? "ak:sk" : "single-key")
        _ = try await client.startVideo(VideoRequest(model: model, prompt: "The presenter walks in", aspectWidth: 9, aspectHeight: 16, durationSeconds: 5, referenceImage: firstFrame, references: references))
        return try #require(RecordingProtocol.seen.last)
    }

    @Test func theFaceIsAnAppearanceReferenceNotTheOpeningFrame() async throws {
        let sent = try await kling(model: "kling-4.0", references: [face])
        #expect(sent.url.hasSuffix("/omni-video/kling-4.0"))
        let contents = try #require(sent.body["contents"] as? [[String: Any]])
        #expect(contents.contains { $0["type"] as? String == "refer_image" && $0["id"] as? String == "presenter" })
        #expect(!contents.contains { $0["type"] as? String == "first_frame" })                      // the clip never opens on the photo
        #expect((contents.first?["text"] as? String)?.contains("@presenter") == true)
        #expect((sent.body["settings"] as? [String: Any])?["aspect_ratio"] as? String == "9:16")
    }

    @Test func aLaterSceneOpensOnThePreviousCutAndStillKeepsTheFace() async throws {
        let sent = try await kling(model: "kling-4.0", references: [face], firstFrame: ImageInput(mimeType: "image/jpeg", bytes: Data([9])))
        let contents = try #require(sent.body["contents"] as? [[String: Any]])
        #expect(contents.contains { $0["type"] as? String == "first_frame" } && contents.contains { $0["type"] as? String == "refer_image" })
    }

    @Test func anOlderModelNeverGetsTheFacePhotoAsAFrame() async throws {
        for model in ["kling-3.0", "kling-v2-master"] {
            RecordingProtocol.seen = []
            await #expect { try await kling(model: model, references: [face]) } throws: { ($0 as? AiException)?.error == .invalidRequest }
            #expect(RecordingProtocol.seen.isEmpty)                                                 // nothing was sent, so the photo is not in any video
        }
    }

    @Test func aProductOnlyReferenceIsLeftOutOnAnOlderModel() async throws {
        let product = VideoReference(id: "product", role: "the product", image: ImageInput(mimeType: "image/jpeg", bytes: Data([4])))
        let sent = try await kling(model: "kling-3.0", references: [product])
        #expect(sent.url.hasSuffix("/text-to-video/kling-3.0"))
    }

    @Test func klingsRefusalsAndLimitsBecomeClearSentences() {
        #expect(KlingClient.friendly("Task failed: sensitive content detected") == KlingClient.moderationRefused)
        #expect(KlingClient.friendly("too many concurrent tasks") == KlingClient.limitReached)
        #expect(KlingClient.friendly("something else") == "something else")
    }

    private func eleven(model: String, language: String?) async throws -> [String: Any] {
        RecordingProtocol.seen = []; RecordingProtocol.answer = "{}"
        let client = try RecordingProtocol.factory().create(provider: AIProvider(id: 2, type: .elevenlabs, name: "ElevenLabs", baseUrl: "https://api.elevenlabs.io"), apiKey: "xi")
        _ = try await client.speech(SpeechRequest(model: model, voice: "JBFqnCBsd6RMkjVDRZzb", text: "Salom", language: language))
        return try #require(RecordingProtocol.seen.last).body
    }

    @Test func uzbekTextGoesToAModelThatSpeaksIt() async throws {
        let body = try await eleven(model: "eleven_multilingual_v2", language: "uz")
        #expect(body["model_id"] as? String == "eleven_v3" && body["language_code"] as? String == "uz")
        #expect((body["voice_settings"] as? [String: Any])?["stability"] as? Double == 0.5)
    }

    @Test func otherLanguagesKeepTheChosenModel() async throws {
        let body = try await eleven(model: "eleven_multilingual_v2", language: "ru")
        #expect(body["model_id"] as? String == "eleven_multilingual_v2" && body["language_code"] == nil)
    }
}
