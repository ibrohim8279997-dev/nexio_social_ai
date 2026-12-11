import Foundation
import NexioDomain

/// Where a media file is used. A file can be the brand logo, a post's image or video, or one image of a carousel.
struct MediaUsage: Equatable {
    var isBrandLogo = false
    var posts: [ContentItem] = []
    var carousels: [ContentItem] = []
    var isEmpty: Bool { !isBrandLogo && posts.isEmpty && carousels.isEmpty }
    var count: Int { (isBrandLogo ? 1 : 0) + posts.count + carousels.count }
}

/// Finds where a file is used and deletes it without leaving dangling references.
/// A post that loses its media goes back to review, because an approved post must not change silently.
struct MediaUsageService {
    let content: ContentRepository
    let brand: BrandRepository
    let media: MediaRepository

    func usage(of file: MediaFile) async throws -> MediaUsage {
        var usage = MediaUsage()
        usage.isBrandLogo = try await brand.get()?.logoMediaId == file.id
        var items: [ContentItem] = []
        for await all in content.observeAll() { items = all; break }
        usage.posts = items.filter { $0.mediaId == file.id }
        for item in items where item.type == .carousel {
            if try await content.carouselMedia(item.id).contains(where: { $0.id == file.id }) { usage.carousels.append(item) }
        }
        return usage
    }

    /// Clears every reference first, then removes the row and the file. Nothing outside the app's own copy is touched.
    func delete(_ file: MediaFile) async throws {
        let usage = try await usage(of: file)
        for post in usage.posts {
            var after = post; after.mediaId = nil
            _ = try await content.save(ContentWorkflow.edited(before: post, after: after))
        }
        for post in usage.carousels {
            let remaining = try await content.carouselMedia(post.id).map(\.id).filter { $0 != file.id }
            try await content.setCarouselMedia(post.id, mediaIds: remaining)
            _ = try await content.save(ContentWorkflow.edited(before: post, after: post, carouselChanged: true))
        }
        if usage.isBrandLogo, var profile = try await brand.get() {
            profile.logoMediaId = nil
            try await brand.save(profile)
        }
        try await media.delete(file)
    }
}
