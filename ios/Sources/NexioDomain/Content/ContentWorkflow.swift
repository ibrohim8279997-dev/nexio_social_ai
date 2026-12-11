import Foundation

/// The only allowed moves between content statuses; publishing can never skip the owner's approval.
public enum ContentWorkflow {
    public struct Blocked: Error, LocalizedError, Equatable { public let message: String
        public var errorDescription: String? { message }
        init(_ m: String) { message = m } }

    public static let carouselMin = 2
    public static let carouselMax = 10
    private static let captionLimit = 2200
    private static let hashtagLimit = 30

    /// `children` are the carousel's images in the owner's order; they matter only for a carousel,
    /// which cannot be approved with fewer than `carouselMin` or more than `carouselMax` images.
    public static func approve(_ item: ContentItem, now: Int64, children: [MediaFile] = []) throws -> ContentItem {
        guard [.draft, .review, .failed].contains(item.status) else { throw Blocked(Msg.approveOnlyDrafts()) }
        if item.type == .carousel, let p = carouselProblem(children) { throw Blocked(p) }
        var out = item; out.status = .approved; out.approvedAt = now; out.errorMessage = nil
        return out
    }

    public static func schedule(_ item: ContentItem, now: Int64, children: [MediaFile] = []) throws -> ContentItem {
        guard item.status == .approved else { throw Blocked(Msg.approveBeforeScheduling()) }
        if let p = problemForPublishing(item, children) { throw Blocked(p) }
        guard let at = item.scheduledAt else { throw Blocked(Msg.chooseDateTime()) }
        guard at > now else { throw Blocked(Msg.chooseFutureTime()) }
        var out = item; out.status = .scheduled
        return out
    }

    public static func unschedule(_ item: ContentItem) throws -> ContentItem {
        guard item.status == .scheduled else { throw Blocked(Msg.notScheduled()) }
        var out = item; out.status = .approved
        return out
    }

    /// Any text or media change after approval needs a fresh approval. A carousel's images live in
    /// their own table, so the caller says whether their set or order changed.
    public static func edited(before: ContentItem, after: ContentItem, carouselChanged: Bool = false) -> ContentItem {
        let changed = before.caption != after.caption || before.hashtags != after.hashtags || before.mediaId != after.mediaId
            || before.title != after.title || before.type != after.type || (after.type == .carousel && carouselChanged)
        let approved = before.status == .approved || before.status == .scheduled
        guard changed && approved else { return after }
        var out = after; out.status = .review; out.approvedAt = nil
        return out
    }

    public static func canEdit(_ status: ContentStatus) -> Bool { status != .publishing && status != .published }

    /// Nil when `children` make a valid carousel: 2 to 10 images. Video children are not offered by this version.
    public static func carouselProblem(_ children: [MediaFile]) -> String? {
        if !(carouselMin...carouselMax).contains(children.count) { return Msg.carouselCount(carouselMin, carouselMax) }
        return children.first(where: { $0.kind != .image }).map { Msg.carouselImagesOnly($0.displayName) }
    }

    public static func problemForPublishing(_ item: ContentItem, _ children: [MediaFile] = []) -> String? {
        if item.approvedAt == nil { return Msg.notApproved() }
        if item.type == .carousel, let p = carouselProblem(children) { return p }
        if item.type != .carousel && item.mediaId == nil { return Msg.needsMedia() }
        if item.caption.count + item.hashtags.count > captionLimit { return Msg.captionLimit(captionLimit) }
        if item.hashtags.filter({ $0 == "#" }).count > hashtagLimit { return Msg.hashtagLimit(hashtagLimit) }
        return nil
    }
}
