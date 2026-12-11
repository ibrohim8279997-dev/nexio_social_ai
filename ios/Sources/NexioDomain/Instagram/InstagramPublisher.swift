import Foundation

public enum ContainerStatus: Sendable { case inProgress, finished, published, error, expired, unknown }
public struct ContainerState: Sendable { public var status: ContainerStatus; public var message: String?
    public init(_ status: ContainerStatus, message: String? = nil) { self.status = status; self.message = message } }
public struct IgProfile: Sendable { public var id: String; public var username: String; public var accountType: String
    public init(id: String, username: String, accountType: String) { self.id = id; self.username = username; self.accountType = accountType } }
public struct IgToken: Sendable { public var accessToken: String; public var expiresInSeconds: Int64?; public var userId: String?
    public init(accessToken: String, expiresInSeconds: Int64?, userId: String? = nil) { self.accessToken = accessToken; self.expiresInSeconds = expiresInSeconds; self.userId = userId } }
public struct IgMedia: Sendable { public var id: String; public var caption: String; public var permalink: String?
    public init(id: String, caption: String, permalink: String?) { self.id = id; self.caption = caption; self.permalink = permalink } }
public enum ContainerKind: Sendable { case image, reel, storyImage, storyVideo }

/// A video container that waits for the file to be sent straight to Instagram (no public URL needed). `uploadUri` is where Instagram says to send it.
public struct ResumableContainer: Sendable { public var id: String; public var uploadUri: String?
    public init(id: String, uploadUri: String?) { self.id = id; self.uploadUri = uploadUri } }

/// `delivered` says whether Instagram answered. False means the request may or may not have taken
/// effect, which is the case that must never be retried blindly.
public struct InstagramException: Error, Sendable, LocalizedError {
    public let message: String; public let delivered: Bool; public let authFailure: Bool; public let code: Int?
    public init(_ message: String, delivered: Bool, authFailure: Bool = false, code: Int? = nil) {
        self.message = message; self.delivered = delivered; self.authFailure = authFailure; self.code = code
    }
    public var errorDescription: String? { message }
}

/// Official Instagram Platform API calls only.
public protocol InstagramApi: Sendable {
    func profile(token: String) async throws -> IgProfile
    func createContainer(token: String, igUserId: String, kind: ContainerKind, mediaUrl: String, caption: String) async throws -> String
    /// A carousel child: an image container created with is_carousel_item=true. It is never published on its own.
    func createCarouselItem(token: String, igUserId: String, imageUrl: String) async throws -> String
    /// The CAROUSEL parent container over finished child containers, in order.
    func createCarousel(token: String, igUserId: String, childIds: [String], caption: String) async throws -> String
    func containerState(token: String, containerId: String) async throws -> ContainerState
    func publish(token: String, igUserId: String, containerId: String) async throws -> String
    func permalink(token: String, mediaId: String) async throws -> String?
    func recentMedia(token: String, igUserId: String) async throws -> [IgMedia]
    func insights(token: String, mediaId: String) async throws -> [String: Double]
    func refreshToken(token: String) async throws -> IgToken
    func exchangeCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken
    /// The same step for Facebook Login for Business, where the Instagram account is reached through a Facebook Page.
    func exchangeFacebookCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken
    /// Resumable upload, step 1: a REELS or STORIES video container that expects the file to be sent to Instagram directly.
    func createResumableContainer(token: String, igUserId: String, kind: ContainerKind, caption: String) async throws -> ResumableContainer
    /// Resumable upload, step 2: sends the whole file to the container.
    func uploadResumable(token: String, container: ResumableContainer, fileURL: URL) async throws
}

extension InstagramApi {
    public func createResumableContainer(token: String, igUserId: String, kind: ContainerKind, caption: String) async throws -> ResumableContainer {
        throw InstagramException(Msg.igSetupHosting(), delivered: false)
    }
    public func uploadResumable(token: String, container: ResumableContainer, fileURL: URL) async throws {
        throw InstagramException(Msg.igSetupHosting(), delivered: false)
    }
    public func exchangeFacebookCode(appId: String, appSecret: String, redirectUri: String, code: String) async throws -> IgToken {
        throw InstagramException(Msg.igNoToken(), delivered: false)
    }
}

/// Meta fetches media from a public URL, so a file must be reachable there while it publishes.
public protocol MediaHost: Sendable {
    func isConfigured() async -> Bool
    func upload(path: String, mimeType: String, key: String) async throws -> String
    func delete(key: String) async throws
}

public protocol InstagramRepository: Sendable {
    func observeAccount() -> Feed<InstagramAccount?>
    func observePosts() -> Feed<[InstagramPost]>
    func account() async throws -> InstagramAccount?
    func saveAccount(_ account: InstagramAccount) async throws
    func clearAccount() async throws
    func post(_ id: Int64) async throws -> InstagramPost?
    func byKey(_ key: String) async throws -> InstagramPost?
    /// The newest publication row for a content item, whatever approval created it.
    func latestFor(_ contentItemId: Int64) async throws -> InstagramPost?
    func insert(_ post: InstagramPost) async throws -> Int64
    func save(_ post: InstagramPost) async throws
    func published(limit: Int) async throws -> [InstagramPost]
    func saveAnalytics(_ records: [AnalyticsRecord]) async throws
    /// Every stored metric reading captured at or after `since`, oldest first.
    func observeAnalytics(since: Int64) -> Feed<[AnalyticsRecord]>
}

/// What has been done for one image of a carousel. Stored on the publication so a restart resumes.
public struct CarouselChild: Codable, Sendable, Equatable {
    public var position: Int
    public var mediaId: Int64
    public var hostedUrl: String?
    /// The Instagram child container for this image.
    public var containerId: String?
    public var finished = false
}

public enum CarouselProgress {
    public static func decode(_ text: String?) -> [CarouselChild] {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return (try? JSONDecoder().decode([CarouselChild].self, from: Data(text.utf8))) ?? []
    }
    public static func encode(_ children: [CarouselChild]) -> String {
        String(data: (try? JSONEncoder().encode(children)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }
}

/// Actors re-enter at every `await`, so the publisher needs a real lock to keep two workers from stepping one post at once.
public actor AsyncMutex {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public init() {}

    public func withLock<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        if locked { await withCheckedContinuation { waiters.append($0) } } else { locked = true }
        defer { release() }
        return try await body()
    }

    private func release() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}

/// Publication state machine. A step's outcome is stored before the next step starts, so a process
/// death resumes from the last known state. The final publish call writes `publishUncertain` first:
/// if the app dies or the network drops mid-call, the record says so, and only the container's own
/// status can release it. The unique idempotency key stops a second row for the same approval.
public final class InstagramPublisher: Sendable {
    public struct Blocked: Error, LocalizedError, Equatable { public let message: String
        init(_ m: String) { message = m }
        public var errorDescription: String? { message } }

    private static let maxPolls = 60
    private static let captionMatch = 60

    private let api: InstagramApi
    private let host: MediaHost
    private let repository: InstagramRepository
    private let content: ContentRepository
    private let media: MediaRepository
    private let credentials: CredentialStore
    private let activity: ActivityRepository
    private let clock: NexioClock
    private let pollMillis: UInt64
    private let lock = AsyncMutex()

    public init(api: InstagramApi, host: MediaHost, repository: InstagramRepository, content: ContentRepository, media: MediaRepository,
                credentials: CredentialStore, activity: ActivityRepository, clock: NexioClock = .system, pollMillis: UInt64 = 5_000) {
        self.api = api; self.host = host; self.repository = repository; self.content = content; self.media = media
        self.credentials = credentials; self.activity = activity; self.clock = clock; self.pollMillis = pollMillis
    }

    private func token() async throws -> String {
        guard let t = try await credentials.get(CredentialAlias.instagramToken) else { throw Blocked(Msg.igConnectFirst()) }
        return t
    }

    private func keyFor(_ item: ContentItem) -> String { "content-\(item.id)-\(item.approvedAt.map(String.init) ?? "null")" }

    /// Creates or resumes the publication for an approved post. Refuses anything else.
    public func begin(_ itemId: Int64) async throws -> InstagramPost {
        try await lock.withLock { try await self.beginLocked(itemId) }
    }

    private func beginLocked(_ itemId: Int64) async throws -> InstagramPost {
        guard var item = try await content.item(itemId) else { throw Blocked(Msg.postGone()) }
        guard [.approved, .scheduled, .publishing, .failed].contains(item.status) else { throw Blocked(Msg.onlyApprovedPublishable()) }
        let children = item.type == .carousel ? try await content.carouselMedia(item.id) : []
        if let p = ContentWorkflow.problemForPublishing(item, children) { throw Blocked(p) }
        guard let account = try await repository.account() else { throw Blocked(Msg.igConnectFirst()) }
        if account.needsReconnect { throw Blocked(Msg.igReconnectFirst()) }
        // Without a hosting service only a video can be posted: it is sent straight to Instagram. Images and carousels need the hosting.
        if await !host.isConfigured(), try await directVideoFile(item) == nil { throw Blocked(Msg.igSetupHosting()) }
        // Re-approval changes the key, so the newest row for this item decides first.
        if let latest = try await repository.latestFor(item.id) {
            if latest.state == .published { try await markItemPublished(item.id); throw Blocked(Msg.alreadyPublished()) }
            if latest.state != .failed {
                item.status = .publishing; item.errorMessage = nil
                try await content.save(item)
                return latest
            }
            if let c = latest.containerId, !c.trimmingCharacters(in: .whitespaces).isEmpty { try await checkOldContainer(latest) }
        }
        let key = keyFor(item)
        let post: InstagramPost
        if let existing = try await repository.byKey(key) {
            if existing.state == .published { try await markItemPublished(item.id); throw Blocked(Msg.alreadyPublished()) }
            if existing.state == .failed {
                var reset = existing
                reset.state = .pending; reset.hostedMediaUrl = nil; reset.containerId = nil; reset.carouselProgress = nil; reset.lastError = nil
                post = try await update(reset)
            } else { post = existing }
        } else {
            let now = clock.now()
            var row = InstagramPost(contentItemId: item.id, igUserId: account.igUserId, idempotencyKey: key, createdAt: now, updatedAt: now)
            row.id = try await repository.insert(row)
            post = row
        }
        item.status = .publishing; item.errorMessage = nil
        try await content.save(item)
        return post
    }

    /// A failed row that still holds a container may have been published anyway (a 4xx or a timeout on
    /// the final call proves little). Ask Instagram before a second post is created.
    private func checkOldContainer(_ old: InstagramPost) async throws {
        let state: ContainerState
        do { state = try await api.containerState(token: try await token(), containerId: old.containerId ?? "") }
        catch let e as InstagramException {
            // Auth failures say nothing about the container either.
            if !e.delivered || e.authFailure { throw Blocked(Msg.igCheckEarlierAttemptLater()) }
            return
        }
        if state.status == .published {
            _ = try await confirmPublished(old, mediaId: await findPublishedId(old))
            throw Blocked(Msg.alreadyPublished())
        }
    }

    private func markItemPublished(_ itemId: Int64) async throws {
        guard var item = try await content.item(itemId), item.status != .published else { return }
        item.status = .published; item.errorMessage = nil
        try await content.save(item)
    }

    /// Moves the publication forward as far as it can go right now.
    public func run(_ postId: Int64) async throws -> InstagramPost {
        try await lock.withLock { try await self.runLocked(postId) }
    }

    private func runLocked(_ postId: Int64) async throws -> InstagramPost {
        guard var post = try await repository.post(postId) else { throw Blocked(Msg.publicationGone()) }
        if post.state == .published { try await markItemPublished(post.contentItemId); return post }
        while true {
            let before = post.state
            do { post = try await step(post) }
            catch let e as InstagramException {
                // A carousel step saves progress as it goes, so handle the row as stored, not as this loop saw it.
                return try await handle(try await repository.post(postId) ?? post, e)
            }
            if post.state == before || post.state == .published || post.state == .failed { return post }
            // The final call just left the post uncertain. Settling it is a separate, later run: looping here would
            // reconcile and publish again at once, which on a flaky link is a hot loop and never a safe retry.
            if before == .readyToPublish && post.state == .publishUncertain { return post }
        }
    }

    private func step(_ post: InstagramPost) async throws -> InstagramPost {
        switch post.state {
        case .pending: try await upload(post)
        case .mediaUploaded: try await createContainer(post)
        case .containerCreated: try await awaitProcessing(post)
        case .readyToPublish: try await publish(post)
        case .publishUncertain: try await reconcile(post)
        case .published, .failed: post
        }
    }

    /// The video of a Reel or Story, when there is one; nil for images and carousels.
    private func directVideoFile(_ item: ContentItem) async throws -> MediaFile? {
        guard item.type != .carousel, let id = item.mediaId, let file = try await media.byId(id), file.kind == .video else { return nil }
        return file
    }

    /// No public URL: Instagram makes a container that waits for the file, and the file is sent to it from this phone.
    private func uploadDirect(_ post: InstagramPost, _ item: ContentItem, _ file: MediaFile) async throws -> InstagramPost {
        let tok = try await token()
        let container = try await api.createResumableContainer(token: tok, igUserId: post.igUserId, kind: item.type == .story ? .storyVideo : .reel, caption: caption(item))
        do { try await api.uploadResumable(token: tok, container: container, fileURL: URL(fileURLWithPath: media.absolutePath(file))) }
        catch let e as InstagramException { throw e }
        catch { throw InstagramException(error.localizedDescription, delivered: false) }
        var next = post; next.state = .containerCreated; next.containerId = container.id
        return try await update(next)
    }

    private func upload(_ post: InstagramPost) async throws -> InstagramPost {
        let item = try await itemOf(post)
        if await !host.isConfigured(), let file = try await directVideoFile(item) { return try await uploadDirect(post, item, file) }
        if item.type == .carousel { return try await uploadCarousel(post, item) }
        guard let mediaId = item.mediaId else { throw Blocked(Msg.postNoMedia()) }
        guard let file = try await media.byId(mediaId) else { throw Blocked(Msg.mediaFileMissing()) }
        let url: String
        do { url = try await host.upload(path: media.absolutePath(file), mimeType: file.mimeType, key: hostedKey(post)) }
        catch let e as InstagramException { throw e }
        catch { throw InstagramException(Msg.hostingUnreachable(error.localizedDescription), delivered: true) }
        var next = post; next.state = .mediaUploaded; next.hostedMediaUrl = url
        return try await update(next)
    }

    private func createContainer(_ post: InstagramPost) async throws -> InstagramPost {
        let item = try await itemOf(post)
        if item.type == .carousel { return try await createCarousel(post, item) }
        guard let mediaId = item.mediaId else { throw Blocked(Msg.postNoMedia()) }
        guard let file = try await media.byId(mediaId) else { throw Blocked(Msg.mediaFileMissing()) }
        let video = file.kind == .video
        let kind: ContainerKind = item.type == .story ? (video ? .storyVideo : .storyImage) : (video ? .reel : .image)
        let id = try await api.createContainer(token: try await token(), igUserId: post.igUserId, kind: kind, mediaUrl: post.hostedMediaUrl ?? "", caption: caption(item))
        var next = post; next.state = .containerCreated; next.containerId = id
        return try await update(next)
    }

    private func caption(_ item: ContentItem) -> String {
        [item.caption, item.hashtags].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n\n")
    }

    /// Saves one image's progress (and everything before it) before the next network step.
    private func saveChildren(_ post: InstagramPost, _ children: [CarouselChild]) async throws -> InstagramPost {
        var next = post; next.carouselProgress = CarouselProgress.encode(children)
        return try await update(next)
    }

    private func replacing(_ children: [CarouselChild], _ changed: CarouselChild) -> [CarouselChild] {
        children.map { $0.position == changed.position ? changed : $0 }
    }

    /// Carousel step 1: every image goes to the hosting service under its own key. The image list is
    /// frozen into the row first, so the owner's order cannot change under a half-finished attempt.
    private func uploadCarousel(_ start: InstagramPost, _ item: ContentItem) async throws -> InstagramPost {
        var post = start
        var children = CarouselProgress.decode(post.carouselProgress)
        if children.isEmpty {
            let files = try await content.carouselMedia(item.id)
            if let p = ContentWorkflow.carouselProblem(files) { throw Blocked(p) }
            children = files.enumerated().map { CarouselChild(position: $0.offset, mediaId: $0.element.id) }
            post = try await saveChildren(post, children)
        }
        for child in children where child.hostedUrl == nil {
            guard let file = try await media.byId(child.mediaId) else { throw Blocked(Msg.mediaFileMissing()) }
            if file.kind != .image { throw Blocked(Msg.carouselImagesOnly(file.displayName)) }
            let url: String
            do { url = try await host.upload(path: media.absolutePath(file), mimeType: file.mimeType, key: hostedKey(post, child.position)) }
            catch let e as InstagramException { throw e }
            catch { throw InstagramException(Msg.hostingUnreachable(error.localizedDescription), delivered: true) }
            var changed = child; changed.hostedUrl = url
            children = replacing(children, changed)
            post = try await saveChildren(post, children)
        }
        post.state = .mediaUploaded
        return try await update(post)
    }

    /// Carousel step 2: a child container per image, each waited on until FINISHED, and only then the
    /// CAROUSEL parent. If any child errors or expires the post fails here and no parent exists.
    private func createCarousel(_ start: InstagramPost, _ item: ContentItem) async throws -> InstagramPost {
        var post = start
        var children = CarouselProgress.decode(post.carouselProgress)
        if children.isEmpty || children.contains(where: { $0.hostedUrl == nil }) { throw Blocked(Msg.postNoMedia()) }
        let tok = try await token()
        for child in children where child.containerId == nil {
            let id = try await api.createCarouselItem(token: tok, igUserId: post.igUserId, imageUrl: child.hostedUrl ?? "")
            var changed = child; changed.containerId = id
            children = replacing(children, changed)
            post = try await saveChildren(post, children)
        }
        var round = 0
        while children.contains(where: { !$0.finished }) {
            for child in children where !child.finished {
                let state = try await api.containerState(token: tok, containerId: child.containerId ?? "")
                switch state.status {
                case .finished:
                    var changed = child; changed.finished = true
                    children = replacing(children, changed)
                    post = try await saveChildren(post, children)
                case .error, .expired, .published:
                    return try await fail(post, state.message ?? Msg.carouselItemFailed(child.position + 1))
                case .inProgress, .unknown: break
                }
            }
            if children.allSatisfy(\.finished) { break }
            round += 1
            if round >= Self.maxPolls { return post }
            try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
        }
        let parent = try await api.createCarousel(token: tok, igUserId: post.igUserId,
                                                  childIds: children.sorted { $0.position < $1.position }.map { $0.containerId ?? "" }, caption: caption(item))
        post.state = .containerCreated; post.containerId = parent
        return try await update(post)
    }

    private func awaitProcessing(_ post: InstagramPost) async throws -> InstagramPost {
        for _ in 0..<Self.maxPolls {
            let state = try await api.containerState(token: try await token(), containerId: post.containerId ?? "")
            switch state.status {
            case .finished: var n = post; n.state = .readyToPublish; return try await update(n)
            case .published: return try await confirmPublished(post, mediaId: nil)
            case .error, .expired: return try await fail(post, state.message ?? Msg.igProcessFailed())
            case .inProgress, .unknown: try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
            }
        }
        return post
    }

    private func publish(_ post: InstagramPost) async throws -> InstagramPost {
        var pending = post; pending.state = .publishUncertain; pending.attempts = post.attempts + 1
        pending = try await update(pending)
        do {
            let id = try await api.publish(token: try await token(), igUserId: post.igUserId, containerId: post.containerId ?? "")
            return try await confirmPublished(pending, mediaId: id)
        } catch let e as InstagramException {
            // A definite refusal means nothing was posted; anything else stays uncertain.
            if e.delivered { return try await fail(pending, e.message) }
            var n = pending; n.lastError = e.message
            return try await update(n)
        }
    }

    /// Asks Instagram what actually happened. Only a clear answer changes the state.
    private func reconcile(_ post: InstagramPost) async throws -> InstagramPost {
        let state = try await api.containerState(token: try await token(), containerId: post.containerId ?? "")
        switch state.status {
        case .published: return try await confirmPublished(post, mediaId: await findPublishedId(post))
        case .finished: var n = post; n.state = .readyToPublish; n.lastError = nil; return try await update(n)
        case .error, .expired: return try await fail(post, state.message ?? Msg.igNotPublished())
        case .inProgress, .unknown: return post
        }
    }

    private func findPublishedId(_ post: InstagramPost) async -> String? {
        guard let item = try? await itemOf(post), !item.caption.trimmingCharacters(in: .whitespaces).isEmpty,
              let tok = try? await token() else { return nil }  // A blank caption would match the newest post whatever it is.
        let prefix = String(item.caption.prefix(Self.captionMatch))
        return (try? await api.recentMedia(token: tok, igUserId: post.igUserId))?.first { $0.caption.hasPrefix(prefix) }?.id
    }

    private func confirmPublished(_ post: InstagramPost, mediaId: String?) async throws -> InstagramPost {
        var link: String?
        if let mediaId, let tok = try? await token() { link = (try? await api.permalink(token: tok, mediaId: mediaId)) ?? nil }
        var done = post
        done.state = .published; done.publishedMediaId = mediaId; done.permalink = link; done.publishedAt = clock.now(); done.lastError = nil
        done = try await update(done)
        var item = try await itemOf(post)
        item.status = .published; item.errorMessage = nil
        try await content.save(item)
        await cleanUp(post)
        try await activity.log(Msg.logPublished(), detail: item.title)
        return done
    }

    private func fail(_ post: InstagramPost, _ message: String) async throws -> InstagramPost {
        var f = post; f.state = .failed; f.lastError = message
        f = try await update(f)
        var item = try await itemOf(post)
        item.status = .failed; item.errorMessage = message
        try await content.save(item)
        await cleanUp(post)
        try await activity.notice(dedupeKey: "publish.\(post.id).\(post.attempts)", severity: .error, title: Msg.noticePublishFailed(), body: message)
        return f
    }

    private func handle(_ post: InstagramPost, _ e: InstagramException) async throws -> InstagramPost {
        if e.authFailure {
            if var acc = try await repository.account() { acc.needsReconnect = true; try await repository.saveAccount(acc) }
            try await activity.notice(dedupeKey: "instagram.reconnect", severity: .error, title: Msg.noticeReconnectTitle(), body: Msg.noticeReconnectBody())
        }
        if e.delivered && !e.authFailure && post.state != .publishUncertain { return try await fail(post, e.message) }
        var n = post; n.lastError = e.message
        return try await update(n)
    }

    /// The owner's verdict after checking Instagram, for when the API cannot settle an uncertain post.
    public func resolveManually(_ postId: Int64, wasPublished: Bool) async throws {
        try await lock.withLock {
            guard let post = try await self.repository.post(postId) else { return }
            if post.state != .publishUncertain { throw Blocked(Msg.notWaitingDecision()) }
            if wasPublished { _ = try await self.confirmPublished(post, mediaId: await self.findPublishedId(post)) }
            else { _ = try await self.fail(post, Msg.confirmedNotPublished()) }
        }
    }

    private func hostedKey(_ post: InstagramPost) -> String { "nexio/\(post.idempotencyKey)" }
    /// A carousel image gets its own key, so deleting one never touches another.
    private func hostedKey(_ post: InstagramPost, _ position: Int) -> String { "\(hostedKey(post))/\(position)" }

    private func hostedKeys(_ post: InstagramPost) async -> [String] {
        // Progress is saved image by image, so read the stored row rather than trusting the caller's copy.
        let stored = (try? await repository.post(post.id))?.carouselProgress ?? post.carouselProgress
        let children = CarouselProgress.decode(stored)
        return children.isEmpty ? [hostedKey(post)] : children.map { hostedKey(post, $0.position) }
    }

    /// Deletes every hosted file of the attempt, even if one delete fails; a leftover is reported to the owner.
    private func cleanUp(_ post: InstagramPost) async {
        var remaining: [String] = []
        for key in await hostedKeys(post) {
            do { try await host.delete(key: key) } catch { remaining.append(key) }
        }
        if !remaining.isEmpty {
            let title = (try? await content.item(post.contentItemId))?.title ?? "#\(post.contentItemId)"
            _ = try? await activity.notice(dedupeKey: "cleanup.\(post.id)", severity: .warning, title: Msg.noticePublicFileRemains(),
                                           body: Msg.noticePublicFileRemainsBody(title, remaining.joined(separator: ", ")))
        }
    }

    private func itemOf(_ post: InstagramPost) async throws -> ContentItem {
        guard let item = try await content.item(post.contentItemId) else { throw Blocked(Msg.postGone()) }
        return item
    }

    private func update(_ post: InstagramPost) async throws -> InstagramPost {
        var next = post; next.updatedAt = clock.now()
        try await repository.save(next)
        return next
    }
}

public final class InstagramAnalytics: Sendable {
    private static let recentPosts = 30
    private let api: InstagramApi, repository: InstagramRepository, credentials: CredentialStore, clock: NexioClock

    public init(api: InstagramApi, repository: InstagramRepository, credentials: CredentialStore, clock: NexioClock = .system) {
        self.api = api; self.repository = repository; self.credentials = credentials; self.clock = clock
    }

    /// Stores real figures from Instagram; a post it cannot read is skipped, never estimated.
    public func sync() async throws -> Int {
        guard let token = try await credentials.get(CredentialAlias.instagramToken) else { return 0 }
        let now = clock.now()
        var records: [AnalyticsRecord] = []
        for id in try await repository.published(limit: Self.recentPosts).compactMap(\.publishedMediaId) {
            let metrics = (try? await api.insights(token: token, mediaId: id)) ?? [:]
            for (metric, value) in metrics { records.append(AnalyticsRecord(mediaId: id, metric: metric, value: value, capturedAt: now)) }
        }
        if !records.isEmpty { try await repository.saveAnalytics(records) }
        return records.count
    }
}
