import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioUI

struct StoreTests {
    @Test func brandProfileRoundTrips() async throws {
        let repo = SqlBrandRepository(try NexioDatabase.inMemory())
        #expect(try await repo.get() == nil)
        var p = BrandProfile()
        p.businessName = "Nexio Cafe"; p.languages = "uz, ru"; p.interviewCompletedAt = 123; p.lastMonthlyReview = "2026-11"
        try await repo.save(p)
        let loaded = try #require(try await repo.get())
        #expect(loaded.businessName == "Nexio Cafe" && loaded.languages == "uz, ru")
        #expect(loaded.interviewCompletedAt == 123 && loaded.lastMonthlyReview == "2026-11")
    }

    @Test func settingsStoreAndOverwriteValues() async throws {
        let repo = SqlSettingsRepository(try NexioDatabase.inMemory())
        #expect(try await repo.get("k") == nil)
        try await repo.set("k", "one")
        try await repo.set("k", "two")
        #expect(try await repo.get("k") == "two")
    }

    @Test func budgetFallsBackToTheDefaultRow() async throws {
        let repo = SqlExpenseRepository(try NexioDatabase.inMemory())
        #expect(try await repo.budgetFor("2026-11") == nil)
        try await repo.saveBudget(MonthlyBudget(yearMonth: MonthlyBudget.defaultKey, budget: 100))
        #expect(try await repo.budgetFor("2026-11")?.budget == 100)
        try await repo.saveBudget(MonthlyBudget(yearMonth: "2026-11", budget: 250))
        #expect(try await repo.budgetFor("2026-11")?.budget == 250)     // a month's own row wins
        #expect(try await repo.budgetFor("2026-12")?.budget == 100)     // other months still use the default
    }

    @Test func spendIsSummedFromTheStartOfThePeriod() async throws {
        let repo = SqlExpenseRepository(try NexioDatabase.inMemory())
        func row(_ cost: Double, at: Int64) -> ExpenseRecord {
            var r = ExpenseRecord(providerId: nil, providerName: "P", modelId: "m", agentRole: .content, requestType: .text, confidence: .measured, createdAt: at)
            r.actualCost = cost
            return r
        }
        _ = try await repo.record(row(1, at: 100))
        _ = try await repo.record(row(2, at: 200))
        _ = try await repo.record(row(4, at: 300))
        #expect(try await repo.spentSince(0) == 7)
        #expect(try await repo.spentSince(200) == 6)
        #expect(try await repo.spentSince(301) == 0)
    }

    @Test func priceSnapshotsStayOnTheRow() async throws {
        let repo = SqlExpenseRepository(try NexioDatabase.inMemory())
        var r = ExpenseRecord(providerId: nil, providerName: "P", modelId: "m", agentRole: .analytics, requestType: .text, confidence: .measured, createdAt: 1)
        r.inputPricePerMTok = 3; r.outputPricePerMTok = 15; r.actualCost = 0.5; r.currency = "USD"
        _ = try await repo.record(r)
        let rows = try #require(await first(repo.observeSince(0)))
        #expect(rows.first?.inputPricePerMTok == 3 && rows.first?.outputPricePerMTok == 15 && rows.first?.agentRole == .analytics)
    }

    @Test func contentRowsRoundTripAndCountByStatus() async throws {
        let repo = SqlContentRepository(try NexioDatabase.inMemory())
        var a = ContentItem(title: "A", createdAt: 1, updatedAt: 1); a.status = .draft
        var b = ContentItem(title: "B", createdAt: 2, updatedAt: 2); b.status = .published
        var c = ContentItem(title: "C", createdAt: 3, updatedAt: 3); c.status = .draft
        for item in [a, b, c] { _ = try await repo.save(item) }
        let counts = try #require(await first(repo.observeStatusCounts()))
        #expect(counts[.draft] == 2 && counts[.published] == 1 && counts[.failed] == nil)
        let id = try await repo.save(ContentItem(title: "D", createdAt: 4, updatedAt: 4))
        #expect(try await repo.item(id)?.title == "D")
    }

    @Test func dataSurvivesClosingAndReopeningTheDatabaseFile() async throws {
        let path = try tempDirectory().appendingPathComponent(NexioDatabase.fileName).path
        do {
            let repo = SqlSettingsRepository(try NexioDatabase(path: path))
            try await repo.set("persisted", "yes")
        }
        let reopened = SqlSettingsRepository(try NexioDatabase(path: path))
        #expect(try await reopened.get("persisted") == "yes")
        #expect(NexioDatabase.version == 2)
    }

    @Test func removingAProviderRemovesItsModels() async throws {
        let rig = try Rig()
        let (pid, _) = try await rig.addProvider("Alpha", client: FakeClient { _ in Completion(text: "", usage: Usage(inputTokens: 0, outputTokens: 0, exact: true)) })
        let provider = try #require(try await rig.providers.provider(pid))
        #expect(try await rig.providers.modelsOf(pid).count == 1)
        try await rig.providers.removeProvider(provider)
        #expect(try await rig.providers.provider(pid) == nil)
        #expect(try await rig.providers.modelsOf(pid).isEmpty)
    }
}

struct DisplayCurrencyTests {
    @Test func usdIsTheUnconvertedDefault() {
        let c = DisplayCurrency()
        #expect(!c.isConverted && c.rate == 1 && c.rateNote == nil)
    }

    @Test func aConvertedCurrencyNamesItsManualRateAndDate() {
        let c = DisplayCurrency(code: "UZS", rate: 12_500, rateDate: 1_700_000_000_000)
        #expect(c.isConverted)
        let note = c.rateNote
        #expect(note?.contains("UZS") == true && note?.contains("12") == true)
    }

    @Test func savesAndLoadsThroughSettings() async throws {
        let settings = SqlSettingsRepository(try NexioDatabase.inMemory())
        try await DisplayCurrency(code: "EUR", rate: 0.92, rateDate: 1_700_000_000_000).save(to: settings)
        let loaded = await DisplayCurrency.load(from: settings)
        #expect(loaded.code == "EUR" && loaded.rate == 0.92 && loaded.rateDate == 1_700_000_000_000)
    }

    @Test func anInvalidStoredRateFallsBackToUsd() async throws {
        let settings = SqlSettingsRepository(try NexioDatabase.inMemory())
        try await settings.set(DisplayCurrency.codeKey, "EUR")
        try await settings.set(DisplayCurrency.rateKey, "0")
        #expect(await DisplayCurrency.load(from: settings) == DisplayCurrency())
        try await settings.set(DisplayCurrency.codeKey, "XXX")
        try await settings.set(DisplayCurrency.rateKey, "2")
        #expect(await DisplayCurrency.load(from: settings) == DisplayCurrency())   // only listed currencies are accepted
    }

    @Test func periodsStartInOrder() {
        let now = NexioClock.system.now()
        let day = ExpenseRange.day.startMillis(), week = ExpenseRange.week.startMillis()
        let month = ExpenseRange.month.startMillis(), year = ExpenseRange.year.startMillis()
        #expect(year <= month && month <= day && week <= day && day <= now)
    }
}

struct DataProtectionTests {
    @Test func protectionClassIsAppliedToTheStoreAndNewMediaFiles() async throws {
        let dir = try tempDirectory()
        let db = try NexioDatabase(path: dir.appendingPathComponent(NexioDatabase.fileName).path)
        DataProtection.protectStore(at: dir)
        let media = try LocalMediaRepository(db, root: dir.appendingPathComponent("media"))
        let file = try await media.store(bytes: Data("hello".utf8), kind: .document, mimeType: "text/plain", name: "a.txt", source: .uploaded)
        let url = URL(fileURLWithPath: media.absolutePath(file))

        // The Simulator may not report a class; on a device the reported class must be the one chosen.
        for item in [dir, dir.appendingPathComponent("media"), url] {
            if let reported = DataProtection.level(of: item) { #expect(reported == DataProtection.level) }
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
