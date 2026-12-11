import Testing
import Foundation
import NexioDomain
import NexioStore
@testable import NexioUI

struct MediaUsageTests {
    private struct Env {
        let content: SqlContentRepository
        let brand: SqlBrandRepository
        let media: LocalMediaRepository
        var service: MediaUsageService { MediaUsageService(content: content, brand: brand, media: media) }

        init() throws {
            let dir = try tempDirectory()
            let db = try NexioDatabase(path: dir.appendingPathComponent(NexioDatabase.fileName).path)
            content = SqlContentRepository(db); brand = SqlBrandRepository(db)
            media = try LocalMediaRepository(db, root: dir.appendingPathComponent("media"))
        }

        func image(_ text: String) async throws -> MediaFile {
            try await media.store(bytes: Data(text.utf8), kind: .image, mimeType: "image/jpeg", name: "\(text).jpg", source: .uploaded)
        }

        func approvedPost(_ title: String, media id: Int64?, type: ContentType = .imagePost) async throws -> ContentItem {
            var item = ContentItem(title: title, createdAt: 1, updatedAt: 1)
            item.type = type; item.mediaId = id; item.caption = "Hello"; item.status = .approved; item.approvedAt = 5
            item.id = try await content.save(item)
            return item
        }
    }

    @Test func findsTheLogoPostsAndCarousels() async throws {
        let env = try Env()
        let photo = try await env.image("photo"), other = try await env.image("other")
        let post = try await env.approvedPost("Post", media: photo.id)
        let carousel = try await env.approvedPost("Carousel", media: nil, type: .carousel)
        try await env.content.setCarouselMedia(carousel.id, mediaIds: [photo.id, other.id])
        var profile = BrandProfile(); profile.logoMediaId = photo.id
        try await env.brand.save(profile)

        let usage = try await env.service.usage(of: photo)

        #expect(usage.isBrandLogo)
        #expect(usage.posts.map(\.id) == [post.id])
        #expect(usage.carousels.map(\.id) == [carousel.id])
        #expect(try await env.service.usage(of: other).isBrandLogo == false)
    }

    @Test func deletingClearsEveryReferenceAndSendsApprovedPostsBackToReview() async throws {
        let env = try Env()
        let photo = try await env.image("photo"), other = try await env.image("other"), third = try await env.image("third")
        let post = try await env.approvedPost("Post", media: photo.id)
        let carousel = try await env.approvedPost("Carousel", media: nil, type: .carousel)
        try await env.content.setCarouselMedia(carousel.id, mediaIds: [photo.id, other.id, third.id])
        var profile = BrandProfile(); profile.logoMediaId = photo.id
        try await env.brand.save(profile)
        let path = env.media.absolutePath(photo)
        #expect(FileManager.default.fileExists(atPath: path))

        try await env.service.delete(photo)

        let savedPost = try #require(try await env.content.item(post.id))
        #expect(savedPost.mediaId == nil && savedPost.status == .review && savedPost.approvedAt == nil)
        let savedCarousel = try #require(try await env.content.item(carousel.id))
        #expect(savedCarousel.status == .review)
        #expect(try await env.content.carouselMedia(carousel.id).map(\.id) == [other.id, third.id])
        #expect(try await env.brand.get()?.logoMediaId == nil)
        #expect(try await env.media.byId(photo.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await env.media.byId(other.id) != nil)   // the others stay
    }

    @Test func deletingAnUnusedFileJustRemovesIt() async throws {
        let env = try Env()
        let photo = try await env.image("lonely")
        #expect(try await env.service.usage(of: photo).isEmpty)
        try await env.service.delete(photo)
        #expect(try await env.media.byId(photo.id) == nil)
    }

    @Test func importingTheSameBytesTwiceKeepsOneFile() async throws {
        let env = try Env()
        let a = try await env.image("same"), b = try await env.image("same")
        #expect(a.id == b.id)
    }

    @Test func importCopiesAndNeverTouchesTheOriginal() async throws {
        let env = try Env()
        let original = try tempDirectory().appendingPathComponent("original.jpg")
        try Data("original bytes".utf8).write(to: original)
        let file = try await env.media.importFile(at: original, source: .uploaded)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: original) == Data("original bytes".utf8))
        #expect(env.media.absolutePath(file) != original.path)
    }
}
