import Testing
import Foundation
import NexioDomain
@testable import NexioData
@testable import NexioUI

@Suite(.serialized) struct MetaAiTests {
    private func client() -> OpenAiClient { OpenAiClient(session: StubProtocol.session(), baseUrl: "https://api.meta.ai", apiKey: "meta-secret", sendsImageSize: false) }

    @Test func theProviderTypeUsesTheDocumentedAddressAndAnOpenAiStyleClient() throws {
        #expect(ProviderType.metaAi.defaultBaseUrl == "https://api.meta.ai")
        let p = AIProvider(type: .metaAi, name: "Meta", baseUrl: "")
        #expect(try DefaultAiClientFactory().create(provider: p, apiKey: "k") is OpenAiClient)
        #expect(DefaultAiClientFactory.normalizedBase("https://api.meta.ai/v1") == "https://api.meta.ai")   // the pasted /v1 is dropped; the adapter adds it
    }

    @Test func anImageRequestSendsOnlyModelPromptAndCountWithTheShapeInTheText() async throws {
        StubProtocol.seen = []
        let png = Data("PNGDATA".utf8).base64EncodedString()
        StubProtocol.handler = { _ in (200, "{\"data\":[{\"b64_json\":\"\(png)\"}]}") }
        let image = try await client().generateImage(ImageRequest(model: "muse-image-1.0", prompt: "A latte on a wooden table", aspectWidth: 4, aspectHeight: 5))
        #expect(String(decoding: image.bytes, as: UTF8.self) == "PNGDATA")
        let req = try #require(StubProtocol.seen.first)
        #expect(req.url?.absoluteString == "https://api.meta.ai/v1/images/generations" && req.value(forHTTPHeaderField: "Authorization") == "Bearer meta-secret")
        let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["model"] as? String == "muse-image-1.0" && body["n"] as? Int == 1 && body["size"] == nil)
        #expect((body["prompt"] as? String)?.contains("A latte on a wooden table") == true && (body["prompt"] as? String)?.contains("4:5") == true)
    }

    @Test func aSignedUrlAnswerIsDownloadedToo() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { req in req.url?.path == "/v1/images/generations" ? (200, #"{"data":[{"url":"https://api.meta.ai/files/signed-abc"}]}"#) : (200, "IMG") }
        let image = try await client().generateImage(ImageRequest(model: "muse-image-1.0", prompt: "x", aspectWidth: 1, aspectHeight: 1))
        #expect(String(decoding: image.bytes, as: UTF8.self) == "IMG")
    }

    @Test func otherOpenAiStyleProvidersStillSendASize() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"data":[{"b64_json":"AAAA"}]}"#) }
        let openai = OpenAiClient(session: StubProtocol.session(), baseUrl: "https://api.openai.com", apiKey: "k")
        _ = try await openai.generateImage(ImageRequest(model: "gpt-image", prompt: "x", aspectWidth: 9, aspectHeight: 16))
        let body = try #require(try JSONSerialization.jsonObject(with: StubProtocol.seen[0].httpBody ?? Data()) as? [String: Any])
        #expect(body["size"] as? String == "1024x1536")
    }

    @Test func museModelsAreSortedIntoTheRightJobs() {
        #expect(ModelHeuristics.capabilities(of: "muse-image-1.0").image && !ModelHeuristics.capabilities(of: "muse-image-1.0").text)
        #expect(ModelHeuristics.capabilities(of: "muse-spark-1.3").text)
        #expect(!ModelHeuristics.capabilities(of: "sam-3.1").text)                       // segmentation, not a chat model
        #expect(!ModelHeuristics.capabilities(of: "muse-voice-transcribe").text)
        #expect(!ModelHeuristics.capabilities(of: "muse-image-1.0").video)               // Meta has no video generation API
    }
}
