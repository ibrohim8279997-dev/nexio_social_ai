import Testing
import Foundation
import NexioDomain
import NexioStore

/// A provider that answers by what it was asked, so the planning, work, review and summary calls can each be scripted.
private final class ScriptClient: AiClient, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [CompletionRequest] = []
    private let answer: @Sendable (_ request: CompletionRequest, _ prompt: String, _ isReview: Bool, _ nth: Int) throws -> String
    init(_ answer: @escaping @Sendable (CompletionRequest, String, Bool, Int) throws -> String) { self.answer = answer }

    var requests: [CompletionRequest] { lock.withLock { log } }
    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        let prompt = request.messages.last?.text ?? ""
        let nth = lock.withLock { log.append(request); return log.count }
        let text = try answer(request, prompt, prompt.contains("Review this work"), nth)
        return Completion(text: text, usage: Usage(inputTokens: 100, outputTokens: 50, exact: true))
    }
}

struct AgentEngineTests {
    private let plan = #"{"summary":"s","steps":[{"agent":"CONTENT","title":"Write caption","brief":"Write one caption"}]}"#
    private let pass = #"{"verdict":"pass","notes":""}"#
    private let reject = #"{"verdict":"reject","notes":"Invented a discount."}"#

    private func engine(_ rig: Rig, client: ScriptClient) async throws -> AgentEngine {
        let (_, model) = try await rig.addProvider("Alpha", client: FakeClient { _ in Completion(text: "", usage: Usage(inputTokens: 0, outputTokens: 0, exact: true)) })
        rig.factory.set(client, for: try #require(await rig.providers.providers().first).id)
        for role in AgentRole.allCases { try await rig.assign(role, model: model) }
        return AgentEngine(gateway: rig.gateway, agents: rig.agents, brand: SqlBrandRepository(rig.db), settings: SqlSettingsRepository(rig.db), activity: rig.activity)
    }

    private func tasks(_ rig: Rig) async -> [AgentTask] { await first(rig.agents.observeTasks(limit: 100)) ?? [] }

    // MARK: Review verdicts

    @Test func onlyAClearPassCountsAsAPass() {
        #expect(AgentEngine.parseReview(pass).passed)
        #expect(AgentEngine.parseReview("Sure!\n```json\n\(pass)\n```").passed)               // fenced and chatty
        #expect(!AgentEngine.parseReview(reject).passed && AgentEngine.parseReview(reject).notes == "Invented a discount.")
        #expect(!AgentEngine.parseReview("looks fine to me").passed)                           // unreadable is never a pass
        #expect(!AgentEngine.parseReview(#"{"verdict":"maybe"}"#).passed)
        #expect(!AgentEngine.parseReview(#"{"verdict":"reject"}"#).notes.isEmpty)               // a rejection always says something
    }

    // MARK: The quality loop

    @Test func workThatPassesReviewIsCompletedInOneAttempt() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, isReview, _ in isReview ? self.pass : "Fresh caption" }
        let task = try await engine(rig, client: client).runSpecialist(.content, title: "Caption", brief: "Write one")
        #expect(task.status == .completed && task.attempts == 1 && task.output == "Fresh caption")
        #expect(client.requests.count == 2)   // the work and its review
    }

    @Test func rejectedWorkIsCorrectedAndThenAccepted() async throws {
        let rig = try Rig()
        let reviews = Counter()
        let client = ScriptClient { _, prompt, isReview, _ in
            if isReview { return reviews.next() == 1 ? self.reject : self.pass }
            return prompt.contains("returned by Quality Control") ? "Honest caption" : "Caption with fake discount"
        }
        let task = try await engine(rig, client: client).runSpecialist(.content, title: "Caption", brief: "Write one")
        #expect(task.status == .completed && task.attempts == 2 && task.output == "Honest caption")
        #expect(client.requests.contains { ($0.messages.last?.text ?? "").contains("Invented a discount.") })   // the reviewer's notes reached the writer
    }

    @Test func workStillRejectedAfterTheRetriesWaitsForTheOwner() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, isReview, _ in isReview ? self.reject : "Bad caption" }
        let task = try await engine(rig, client: client).runSpecialist(.content, title: "Caption", brief: "Write one")
        #expect(task.status == .waitingApproval && task.attempts == AgentEngine.maxAttempts)
        #expect(task.reviewNotes == "Invented a discount.")
        #expect(client.requests.count == AgentEngine.maxAttempts * 2)   // bounded: no endless loop
    }

    @Test func outputCutOffByTheProviderNeverPassesReview() async throws {
        let rig = try Rig()
        let truncating = TruncatingClient()
        let (_, model) = try await rig.addProvider("Alpha", client: FakeClient { _ in Completion(text: "", usage: Usage(inputTokens: 0, outputTokens: 0, exact: true)) })
        rig.factory.set(truncating, for: try #require(await rig.providers.providers().first).id)
        for role in AgentRole.allCases { try await rig.assign(role, model: model) }
        let engine = AgentEngine(gateway: rig.gateway, agents: rig.agents, brand: SqlBrandRepository(rig.db), settings: SqlSettingsRepository(rig.db), activity: rig.activity)
        let task = try await engine.runSpecialist(.content, title: "Caption", brief: "Write one")
        #expect(task.status == .waitingApproval)
        #expect(task.reviewNotes.contains("cut off"))
    }

    @Test func theLocalCheckSendsWorkBackWithoutAskingTheReviewer() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, isReview, _ in isReview ? self.pass : "short" }
        let task = try await engine(rig, client: client).runSpecialist(.content, title: "Caption", brief: "Write one", check: { _ in "Too short." })
        #expect(task.status == .waitingApproval && task.reviewNotes == "Too short.")
        #expect(!client.requests.contains { ($0.messages.last?.text ?? "").contains("Review this work") })
    }

    @Test func aTurnedOffAgentDoesNotRunAndSpendsNothing() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, _, _ in "x" }
        let engine = try await engine(rig, client: client)
        var content = try await rig.agents.agent(.content); content.enabled = false; try await rig.agents.saveAgent(content)
        await #expect(throws: AiException.self) { try await engine.runSpecialist(.content, title: "Caption", brief: "b") }
        #expect(client.requests.isEmpty)
    }

    @Test func aTurnedOffQualityControlSaysSoInsteadOfPretendingToReview() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, _, _ in "Caption" }
        let engine = try await engine(rig, client: client)
        var qc = try await rig.agents.agent(.qualityControl); qc.enabled = false; try await rig.agents.saveAgent(qc)
        let task = try await engine.runSpecialist(.content, title: "Caption", brief: "b")
        #expect(task.status == .completed && task.reviewNotes == Msg.qcTurnedOff())
        #expect(client.requests.count == 1)
    }

    @Test func aProviderFailureMarksTheTaskFailedAndRethrows() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, _, _ in throw AiException(.auth, "bad key", httpCode: 401) }
        let engine = try await engine(rig, client: client)
        await #expect(throws: AiException.self) { try await engine.runSpecialist(.content, title: "Caption", brief: "b") }
        let row = try #require(await tasks(rig).first { $0.role == .content })
        #expect(row.status == .failed && row.reviewNotes == "bad key")
    }

    // MARK: The owner's instruction

    @Test func anInstructionIsPlannedDelegatedReviewedAndSummarised() async throws {
        let rig = try Rig()
        let client = ScriptClient { request, prompt, isReview, _ in
            if isReview { return self.pass }
            if prompt.contains("\"steps\":[{\"agent\"") { return "Here you go: \(self.plan)" }
            if prompt.contains("Give the owner the combined result") { return "All done." }
            return "Caption draft"
        }
        let main = try await engine(rig, client: client).runInstruction("Make a caption\nfor Friday")
        #expect(main.status == .completed && main.output == "All done." && main.title == "Make a caption")
        let all = await tasks(rig)
        let child = try #require(all.first { $0.role == .content })
        #expect(child.parentId == main.id && child.status == .completed)
        #expect(all.contains { $0.role == .qualityControl && $0.parentId == child.id })
    }

    @Test func specialistsCannotAddMainOrQualityControlToThePlan() async throws {
        let rig = try Rig()
        let sneaky = #"{"summary":"s","steps":[{"agent":"MAIN","title":"a","brief":"b"},{"agent":"QUALITY_CONTROL","title":"c","brief":"d"},{"agent":"nobody","title":"e","brief":"f"},{"agent":"content","title":"ok","brief":"g"}]}"#
        let client = ScriptClient { _, prompt, isReview, _ in
            if isReview { return self.pass }
            if prompt.contains("\"steps\":[{\"agent\"") { return sneaky }
            return "x"
        }
        let main = try await engine(rig, client: client).runInstruction("do it")
        let specialists = await tasks(rig).filter { $0.parentId == main.id }
        #expect(specialists.map(\.role) == [.content])
    }

    @Test func aPlanIsCappedAtSixSteps() async throws {
        let rig = try Rig()
        let step = #"{"agent":"CONTENT","title":"t","brief":"b"}"#
        let many = "{\"summary\":\"s\",\"steps\":[" + Array(repeating: step, count: 10).joined(separator: ",") + "]}"
        let client = ScriptClient { _, prompt, isReview, _ in
            if isReview { return self.pass }
            if prompt.contains("\"steps\":[{\"agent\"") { return many }
            return "x"
        }
        let main = try await engine(rig, client: client).runInstruction("lots")
        #expect(await tasks(rig).filter { $0.parentId == main.id && $0.role == .content }.count == 6)
    }

    @Test func anUnreadablePlanFailsTheInstructionWithoutRunningAnyone() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, _, _ in "I would rather chat." }
        let engine = try await engine(rig, client: client)
        await #expect(throws: AiException.self) { try await engine.runInstruction("do it") }
        let all = await tasks(rig)
        #expect(all.count == 1 && all[0].status == .failed && all[0].reviewNotes == Msg.planUnreadable())
        #expect(client.requests.count == 1)
    }

    @Test func unresolvedSpecialistWorkKeepsTheWholeInstructionWaitingForTheOwner() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, prompt, isReview, _ in
            if isReview { return self.reject }
            if prompt.contains("\"steps\":[{\"agent\"") { return self.plan }
            return "x"
        }
        let main = try await engine(rig, client: client).runInstruction("do it")
        #expect(main.status == .waitingApproval && main.reviewNotes.contains("Invented a discount."))
    }

    @Test func resumingOnlyRunsATaskThatIsStillQueued() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, prompt, isReview, _ in
            if isReview { return self.pass }
            return prompt.contains("\"steps\":[{\"agent\"") ? self.plan : "x"
        }
        let engine = try await engine(rig, client: client)
        let id = try await engine.createInstructionTask("do it")
        let done = try await engine.resume(id)
        let calls = client.requests.count
        let again = try await engine.resume(id)           // background work retrying must not spend again
        #expect(done.status == .completed && again.status == .completed && client.requests.count == calls)
        await #expect(throws: AiException.self) { try await engine.resume(9_999) }
    }

    @Test func aCancelledInstructionIsMarkedCancelled() async throws {
        let rig = try Rig()
        let client = ScriptClient { _, _, _, _ in throw CancellationError() }
        let engine = try await engine(rig, client: client)
        await #expect(throws: (any Error).self) { try await engine.runInstruction("do it") }
        #expect(await tasks(rig).contains { $0.role == .main && $0.status == .cancelled })
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

private final class TruncatingClient: AiClient, @unchecked Sendable {
    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        Completion(text: "Half a capt", usage: Usage(inputTokens: 1, outputTokens: 1, exact: true), truncated: true)
    }
}
