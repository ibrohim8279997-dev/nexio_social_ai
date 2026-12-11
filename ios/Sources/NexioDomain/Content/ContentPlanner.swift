import Foundation

struct PlannedPost: Decodable {
    var title: String
    var description = ""
    var caption = ""
    var hashtags = ""
    var type = "IMAGE_POST"
    var day: Int
    var time = "10:00"

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
        hashtags = try c.decodeIfPresent(String.self, forKey: .hashtags) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "IMAGE_POST"
        day = try c.decode(Int.self, forKey: .day)
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? "10:00"
    }
    enum K: String, CodingKey { case title, description, caption, hashtags, type, day, time }
}

private struct DraftPost: Decodable {
    var title = "", description = "", caption = "", hashtags = ""
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
        hashtags = try c.decodeIfPresent(String.self, forKey: .hashtags) ?? ""
    }
    enum K: String, CodingKey { case title, description, caption, hashtags }
}

/// Everything it stores waits in `review`: the owner approves before anything can be scheduled.
public final class ContentPlanner: Sendable {
    public struct MonthResult: Sendable { public var planId: Int64; public var items: Int; public var flaggedDuplicates: Int; public var needsOwnerReview: Bool }
    private static let recentCaptions = 100

    private let engine: AgentEngine
    private let content: ContentRepository
    private let activity: ActivityRepository
    private let clock: NexioClock
    /// How many images the media library holds; a carousel is proposed only when there are at least two.
    private let libraryImageCount: @Sendable () async -> Int

    public init(engine: AgentEngine, content: ContentRepository, activity: ActivityRepository, clock: NexioClock = .system,
                libraryImageCount: @escaping @Sendable () async -> Int = { 0 }) {
        self.engine = engine; self.content = content; self.activity = activity; self.clock = clock; self.libraryImageCount = libraryImageCount
    }

    public func generateMonth(_ month: YearMonth, parentId: Int64? = nil) async throws -> MonthResult {
        let carousels = await libraryImageCount() >= ContentWorkflow.carouselMin
        let strategy = try await engine.runSpecialist(
            .marketing, title: Msg.taskMarketingStrategy(month.description),
            brief: "Write the marketing strategy for \(month): objectives, audience focus, content pillars and what to measure. Keep it under 300 words.",
            parentId: parentId)
        let cal = clock.calendar
        let days = month.lengthOfMonth(calendar: cal)
        let calendar = try await engine.runSpecialist(
            .content, title: Msg.taskContentCalendar(month.description),
            brief: Self.calendarBrief(month, days, strategy.output, carousels), parentId: parentId,
            check: { text in Self.validationProblem(text, days) })
        guard let posts = Self.parse(calendar.output) else { throw AiException(.server, Msg.contentCalendarUnreadable()) }
        var seen = try await content.recentCaptions(limit: Self.recentCaptions)
        let now = clock.now()
        var flagged = 0
        var items: [ContentItem] = []
        for post in posts {
            guard var item = toItem(post, month, days, now, carousels) else { continue }
            let duplicate = DuplicateDetector.closestMatch(item.caption, seen) != nil
            seen.append(item.caption)
            if duplicate { flagged += 1; item.qualityNotes = Msg.similarCaption() }
            items.append(item)
        }
        let plan = ContentPlan(yearMonth: month.description, title: Msg.planTitle(month.description), strategy: strategy.output, createdAt: now)
        let planId = try await content.savePlanWithItems(plan, items)
        try await activity.log(Msg.logPlanReady(), detail: Msg.planWaitingReview(items.count, month.description))
        return MonthResult(planId: planId, items: items.count, flaggedDuplicates: flagged,
                           needsOwnerReview: strategy.status == .waitingApproval || calendar.status == .waitingApproval)
    }

    /// One post from an idea. Saved for review, like everything agents write.
    public func draftPost(idea: String, type: ContentType, scheduledAt: Int64?) async throws -> ContentItem {
        let task = try await engine.runSpecialist(
            .content, title: Msg.taskPost(String(idea.prefix(60))),
            brief: "Write one \(type.labelEn) about this idea: \(idea)\n\nAnswer with JSON only: {\"title\":\"\",\"description\":\"\",\"caption\":\"\",\"hashtags\":\"#one #two\"}")
        guard let json = LenientJson.decode(DraftPost.self, from: task.output) else { throw AiException(.server, Msg.contentPostUnreadable()) }
        let now = clock.now()
        let similar = DuplicateDetector.closestMatch(json.caption, try await content.recentCaptions(limit: Self.recentCaptions)) != nil
        let notes = [task.reviewNotes, similar ? Msg.similarCaption() : ""].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        var item = ContentItem(title: json.title.isEmpty ? String(idea.prefix(60)) : json.title, createdAt: now, updatedAt: now)
        item.description = json.description; item.caption = json.caption; item.hashtags = json.hashtags
        item.type = type; item.scheduledAt = scheduledAt; item.status = .review; item.agentRole = .content; item.qualityNotes = notes
        item.id = try await content.save(item)
        return item
    }

    private static func calendarBrief(_ month: YearMonth, _ days: Int, _ strategy: String, _ carousels: Bool) -> String {
        let types = carousels ? "IMAGE_POST|CAROUSEL|REEL|STORY" : "IMAGE_POST|REEL|STORY"
        var s = """
        Create the content calendar for \(month) (it has \(days) days).
        Follow this strategy:
        <strategy>
        \(strategy)
        </strategy>

        Match the content frequency and formats in the business facts. Answer with a JSON array only:
        [{"title":"","description":"what the post shows","caption":"the full caption","hashtags":"#one #two","type":"\(types)","day":1,"time":"10:00"}]
        """
        if carousels { s += "\nA CAROUSEL is several images in one post; the owner picks 2 to 10 images from the media library before approving." }
        return s
    }

    static func parse(_ text: String) -> [PlannedPost]? { LenientJson.decode([PlannedPost].self, from: text) }

    private static func validationProblem(_ text: String, _ days: Int) -> String? {
        guard let posts = parse(text) else { return "The answer must be the requested JSON array." }
        if posts.isEmpty { return "The calendar has no posts." }
        let bad = posts.filter { !(1...days).contains($0.day) }
        if !bad.isEmpty { return "These posts have a day outside the month: \(bad.map(\.title).joined(separator: ", "))." }
        return nil
    }

    private func toItem(_ post: PlannedPost, _ month: YearMonth, _ days: Int, _ now: Int64, _ carousels: Bool) -> ContentItem? {
        guard (1...days).contains(post.day) else { return nil }
        let hm = post.time.split(separator: ":").compactMap { Int($0) }
        let (h, m) = hm.count >= 2 && (0..<24).contains(hm[0]) && (0..<60).contains(hm[1]) ? (hm[0], hm[1]) : (10, 0)
        var item = ContentItem(title: post.title, createdAt: now, updatedAt: now)
        item.description = post.description; item.caption = post.caption; item.hashtags = post.hashtags
        // Like a single post's picture, a carousel's images are chosen by the owner during review.
        let t = ContentType(rawValue: post.type)
        item.type = (t == .carousel && !carousels) ? .imagePost : (t ?? .imagePost)
        item.scheduledAt = month.millis(day: post.day, hour: h, minute: m, calendar: clock.calendar)
        item.status = .review
        return item
    }
}

/// Word-set overlap: catches a caption that was lightly reworded rather than rewritten.
public enum DuplicateDetector {
    private static let threshold = 0.75

    private static func words(_ text: String) -> Set<String> {
        var out = Set<String>(); var cur = ""
        for ch in text.lowercased() {
            if ch.isLetter { cur.append(ch) } else { if cur.count > 2 { out.insert(cur) }; cur = "" }
        }
        if cur.count > 2 { out.insert(cur) }
        return out
    }

    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = words(a), y = words(b)
        if x.isEmpty || y.isEmpty { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    public static func closestMatch(_ text: String, _ others: [String]) -> String? {
        others.first { similarity(text, $0) >= threshold }
    }
}
