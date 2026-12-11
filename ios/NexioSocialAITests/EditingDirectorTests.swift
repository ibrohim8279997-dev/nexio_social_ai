import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioData
@testable import NexioUI

struct EditingToolsTests {
    private let tracks = [MusicCandidate(id: 7, name: "Slow piano", features: AudioFeatures(durationSeconds: 90, loudnessDb: -28, dynamicRangeDb: 8, tempoBpm: 70))]
    private func context(scenes: Bool = true) -> DirectorContext { DirectorContext(brief: "Cosy coffee promo", totalSeconds: 15, aspect: "9:16", allowScenes: scenes, tracks: tracks) }
    private func call(_ name: String, _ args: String = "{}") -> ToolCall { ToolCall(id: "1", name: name, argumentsJson: args) }
    private func run(_ c: ToolCall, _ state: inout EditingState, scenes: Bool = true) -> (ToolOutcome, [DirectorProposal]) {
        var proposals: [DirectorProposal] = []
        let out = EditingTools.apply(c, to: &state, context: context(scenes: scenes), proposals: &proposals)
        return (out, proposals)
    }

    @Test func scenesCanBeAddedUpdatedMovedAndRemovedWithTheirLimitsKept() {
        var s = EditingState()
        #expect(!run(call("add_scene", #"{"prompt":"Latte pour","seconds":4}"#), &s).0.isError)
        #expect(!run(call("add_scene", #"{"prompt":"Door opens","seconds":99,"number":1}"#), &s).0.isError)
        #expect(s.scenes.map(\.prompt) == ["Door opens", "Latte pour"] && s.scenes[0].seconds == VideoScene.maxSeconds)
        s.scenes[1].clipMediaId = 5
        #expect(!run(call("update_scene", #"{"number":2,"seconds":6}"#), &s).0.isError)
        #expect(s.scenes[1].seconds == 6 && s.scenes[1].clipMediaId == nil)          // a changed shot loses its old clip
        #expect(!run(call("move_scene", #"{"from":2,"to":1}"#), &s).0.isError)
        #expect(s.scenes.map(\.prompt) == ["Latte pour", "Door opens"])
        #expect(!run(call("remove_scene", #"{"number":1}"#), &s).0.isError && s.scenes.count == 1)
    }

    @Test func badArgumentsChangeNothingAndSayWhy() {
        var s = EditingState(scenes: [VideoScene(prompt: "a", seconds: 3)])
        let before = s
        for bad in [call("add_scene", #"{"prompt":"","seconds":4}"#), call("add_scene", #"{"seconds":4}"#), call("update_scene", #"{"number":9}"#),
                    call("remove_scene", #"{"number":0}"#), call("move_scene", #"{"from":1,"to":5}"#), call("add_text", #"{"text":"x","start":5,"end":2}"#),
                    call("add_text", #"{"text":"x","start":0,"end":999}"#), call("remove_text", #"{"number":1}"#), call("set_music", #"{"track_id":999}"#),
                    call("set_levels"), call("nope"), call("propose_generate_clips", #"{"numbers":[7]}"#)] {
            let (out, _) = run(bad, &s)
            #expect(out.isError && out.action == nil && !out.result.isEmpty, "\(bad.name)")
        }
        #expect(s == before)
    }

    @Test func sceneToolsAreUnavailableForPhotoVideos() {
        var s = EditingState()
        let (out, _) = run(call("add_scene", #"{"prompt":"x","seconds":3}"#), &s, scenes: false)
        #expect(out.isError && s.scenes.isEmpty)
        #expect(!EditingTools.specs(allowScenes: false).contains { $0.name == "add_scene" || $0.name.hasPrefix("propose") })
    }

    @Test func textMusicAndLevelsAreValidatedAndClamped() {
        var s = EditingState()
        #expect(!run(call("add_text", #"{"text":"SALE","start":1,"end":3,"position":"center"}"#), &s).0.isError)
        #expect(s.overlays.first?.position == .center)
        #expect(!run(call("add_text", #"{"text":"Hi","start":0,"end":2,"position":"weird"}"#), &s).0.isError && s.overlays[1].position == .bottom)
        #expect(!run(call("set_music", #"{"track_id":7}"#), &s).0.isError && s.musicTrackId == 7)
        #expect(!run(call("set_music"), &s).0.isError && s.musicTrackId == nil)
        _ = run(call("set_levels", #"{"voice":5,"music":-1}"#), &s)
        #expect(s.voiceVolume == 1 && s.musicVolume == 0)
        #expect(!run(call("set_caption", #"{"text":"Autumn latte"}"#), &s).0.isError && s.caption == "Autumn latte")
        #expect(run(call("set_caption", "{\"text\":\"\(String(repeating: "x", count: 500))\"}"), &s).0.isError)
        for _ in 0..<12 { _ = run(call("add_text", #"{"text":"x","start":0,"end":1}"#), &s) }
        #expect(s.overlays.count == EditingTools.maxOverlays)                             // capped
    }

    @Test func proposalsAreRecordedButNeverExecuted() {
        var s = EditingState(scenes: [VideoScene(prompt: "a", seconds: 3), VideoScene(prompt: "b", seconds: 3)])
        let before = s
        var proposals: [DirectorProposal] = []
        _ = EditingTools.apply(call("propose_generate_clips", #"{"numbers":[2,1,2,9]}"#), to: &s, context: context(), proposals: &proposals)
        _ = EditingTools.apply(call("propose_assemble"), to: &s, context: context(), proposals: &proposals)
        #expect(proposals == [.generateClips([1, 2]), .assemble])
        #expect(s == before)                                                              // nothing was changed or generated
    }
}

/// A provider that answers with a scripted tool call each round, then a final text.
private final class DirectorClient: AiClient, @unchecked Sendable {
    private let lock = NSLock()
    private var round = 0
    private(set) var requests: [CompletionRequest] = []
    let script: [[ToolCall]]
    let final: String
    init(script: [[ToolCall]], final: String = "Done: shortened the intro.") { self.script = script; self.final = final }
    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let r = lock.withLock { () -> Int in requests.append(request); round += 1; return round }
        let calls = r <= script.count ? script[r - 1] : []
        return Completion(text: calls.isEmpty ? final : "", usage: Usage(inputTokens: 10, outputTokens: 5, exact: true), toolCalls: calls)
    }
}

@Suite(.serialized) struct EditingDirectorTests {
    private func gateway(_ client: DirectorClient) async throws -> AiGateway {
        let rig = try Rig()
        let (_, model) = try await rig.addProvider("Alpha", client: FakeClient { _ in Completion(text: "", usage: Usage(inputTokens: 0, outputTokens: 0, exact: true)) })
        rig.factory.set(client, for: try #require(await rig.providers.providers().first).id)
        try await rig.assign(.video, model: model)
        return rig.gateway
    }
    private let ctx = DirectorContext(brief: "Cosy coffee", totalSeconds: 15, aspect: "9:16", allowScenes: true, tracks: [])
    private func call(_ id: String, _ name: String, _ args: String = "{}") -> ToolCall { ToolCall(id: id, name: name, argumentsJson: args) }

    @Test func theModelEditsThroughToolsAndEndsWithASummary() async throws {
        let client = DirectorClient(script: [
            [call("a", "add_scene", #"{"prompt":"Latte pour","seconds":4}"#), call("b", "add_text", #"{"text":"Autumn","start":0,"end":2}"#)],
            [call("c", "propose_generate_clips", #"{"numbers":[1]}"#)],
        ])
        let result = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "Make a cosy intro", state: EditingState(), context: ctx)
        #expect(result.state.scenes.map(\.prompt) == ["Latte pour"] && result.state.overlays.count == 1)
        #expect(result.proposals == [.generateClips([1])])
        #expect(result.actions.count == 3 && result.summary == "Done: shortened the intro." && !result.stoppedEarly)
        // The tools were offered, and each tool's answer was sent back to the model.
        #expect(client.requests[0].tools.contains { $0.name == "add_scene" })
        let second = try #require(client.requests.dropFirst().first)
        let answers = second.messages.last?.toolResults ?? []
        #expect(answers.map(\.callId) == ["a", "b"] && answers.allSatisfy { !$0.isError })
        #expect(second.messages.dropLast().last?.toolCalls.map(\.name) == ["add_scene", "add_text"])
    }

    @Test func aBadCallIsAnsweredWithAnErrorSoTheModelCanTryAgain() async throws {
        let client = DirectorClient(script: [[call("a", "remove_scene", #"{"number":9}"#)], [call("b", "add_scene", #"{"prompt":"ok","seconds":3}"#)]])
        let result = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "x", state: EditingState(), context: ctx)
        let firstAnswer = try #require(client.requests[1].messages.last?.toolResults.first)
        #expect(firstAnswer.isError && firstAnswer.callId == "a")
        #expect(result.state.scenes.count == 1 && result.actions.count == 1)
    }

    @Test func aModelThatNeverStopsIsCutOffByTheLimits() async throws {
        let endless = Array(repeating: [call("x", "get_state")], count: 50)
        let client = DirectorClient(script: endless)
        let result = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "x", state: EditingState(), context: ctx)
        #expect(result.stoppedEarly && client.requests.count == EditingDirector.maxRounds)
    }

    @Test func tooManyCallsInOneRoundAreRefusedPastTheLimit() async throws {
        let many = (0..<(EditingDirector.maxCalls + 5)).map { call("c\($0)", "add_text", #"{"text":"x","start":0,"end":1}"#) }
        let client = DirectorClient(script: [many])
        let result = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "x", state: EditingState(), context: ctx)
        let answers = try #require(client.requests[1].messages.last?.toolResults)
        #expect(answers.count == many.count && answers.suffix(5).allSatisfy(\.isError))
        #expect(result.state.overlays.count <= EditingTools.maxOverlays)
    }

    @Test func theDirectorStartsFromACopyAndTheOriginalIsUntouched() async throws {
        let original = EditingState(scenes: [VideoScene(prompt: "keep me", seconds: 5)])
        let client = DirectorClient(script: [[call("a", "remove_scene", #"{"number":1}"#)]])
        let result = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "drop it", state: original, context: ctx)
        #expect(result.state.scenes.isEmpty && original.scenes.count == 1)               // the owner can put `original` back
    }

    @Test func thePromptCarriesTheOwnersWordsTheStateAndTheTracks() async throws {
        let tracks = [MusicCandidate(id: 7, name: "Slow piano", features: AudioFeatures(durationSeconds: 90, loudnessDb: -28, dynamicRangeDb: 8, tempoBpm: 70))]
        let client = DirectorClient(script: [])
        _ = try await EditingDirector(gateway: try await gateway(client)).run(instruction: "make it calmer", state: EditingState(caption: "Hello"),
                                                                              context: DirectorContext(brief: "Cosy coffee", totalSeconds: 15, aspect: "9:16", allowScenes: true, tracks: tracks))
        let prompt = try #require(client.requests.first?.messages.first?.text)
        #expect(prompt.contains("make it calmer") && prompt.contains("Cosy coffee") && prompt.contains("Caption: Hello") && prompt.contains("id 7") && prompt.contains("not listened to"))
        #expect(client.requests[0].system.contains("cannot hear audio") && client.requests[0].system.contains("cannot generate clips"))
    }
}

@Suite(.serialized) struct ToolUseRequestShapeTests {
    private let spec = ToolSpec(name: "add_text", description: "Add text", schemaJson: #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#)
    private func history() -> [ChatMessage] {
        [.user("edit it"), .assistant("", toolCalls: [ToolCall(id: "tu_1", name: "add_text", argumentsJson: #"{"text":"Hi"}"#, signature: "SIG")]),
         .toolResults([ToolResult(callId: "tu_1", name: "add_text", content: "Text layer 1 added.")])]
    }

    @Test func anthropicSendsToolsAndReadsToolUse() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"stop_reason":"tool_use","content":[{"type":"text","text":"Adding."},{"type":"tool_use","id":"toolu_9","name":"add_text","input":{"text":"Autumn"}}],"usage":{"input_tokens":10,"output_tokens":4}}"#) }
        let client = AnthropicClient(session: StubProtocol.session(), baseUrl: "https://api.anthropic.com", apiKey: "k")
        let done = try await client.complete(CompletionRequest(model: "claude-x", system: "s", messages: history(), tools: [spec]))
        #expect(done.toolCalls.count == 1 && done.toolCalls[0].id == "toolu_9" && done.toolCalls[0].name == "add_text")
        #expect(done.toolCalls[0].arguments["text"] as? String == "Autumn" && done.text == "Adding.")

        let body = try #require(try JSONSerialization.jsonObject(with: StubProtocol.seen[0].httpBody ?? Data()) as? [String: Any])
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools[0]["name"] as? String == "add_text" && (tools[0]["input_schema"] as? [String: Any])?["type"] as? String == "object")
        let messages = try #require(body["messages"] as? [[String: Any]])
        let assistant = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(assistant.count == 1 && assistant[0]["type"] as? String == "tool_use" && assistant[0]["id"] as? String == "tu_1")   // no empty text block
        let user = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(user.count == 1 && user[0]["type"] as? String == "tool_result" && user[0]["tool_use_id"] as? String == "tu_1" && user[0]["content"] as? String == "Text layer 1 added.")
    }

    @Test func anErrorAnswerIsMarkedAsAnErrorForClaude() async throws {
        StubProtocol.seen = []
        StubProtocol.handler = { _ in (200, #"{"content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1,"output_tokens":1}}"#) }
        let client = AnthropicClient(session: StubProtocol.session(), baseUrl: "https://api.anthropic.com", apiKey: "k")
        _ = try await client.complete(CompletionRequest(model: "m", system: "", messages: [.user("x"), .assistant("", toolCalls: [ToolCall(id: "t", name: "n", argumentsJson: "{}")]),
                                                                                          .toolResults([ToolResult(callId: "t", name: "n", content: "bad", isError: true)])]))
        let body = try #require(try JSONSerialization.jsonObject(with: StubProtocol.seen[0].httpBody ?? Data()) as? [String: Any])
        #expect(body["tools"] == nil)
        let user = try #require(((body["messages"] as? [[String: Any]])?[2]["content"]) as? [[String: Any]])
        #expect(user[0]["is_error"] as? Bool == true)
    }
}

/// Proves nothing is pinned to one model: each kind of job goes to whichever model the owner set up for it.
@Suite(.serialized) struct ModelRoutingTests {
    private final class Spy: AiClient, @unchecked Sendable {
        private let lock = NSLock(); private var log: [String] = []
        let name: String
        init(_ name: String) { self.name = name }
        var calls: [String] { lock.withLock { log } }
        func listModels() async throws -> [DiscoveredModel] { [] }
        func complete(_ request: CompletionRequest) async throws -> Completion { lock.withLock { log.append("text:\(request.model)") }; return Completion(text: "ok", usage: Usage(inputTokens: 1, outputTokens: 1, exact: true)) }
        func startVideo(_ request: VideoRequest) async throws -> String { lock.withLock { log.append("video:\(request.model)") }; return "job" }
    }

    private func setUp() async throws -> (rig: Rig, claude: Spy, openai: Spy) {
        let rig = try Rig()
        let claude = Spy("claude"), openai = Spy("openai")
        let a = try await rig.providers.saveProvider(AIProvider(type: .anthropic, name: "Anthropic", baseUrl: "https://a.example"))
        let b = try await rig.providers.saveProvider(AIProvider(type: .kling, name: "Kling", baseUrl: "https://g.example"))
        for id in [a, b] { try await rig.credentials.put(CredentialAlias.provider(id), "k") }
        let opus = try await rig.providers.saveModel(AIModel(providerId: a, modelId: "claude-opus-5-5"))
        var omni = AIModel(providerId: b, modelId: "video-model-x"); omni.supportsText = false; omni.supportsVideo = true
        _ = try await rig.providers.saveModel(omni)
        var openaiText = AIModel(providerId: b, modelId: "gpt-5"); openaiText.selected = true
        _ = try await rig.providers.saveModel(openaiText)
        rig.factory.set(claude, for: a); rig.factory.set(openai, for: b)
        try await rig.assign(.video, model: opus)
        return (rig, claude, openai)
    }

    @Test func textGoesToTheModelSetOnTheAgentEvenWhenAnotherProviderComesFirst() async throws {
        let (rig, claude, openai) = try await setUp()
        _ = try await rig.gateway.complete(role: .video, system: "s", messages: [.user("hi")])
        #expect(claude.calls == ["text:claude-opus-5-5"] && openai.calls.isEmpty)
    }

    @Test func videoClipsGoToTheVideoModelBecauseTheAgentsModelCannotMakeVideo() async throws {
        let (rig, claude, openai) = try await setUp()
        let job = try await rig.gateway.startVideo(role: .video, prompt: "p", aspectWidth: 9, aspectHeight: 16, seconds: 5, reference: nil)
        #expect(openai.calls == ["video:video-model-x"] && claude.calls.isEmpty)
        #expect(job.label == "Kling / video-model-x")
    }

    @Test func aVideoModelOfAnotherProviderIsNeverUsed() async throws {
        let rig = try Rig()
        let spy = Spy("openai")
        let b = try await rig.providers.saveProvider(AIProvider(type: .openai, name: "OpenAI", baseUrl: "https://g.example"))
        try await rig.credentials.put(CredentialAlias.provider(b), "k")
        var sora = AIModel(providerId: b, modelId: "sora-x"); sora.supportsVideo = true; sora.selected = true
        _ = try await rig.providers.saveModel(sora)
        rig.factory.set(spy, for: b)
        await #expect(throws: AiException.self) { try await rig.gateway.startVideo(role: .video, prompt: "p", aspectWidth: 9, aspectHeight: 16, seconds: 5, reference: nil) }
        #expect(spy.calls.isEmpty)
    }

    @Test func theRoutesShownToTheOwnerMatchWhatTheCallsDo() async throws {
        let (rig, _, _) = try await setUp()
        #expect(await rig.gateway.route(role: .video, capability: .text) == "Anthropic / claude-opus-5-5")
        #expect(await rig.gateway.route(role: .video, capability: .video) == "Kling / video-model-x")
        #expect(await rig.gateway.route(role: .video, capability: .speech) == nil)       // nothing set up for speech
    }

    @Test func changingTheAgentsModelChangesWhereTextGoes() async throws {
        let (rig, claude, openai) = try await setUp()
        let providers = try await rig.providers.providers()
        let openaiProvider = try #require(providers.first { $0.type == .kling })
        let models = try await rig.providers.modelsOf(openaiProvider.id)
        let openaiText = try #require(models.first { $0.modelId == "gpt-5" })
        try await rig.assign(.video, model: openaiText.id)
        _ = try await rig.gateway.complete(role: .video, system: "s", messages: [.user("hi")])
        #expect(openai.calls == ["text:gpt-5"] && claude.calls.isEmpty)
    }

    @Test func theDirectorUsesTheAgentsModelAndReportsIt() async throws {
        let (rig, claude, openai) = try await setUp()
        let result = try await EditingDirector(gateway: rig.gateway).run(instruction: "x", state: EditingState(), context: DirectorContext(brief: "b", totalSeconds: 10, aspect: "9:16", allowScenes: true, tracks: []))
        #expect(claude.calls == ["text:claude-opus-5-5"] && openai.calls.isEmpty)
        #expect(result.modelLabel == "Anthropic / claude-opus-5-5")
    }
}
