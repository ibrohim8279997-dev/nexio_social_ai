import Testing
import Foundation
@testable import NexioDomain

struct ContentWorkflowTests {
    private func item(_ status: ContentStatus = .draft) -> ContentItem {
        var i = ContentItem(title: "Post", createdAt: 0, updatedAt: 0)
        i.status = status; i.caption = "Hello"; i.hashtags = "#a #b"; i.mediaId = 1
        return i
    }
    private func image(_ n: Int) -> MediaFile {
        MediaFile(id: Int64(n), kind: .image, relativePath: "media/\(n).jpg", displayName: "\(n)", mimeType: "image/jpeg", sizeBytes: 1, sha256: "x", createdAt: 0)
    }

    @Test(arguments: [ContentStatus.draft, .review, .failed])
    func canApproveOnlyDraftsReviewsAndFailed(_ status: ContentStatus) throws {
        let out = try ContentWorkflow.approve(item(status), now: 42)
        #expect(out.status == .approved && out.approvedAt == 42)
    }

    @Test(arguments: [ContentStatus.approved, .scheduled, .publishing, .published])
    func cannotApproveAnythingElse(_ status: ContentStatus) {
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.approve(item(status), now: 1) }
    }

    @Test func schedulingNeedsApprovalAndAFutureTime() throws {
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.schedule(item(.draft), now: 0) }

        var approved = item(.approved); approved.approvedAt = 10
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.schedule(approved, now: 100) }   // no date
        approved.scheduledAt = 50
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.schedule(approved, now: 100) }   // in the past
        approved.scheduledAt = 500
        #expect(try ContentWorkflow.schedule(approved, now: 100).status == .scheduled)
    }

    @Test func aStatusOfApprovedWithoutAnApprovalTimeIsNotPublishable() {
        var approved = item(.approved); approved.scheduledAt = 500     // approvedAt is nil
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.schedule(approved, now: 100) }
    }

    @Test func schedulingNeedsMedia() {
        var approved = item(.approved); approved.approvedAt = 10; approved.scheduledAt = 500; approved.mediaId = nil
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.schedule(approved, now: 100) }
    }

    @Test func editingAnApprovedPostSendsItBackToReview() throws {
        let approved = try ContentWorkflow.approve(item(.draft), now: 5)
        var changed = approved; changed.caption = "Different caption"
        let out = ContentWorkflow.edited(before: approved, after: changed)
        #expect(out.status == .review && out.approvedAt == nil)

        var scheduled = approved; scheduled.status = .scheduled
        var changedScheduled = scheduled; changedScheduled.hashtags = "#new"
        #expect(ContentWorkflow.edited(before: scheduled, after: changedScheduled).status == .review)

        var untouched = approved; untouched.scheduledAt = 999   // moving the time alone is not a content change
        #expect(ContentWorkflow.edited(before: approved, after: untouched).status == .approved)
    }

    @Test func publishedAndPublishingPostsCannotBeEdited() {
        #expect(!ContentWorkflow.canEdit(.published))
        #expect(!ContentWorkflow.canEdit(.publishing))
        #expect(ContentWorkflow.canEdit(.draft) && ContentWorkflow.canEdit(.failed))
    }

    @Test func carouselsNeedBetweenTwoAndTenImages() throws {
        var carousel = item(.draft); carousel.type = .carousel
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.approve(carousel, now: 1, children: []) }
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.approve(carousel, now: 1, children: [image(1)]) }
        #expect(try ContentWorkflow.approve(carousel, now: 1, children: [image(1), image(2)]).status == .approved)
        #expect(throws: ContentWorkflow.Blocked.self) { try ContentWorkflow.approve(carousel, now: 1, children: (1...11).map(image)) }
    }
}

struct CostTests {
    private func model(input: Double? = 1, output: Double? = 2) -> AIModel {
        var m = AIModel(providerId: 1, modelId: "m"); m.inputPricePerMTok = input; m.outputPricePerMTok = output
        return m
    }

    @Test func providerReportedUsageIsMeasured() {
        let c = CostCalculator.text(model(), Usage(inputTokens: 2_000_000, outputTokens: 1_000_000, exact: true))
        #expect(c.confidence == .measured && c.actual == 4 && c.estimated == nil)
    }

    @Test func inferredUsageIsOnlyAnEstimate() {
        let c = CostCalculator.text(model(), Usage(inputTokens: 1_000_000, outputTokens: 0, exact: false))
        #expect(c.confidence == .estimated && c.actual == nil && c.estimated == 1)
    }

    @Test func noPriceMeansUnpricedNotFree() {
        let c = CostCalculator.text(model(input: nil, output: nil), Usage(inputTokens: 5, outputTokens: 5, exact: true))
        #expect(c.confidence == .unpriced && c.actual == nil && c.estimated == nil)
        #expect(CostCalculator.units(nil, units: 3, exact: true).confidence == .unpriced)
    }

    @Test func unitPricedWorkIsMeasuredOnlyWhenTheUnitsWereCounted() {
        #expect(CostCalculator.units(0.04, units: 2, exact: true).actual == 0.08)
        #expect(CostCalculator.units(0.5, units: 6, exact: false).estimated == 3)   // video seconds are inferred
    }

    @Test func hasPriceFollowsTheCapabilityBilling() {
        var m = model(input: 1, output: nil)
        #expect(!CostCalculator.hasPrice(m, .text))
        m.outputPricePerMTok = 2
        #expect(CostCalculator.hasPrice(m, .text) && !CostCalculator.hasPrice(m, .image))
        m.pricePerImage = 0.04
        #expect(CostCalculator.hasPrice(m, .image))
    }

    @Test func summaryKeepsMeasuredEstimatedUnpricedAndFailedApart() {
        func row(_ confidence: CostConfidence, actual: Double? = nil, estimated: Double? = nil, ok: Bool = true) -> ExpenseRecord {
            var r = ExpenseRecord(providerId: 1, providerName: "P", modelId: "m", agentRole: .content, requestType: .text, confidence: confidence, createdAt: 0)
            r.actualCost = actual; r.estimatedCost = estimated; r.succeeded = ok
            return r
        }
        let s = ExpenseSummary.of([row(.measured, actual: 0.5), row(.estimated, estimated: 0.25), row(.unpriced), row(.unpriced, ok: false)])
        #expect(s.total == 0.75 && s.measured == 0.5 && s.estimated == 0.25)
        #expect(s.requests == 4 && s.failedRequests == 1)
        #expect(s.unpricedRequests == 1)   // a successful request with no price is counted, a failed one is not
    }

    @Test func averageCostPerImageAndVideoUseOnlyMatchingRows() {
        var img = ExpenseRecord(providerId: 1, providerName: "P", modelId: "i", agentRole: .visual, requestType: .image, confidence: .measured, createdAt: 0)
        img.imageCount = 2; img.actualCost = 0.10
        var vid = ExpenseRecord(providerId: 1, providerName: "P", modelId: "v", agentRole: .video, requestType: .video, confidence: .estimated, createdAt: 0)
        vid.videoCount = 1; vid.estimatedCost = 1.5
        let s = ExpenseSummary.of([img, vid])
        #expect(s.costPerImage == 0.05 && s.costPerVideo == 1.5 && s.images == 2 && s.videos == 1)
        #expect(ExpenseSummary.of([]).costPerImage == nil)
    }
}

struct BrandFieldsTests {
    @Test func emptyProfileMissesTheRequiredFields() {
        let missing = Set(BrandFields.missingRequired(BrandProfile()).map(\.id))
        #expect(missing == ["name", "category", "description", "audience", "voice", "languages", "goals", "frequency"])
    }

    @Test func whitespaceDoesNotCountAsAnAnswer() {
        var p = BrandProfile(); p.businessName = "   \n"
        #expect(BrandFields.missingRequired(p).map(\.id).contains("name"))
    }

    @Test func agentContextHoldsOnlyAnsweredFields() {
        var p = BrandProfile(); p.businessName = "Nexio Cafe"; p.category = "Coffee"
        let context = BrandFields.context(p)
        #expect(context.contains("Business name: Nexio Cafe") && context.contains("Business category: Coffee"))
        #expect(!context.contains("Products"))   // nothing is implied for unanswered fields
        #expect(BrandFields.context(BrandProfile()).isEmpty)
    }

    @Test func everyFieldHasUzbekWording() {
        for field in BrandFields.all {
            #expect(BrandFieldsUz.text[field.id] != nil, "no Uzbek text for \(field.id)")
        }
    }
}

struct MsgTranslationTests {
    /// printf-style placeholders with their position removed, sorted: the order may differ between languages.
    private func placeholders(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-.\d]*(?:ld|@|f|%)"#)
        let range = NSRange(s.startIndex..., in: s)
        return regex.matches(in: s, range: range).map { String(s[Range($0.range, in: s)!]).replacingOccurrences(of: #"\d+\$"#, with: "", options: .regularExpression) }.sorted()
    }

    @Test func everySentenceHasUzbekWithTheSamePlaceholders() {
        for message in Msg.allCases {
            guard let uz = message.uz else { Issue.record("\(message) has no Uzbek text"); continue }
            #expect(placeholders(uz) == placeholders(message.pair.en), "\(message): placeholders differ from English")
            #expect(!uz.isEmpty)
        }
    }

    @Test func russianKeepsTheSamePlaceholdersToo() {
        for message in Msg.allCases { #expect(placeholders(message.pair.ru) == placeholders(message.pair.en), "\(message)") }
    }
}
