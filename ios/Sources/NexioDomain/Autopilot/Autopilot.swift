import Foundation

/// An item of the warehouse: something the owner sells, which the screenwriter may turn into an advertising video.
public struct Product: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    /// What it is, what is special, the price: whatever the owner wants said about it.
    public var details = ""
    /// A photo picked from the Photos library and kept in the Media Library.
    public var photoMediaId: Int64?
    /// All real photos of the product (2 to 4 for a good video), the first being `photoMediaId`. Optional so older warehouses still load.
    public var photoMediaIds: [Int64]?
    /// When a video about it was last made, epoch millis; the one advertised longest ago goes next.
    public var lastAdvertisedAt: Int64?
    public init(name: String, details: String = "") { self.name = name; self.details = details }

    /// Every photo of the product, the main one first, each once.
    public var allPhotoIds: [Int64] {
        var out: [Int64] = []
        for id in [photoMediaId].compactMap({ $0 }) + (photoMediaIds ?? []) where !out.contains(id) { out.append(id) }
        return out
    }

    /// Adds a photo (up to 4); the first one becomes the main photo.
    public mutating func addPhoto(_ id: Int64) {
        var all = allPhotoIds
        guard !all.contains(id), all.count < 4 else { return }
        all.append(id)
        photoMediaId = all.first; photoMediaIds = all
    }

    public mutating func removePhoto(_ id: Int64) {
        let all = allPhotoIds.filter { $0 != id }
        photoMediaId = all.first; photoMediaIds = all
    }
}

/// One video of the plan: when it is due, what it is about, and where it stands.
public struct PlannedVideo: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case planned, making, ready, posted, failed }
    public var id = UUID()
    /// Due date and time, epoch millis.
    public var at: Int64
    public var idea: String
    public var productId: UUID?
    public var state: State = .planned
    public var projectId: Int64?
    public var contentItemId: Int64?
    public var error: String?
    public init(at: Int64, idea: String, productId: UUID? = nil) { self.at = at; self.idea = idea; self.productId = productId }
}

public struct AutopilotConfig: Codable, Sendable, Equatable {
    public enum Topics: String, Codable, Sendable, CaseIterable { case auto, warehouse, mixed }
    /// Nothing is made or posted by itself until the owner switches this on.
    public var enabled = false
    public var postsPerWeek = 3
    /// Hour of the day (0-23) a video is due.
    public var hour = 18
    public var topics: Topics = .auto
    /// Post a finished video without asking; when off, the owner is told it is ready and posts it with one tap.
    public var autoPublish = true
    public var seconds = 15
    public init() {}
}

public enum AutopilotKeys {
    public static let config = "autopilot_config"
    public static let plan = "autopilot_plan"
    public static let products = "warehouse_products"
}

public enum AutopilotPlanner {
    public static let weeks = 4

    /// The due moments for the next `weeks` weeks, spread evenly through each week (3 a week is about every second day), at `hour`.
    public static func slots(from now: Date, perWeek: Int, hour: Int, calendar: Calendar = .current) -> [Int64] {
        let n = min(max(perWeek, 1), 7)
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: now) ?? now)
        var out: [Int64] = []
        for week in 0..<weeks {
            for i in 0..<n {
                let day = week * 7 + Int(Double(i) * 7.0 / Double(n))
                guard let d = calendar.date(byAdding: .day, value: day, to: start), let at = calendar.date(bySettingHour: min(max(hour, 0), 23), minute: 0, second: 0, of: d) else { continue }
                out.append(Int64(at.timeIntervalSince1970 * 1000))
            }
        }
        return out
    }

    /// The product for each slot: warehouse mode uses one every time, mixed every other time. The product advertised longest ago comes first.
    public static func assignProducts(slotCount: Int, topics: AutopilotConfig.Topics, products: [Product]) -> [UUID?] {
        guard topics != .auto, !products.isEmpty else { return Array(repeating: nil, count: slotCount) }
        let order = products.sorted { ($0.lastAdvertisedAt ?? 0) < ($1.lastAdvertisedAt ?? 0) }
        var next = 0
        return (0..<slotCount).map { i in
            if topics == .mixed && i % 2 == 1 { return nil }
            defer { next += 1 }
            return order[next % order.count].id
        }
    }

    public static let system = """
    You are the content strategist and screenwriter of NEXIO SOCIAL AI. You plan short vertical advertising videos for Instagram, each one a \
    separate idea with a hook, a story and a payoff, filmed like a cinema commercial. Ideas differ from each other and from what was posted before. \
    You never invent prices, discounts, awards or facts about a product that the owner did not give you.
    """

    public static func prompt(slots: [(product: Product?, label: String)], history: [String]) -> String {
        let lines = slots.enumerated().map { i, s in
            "\(i + 1). \(s.label): " + (s.product.map { "advertise the product \"\($0.name)\". \($0.details)" } ?? "free topic, you choose what suits this business and is useful or interesting to its audience")
        }.joined(separator: "\n")
        return """
        Plan \(slots.count) videos, in this order:
        \(lines)

        Already posted, newest first (do not repeat them; continue what worked, change what grew stale):
        \(history.isEmpty ? "(nothing yet)" : history.prefix(15).map { "- " + $0.prefix(140) }.joined(separator: "\n"))

        Write every idea in \(SceneStudio.textLanguage), in two or three sentences: what happens, who is in it, the hook and the message.
        Answer with JSON only: {"ideas":["...", "..."]} with exactly \(slots.count) entries, in the same order.
        """
    }

    public static func parseIdeas(_ text: String) -> [String] {
        guard let root = LenientJson.parse(text) as? [String: Any], let list = root["ideas"] as? [Any] else { return [] }
        return list.compactMap { item in
            let raw = (item as? String) ?? ((item as? [String: Any])?["idea"] as? String)
            return raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    public static let captionSystem = """
    You write the Instagram caption and hashtags of a short advertising video. Warm, concrete, no empty hype, no invented facts, a clear call to action.
    """

    public static func captionPrompt(idea: String, voiceover: String) -> String {
        """
        Video idea: \(idea)
        Voiceover: \(voiceover)
        Write the caption (at most 300 characters) and 5 to 8 hashtags, in \(SceneStudio.textLanguage).
        Answer with JSON only: {"caption":"...","hashtags":"#one #two"}
        """
    }
}

/// The monthly plan, the warehouse, and the part that makes and posts what is due. It runs while the app is open (iOS gives no exact-time jobs);
/// a local notification tells the owner when a video is due.
public final class Autopilot: Sendable {
    private let engine: AgentEngine
    private let gateway: AiGateway
    private let settings: SettingsRepository
    private let videos: VideoRepository
    private let media: MediaRepository
    private let content: ContentRepository
    private let pipeline: VideoPipeline
    private let publisher: InstagramPublisher
    private let activity: ActivityRepository
    private let clock: NexioClock
    private let lock = AsyncMutex()
    /// Tells the owner something on this phone (title, body).
    private let notify: @Sendable (String, String) async -> Void
    /// Called whenever the plan changes, so the due-date reminders can be redone.
    private let planChanged: @Sendable ([PlannedVideo]) async -> Void

    public init(engine: AgentEngine, gateway: AiGateway, settings: SettingsRepository, videos: VideoRepository, media: MediaRepository,
                content: ContentRepository, pipeline: VideoPipeline, publisher: InstagramPublisher, activity: ActivityRepository,
                clock: NexioClock = .system, notify: @escaping @Sendable (String, String) async -> Void = { _, _ in },
                planChanged: @escaping @Sendable ([PlannedVideo]) async -> Void = { _ in }) {
        self.engine = engine; self.gateway = gateway; self.settings = settings; self.videos = videos; self.media = media; self.content = content
        self.pipeline = pipeline; self.publisher = publisher; self.activity = activity; self.clock = clock; self.notify = notify; self.planChanged = planChanged
    }

    // MARK: Stored state (settings, as JSON)

    private func read<T: Decodable>(_ key: String, _ type: T.Type) async -> T? {
        guard let text = try? await settings.get(key), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func config() async -> AutopilotConfig { await read(AutopilotKeys.config, AutopilotConfig.self) ?? AutopilotConfig() }
    public func saveConfig(_ c: AutopilotConfig) async throws { try await settings.set(AutopilotKeys.config, VideoTimeline.encode(c)) }
    public func products() async -> [Product] { await read(AutopilotKeys.products, [Product].self) ?? [] }
    public func saveProducts(_ p: [Product]) async throws { try await settings.set(AutopilotKeys.products, p.isEmpty ? "" : VideoTimeline.encode(p)) }
    public func plan() async -> [PlannedVideo] { await read(AutopilotKeys.plan, [PlannedVideo].self) ?? [] }
    public func savePlan(_ p: [PlannedVideo]) async throws {
        let sorted = p.sorted { $0.at < $1.at }
        try await settings.set(AutopilotKeys.plan, sorted.isEmpty ? "" : VideoTimeline.encode(sorted))
        await planChanged(sorted)
    }

    private func change(_ id: UUID, _ edit: (inout PlannedVideo) -> Void) async {
        var all = await plan()
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        edit(&all[i])
        try? await savePlan(all)
    }

    // MARK: Planning

    /// Asks the screenwriter for the ideas of the next four weeks, from the posts already made and the warehouse. Videos already made or
    /// posted are kept; the rest of the plan is replaced.
    @discardableResult
    public func planMonth() async throws -> [PlannedVideo] {
        let cfg = await config()
        let products = await products()
        let kept = await plan().filter { [.making, .ready, .posted].contains($0.state) }
        let slots = AutopilotPlanner.slots(from: Date(timeIntervalSince1970: Double(clock.now()) / 1000), perWeek: cfg.postsPerWeek, hour: cfg.hour)
        let assigned = AutopilotPlanner.assignProducts(slotCount: slots.count, topics: cfg.topics, products: products)
        let described = slots.indices.map { i -> (product: Product?, label: String) in
            (assigned[i].flatMap { id in products.first { $0.id == id } }, "Video \(i + 1)")
        }
        let history = (try? await content.recentCaptions(limit: 15)) ?? []
        let task = try await engine.runSpecialist(.video, title: localized("Monthly video plan", "План видео на месяц", uz: "Oylik video reja"),
                                                  brief: AutopilotPlanner.system + "\n\n" + AutopilotPlanner.prompt(slots: described, history: history))
        let ideas = AutopilotPlanner.parseIdeas(task.output)
        guard !ideas.isEmpty else { throw AiException(.server, Msg.planUnreadable()) }
        let fresh = slots.enumerated().map { i, at -> PlannedVideo in
            let idea = i < ideas.count ? ideas[i] : (described[i].product?.name ?? ideas[i % ideas.count])
            return PlannedVideo(at: at, idea: idea, productId: assigned[i])
        }
        let all = kept + fresh
        try await savePlan(all)
        return all
    }

    // MARK: Making and posting

    /// Makes (and, when set, posts) every video that is due, one after the other. A video interrupted last time is resumed.
    public func runDue() async {
        await lock.withLock { await self.runDueLocked(only: nil) }
    }

    /// Makes one planned video now, due or not.
    public func makeNow(_ id: UUID) async {
        await lock.withLock { await self.runDueLocked(only: id) }
    }

    private func runDueLocked(only: UUID?) async {
        let cfg = await config()
        guard only != nil || cfg.enabled else { return }
        let now = clock.now()
        for item in await plan() {
            if let only { guard item.id == only else { continue } }
            else { guard item.at <= now, item.state == .planned || item.state == .making else { continue } }
            if Task.isCancelled { return }
            await make(item, cfg)
        }
    }

    private func make(_ start: PlannedVideo, _ cfg: AutopilotConfig) async {
        let id = start.id
        await change(id) { $0.state = .making; $0.error = nil }
        do {
            let products = await products()
            let product = start.productId.flatMap { pid in products.first { $0.id == pid } }
            var projectId = start.projectId
            if projectId == nil {
                let now = clock.now()
                var p = VideoProject(title: String(start.idea.prefix(60)), mode: .fullAi, createdAt: now, updatedAt: now)
                p.durationSeconds = cfg.seconds; p.shortSidePx = 720
                p.objective = [start.idea, product.map { "\($0.name). \($0.details)" }].compactMap { $0 }.joined(separator: "\n")
                projectId = try await videos.save(p)
                await change(id) { $0.projectId = projectId }
                if let product, let pid = projectId {
                    // The product travels by its ID; the photos are taken from the warehouse entry of that ID and checked before Kling.
                    try? await settings.set(SettingKeys.videoProductId(pid), product.id.uuidString)
                    if let photo = product.photoMediaId { try? await settings.set(SettingKeys.videoProductMedia(pid), String(photo)) }
                }
            }
            guard let pid = projectId else { return }
            // Nobody watches a preview here, so the clips are made at the final quality at once.
            try await pipeline.generateVideo(pid, quality: .final)
            guard let project = try await videos.byId(pid), let out = project.outputMediaId, let file = try await media.byId(out) else {
                throw AiException(.server, localized("The video was not produced.", "Видео не создано.", uz: "Video yaratilmadi."))
            }
            if var product, let i = products.firstIndex(where: { $0.id == product.id }) {
                product.lastAdvertisedAt = clock.now()
                var all = products; all[i] = product
                try? await saveProducts(all)
            }
            await change(id) { $0.state = .ready }
            if cfg.autoPublish {
                let post = try await publishReel(project: project, file: file, idea: start.idea)
                await change(id) { $0.contentItemId = post.contentItemId; $0.state = post.state == .published ? .posted : .ready; $0.error = post.state == .published ? nil : post.lastError }
                await notify(localized("Video posted", "Видео опубликовано", uz: "Video e'lon qilindi"), project.title)
            } else {
                await notify(localized("A video is ready", "Видео готово", uz: "Video tayyor"),
                             localized("“\(project.title)” is ready. Open the app to post it.", "«\(project.title)» готово. Откройте приложение, чтобы опубликовать.", uz: "«\(project.title)» tayyor. E'lon qilish uchun ilovani oching."))
            }
        } catch is CancellationError {
            // The app was closed mid-way; it stays "making" and is resumed the next time the app opens.
        } catch {
            let message = (error as? AiException)?.message ?? error.localizedDescription
            await change(id) { $0.state = .failed; $0.error = message }
            await notify(localized("A video could not be made", "Не удалось сделать видео", uz: "Videoni yaratib bo'lmadi"), message)
        }
    }

    /// Posts a finished video as a Reel now: writes the caption and hashtags, approves it as the owner's own post and publishes it.
    /// Pass `idea` when the video came from the plan, so the caption follows it.
    public func publishReel(project: VideoProject, file: MediaFile, idea: String? = nil) async throws -> InstagramPost {
        let now = clock.now()
        var caption = project.captionText, hashtags = ""
        if let answer = try? await gateway.complete(role: .content, system: AutopilotPlanner.captionSystem,
                                                    messages: [.user(AutopilotPlanner.captionPrompt(idea: idea ?? project.objective, voiceover: project.voiceoverText))]),
           let root = LenientJson.parse(answer.text) as? [String: Any] {
            if let c = (root["caption"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { caption = c }
            hashtags = (root["hashtags"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        var item = ContentItem(title: project.title.isEmpty ? localized("Video", "Видео", uz: "Video") : project.title, createdAt: now, updatedAt: now)
        item.type = .reel; item.mediaId = file.id; item.agentRole = .video; item.caption = caption; item.hashtags = hashtags
        item = try ContentWorkflow.approve(item, now: now)
        item.id = try await content.save(item)
        let started = try await publisher.begin(item.id)
        var post = try await publisher.run(started.id)
        // Instagram can take longer to process a video than one run waits; keep going instead of stopping silently.
        var rounds = 0
        while [.pending, .mediaUploaded, .containerCreated, .readyToPublish].contains(post.state), rounds < 6 {
            rounds += 1
            post = try await publisher.run(post.id)
        }
        return post
    }

    /// Posts a planned video that is ready but was not posted (automatic posting off, or it failed to post).
    public func publishNow(_ id: UUID) async throws {
        guard let item = await plan().first(where: { $0.id == id }), let pid = item.projectId,
              let project = try await videos.byId(pid), let out = project.outputMediaId, let file = try await media.byId(out) else {
            throw AiException(.invalidRequest, localized("This video is not ready yet.", "Это видео ещё не готово.", uz: "Bu video hali tayyor emas."))
        }
        let post = try await publishReel(project: project, file: file, idea: item.idea)
        await change(id) { $0.contentItemId = post.contentItemId; $0.state = post.state == .published ? .posted : .ready; $0.error = post.state == .published ? nil : post.lastError }
    }
}
