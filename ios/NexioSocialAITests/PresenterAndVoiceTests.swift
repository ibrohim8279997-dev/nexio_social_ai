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

    @Test func kling3SendsTheFaceToItsOmniModelAsAReferenceNeverAsAFrame() async throws {
        let sent = try await kling(model: "kling-3.0", references: [face])
        #expect(sent.url.hasSuffix("/omni-video/kling-3.0-omni"))
        let contents = try #require(sent.body["contents"] as? [[String: Any]])
        #expect(contents.contains { $0["type"] as? String == "refer_image" && $0["id"] as? String == "presenter" })
        #expect(!contents.contains { $0["type"] as? String == "first_frame" })
        let settings = try #require(sent.body["settings"] as? [String: Any])
        #expect(settings["multi_shot"] as? Bool == false)                                       // one shot per clip
        #expect(settings["audio"] as? String == "off" && settings["aspect_ratio"] as? String == "9:16")
        // Plain Base64, as Kling asks, never a data: URL.
        #expect(contents.compactMap { $0["url"] as? String }.allSatisfy { !$0.hasPrefix("data:") })
    }

    @Test func theLegacyKeyPairNeverGetsTheFacePhotoAsAFrame() async throws {
        RecordingProtocol.seen = []
        await #expect { try await kling(model: "kling-v2-master", references: [face]) } throws: { ($0 as? AiException)?.error == .invalidRequest }
        #expect(RecordingProtocol.seen.isEmpty)                                                     // nothing was sent, so the photo is not in any video
    }

    @Test func elementsAndTheRenderOptionsGoToTheOmniEndpoint() throws {
        var r = VideoRequest(model: "kling-3.0", prompt: "@presenter fastens @product", aspectWidth: 9, aspectHeight: 16, durationSeconds: 7,
                             referenceImage: ImageInput(mimeType: "image/png", bytes: Data([7])),
                             elements: [VideoElement(id: "presenter", elementId: "111"), VideoElement(id: "product", elementId: "222")])
        r.options = VideoRenderOptions(resolution: "1080p", audio: "off", multiShot: false, omniModel: "kling-3.0-omni")
        let (path, body) = try KlingClient.v4Body(r)
        #expect(path == "/omni-video/kling-3.0-omni")
        let contents = try #require(body["contents"] as? [[String: Any]])
        #expect(contents.filter { $0["type"] as? String == "element" }.compactMap { $0["element_id"] as? String } == ["111", "222"])
        #expect(contents.first?["text"] as? String == "@presenter fastens @product")             // named in the prompt, nothing appended
        let settings = try #require(body["settings"] as? [String: Any])
        #expect(settings["resolution"] as? String == "1080p" && settings["duration"] as? Int == 7)
        #expect(settings["aspect_ratio"] == nil)                                                  // the shape comes from the first frame
    }

    @Test func aPlainKling3ShotIsTextToVideoWithItsPromptField() throws {
        let (path, body) = try KlingClient.v4Body(VideoRequest(model: "kling-3.0", prompt: "A wrist, macro", aspectWidth: 9, aspectHeight: 16, durationSeconds: 20))
        #expect(path == "/text-to-video/kling-3.0" && body["prompt"] as? String == "A wrist, macro")
        #expect((body["settings"] as? [String: Any])?["duration"] as? Int == 15)                 // Kling 3.0 makes at most 15 seconds
    }

    @Test func anElementIsBuiltFromAFrontalPhotoAndOthersAndAStillUsesElementsOnly() throws {
        let img = ImageInput(mimeType: "image/jpeg", bytes: Data([1]))
        let body = KlingClient.elementBody(ElementRequest(name: "A very long product name here", description: "d", frontal: img, others: [img, img, img, img], tag: "o_104"))
        #expect((body["element_name"] as? String)?.count == 20 && body["reference_type"] as? String == "image_refer")
        let list = try #require(body["element_image_list"] as? [String: Any])
        #expect(list["frontal_image"] as? String == Data([1]).base64EncodedString() && (list["refer_images"] as? [[String: Any]])?.count == 3)
        let (path, still) = try KlingClient.sceneFrameBody(SceneFrameRequest(model: "kling-3.0", prompt: "p", aspectWidth: 9, aspectHeight: 16,
                                                                             elements: [VideoElement(id: "presenter", elementId: "9")], resolution: "2k"))
        #expect(path == "/image-generation/kling-3.0")
        let contents = try #require(still["contents"] as? [[String: Any]])
        #expect(!contents.contains { $0["type"] as? String == "refer_image" })                   // the photo itself never goes in
        #expect((still["settings"] as? [String: Any])?["aspect_ratio"] as? String == "9:16")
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
