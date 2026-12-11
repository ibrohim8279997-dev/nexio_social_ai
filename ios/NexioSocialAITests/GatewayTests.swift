import Testing
import Foundation
import NexioDomain
import NexioStore

struct GatewayTests {
    private func ok(_ text: String = "done", input: Int64 = 1_000, output: Int64 = 500, exact: Bool = true) -> FakeClient {
        FakeClient { _ in Completion(text: text, usage: Usage(inputTokens: input, outputTokens: output, exact: exact)) }
    }

    @Test func successfulCallIsLedgeredWithTheRateUsed() async throws {
        let rig = try Rig()
        let (_, model) = try await rig.addProvider("Alpha", client: ok())
        try await rig.assign(.content, model: model)

        let result = try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")])

        #expect(result.text == "done")
        let rows = await rig.ledger()
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.confidence == .measured)
        // 1000 input tokens at 1 per million + 500 output tokens at 2 per million.
        #expect(abs((row.actualCost ?? -1) - 0.002) < 1e-9)
        #expect(row.inputPricePerMTok == 1 && row.outputPricePerMTok == 2)   // the rate is stored on the row
        #expect(row.succeeded && row.agentRole == .content)
    }

    @Test func missingUsageIsMarkedEstimatedNeverMeasured() async throws {
        let rig = try Rig()
        let client = FakeClient { _ in Completion(text: "four words in answer", usage: Usage(inputTokens: 0, outputTokens: 0, exact: false)) }
        let (_, model) = try await rig.addProvider("Alpha", client: client)
        try await rig.assign(.content, model: model)

        _ = try await rig.gateway.complete(role: .content, system: "system text", messages: [.user("hello")])

        let row = try #require(await rig.ledger().first)
        #expect(row.confidence == .estimated)
        #expect(row.actualCost == nil && row.estimatedCost != nil)
    }

    @Test func serverErrorsRetryThenFallBackToTheNextProvider() async throws {
        let rig = try Rig()
        let broken = FakeClient { _ in throw AiException(.server, "boom", httpCode: 503) }
        let healthy = ok("from fallback")
        let a = try await rig.addProvider("Alpha", client: broken)
        let b = try await rig.addProvider("Beta", client: healthy)
        try await rig.assign(.content, model: a.model, fallback: b.model)

        let result = try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")])

        #expect(result.text == "from fallback")
        #expect(broken.calls == 3)    // retried up to the limit, not forever
        #expect(healthy.calls == 1)
        let rows = await rig.ledger()
        #expect(rows.filter { !$0.succeeded }.count == 3)
        #expect(rows.filter(\.succeeded).count == 1)
    }

    @Test func invalidRequestsDoNotFallBack() async throws {
        let rig = try Rig()
        let bad = FakeClient { _ in throw AiException(.invalidRequest, "bad request", httpCode: 400) }
        let spare = ok()
        let a = try await rig.addProvider("Alpha", client: bad)
        let b = try await rig.addProvider("Beta", client: spare)
        try await rig.assign(.content, model: a.model, fallback: b.model)

        await #expect(throws: AiException.self) { try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")]) }
        #expect(bad.calls == 1)       // not retryable
        #expect(spare.calls == 0)     // and the other provider is never asked
    }

    @Test func monthlyHardStopRefusesBeforeAnyRequestIsSent() async throws {
        let rig = try Rig()
        let client = ok()
        let (_, model) = try await rig.addProvider("Alpha", client: client)
        try await rig.assign(.content, model: model)
        var budget = MonthlyBudget(yearMonth: MonthlyBudget.defaultKey, budget: 10)
        budget.maxSpending = 0.001
        try await rig.expenses.saveBudget(budget)
        var spent = ExpenseRecord(providerId: nil, providerName: "Alpha", modelId: "alpha-model", agentRole: .content, requestType: .text,
                                  confidence: .measured, createdAt: NexioClock.system.now())
        spent.actualCost = 0.002
        _ = try await rig.expenses.record(spent)

        let error = await #expect(throws: AiException.self) { try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")]) }

        #expect(error?.error == .budgetExceeded)
        #expect(client.calls == 0)
    }

    @Test func aLimitWithAnUnpricedModelIsRefusedInsteadOfSpendingBlind() async throws {
        let rig = try Rig()
        let client = ok()
        let (_, model) = try await rig.addProvider("Alpha", client: client, priced: false)
        try await rig.assign(.content, model: model)
        var budget = MonthlyBudget(yearMonth: MonthlyBudget.defaultKey, budget: 10)
        budget.maxSpending = 5
        try await rig.expenses.saveBudget(budget)

        let error = await #expect(throws: AiException.self) { try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")]) }

        #expect(error?.error == .budgetExceeded)
        #expect(client.calls == 0)
    }

    @Test func aProviderWithoutAKeyIsNotCalled() async throws {
        let rig = try Rig()
        let client = ok()
        let (_, model) = try await rig.addProvider("Alpha", client: client, withKey: false)
        try await rig.assign(.content, model: model)

        let error = await #expect(throws: AiException.self) { try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")]) }

        #expect(error?.error == .notConfigured)
        #expect(client.calls == 0)
    }

    @Test func aDisabledProviderIsSkipped() async throws {
        let rig = try Rig()
        let client = ok()
        let (pid, model) = try await rig.addProvider("Alpha", client: client)
        try await rig.assign(.content, model: model)
        var provider = try #require(try await rig.providers.provider(pid))
        provider.enabled = false
        _ = try await rig.providers.saveProvider(provider)

        let error = await #expect(throws: AiException.self) { try await rig.gateway.complete(role: .content, system: "s", messages: [.user("hi")]) }

        #expect(error?.error == .notConfigured)
        #expect(client.calls == 0)
    }
}
