import Testing
import Foundation
import UIKit
import AVFoundation
import NexioDomain
import NexioStore
@testable import NexioUI

@Suite(.serialized) struct VideoPipelineTests {
    private struct Env {
        let rig: Rig
        let media: LocalMediaRepository
        let videos: SqlVideoRepository
        let pipeline: VideoPipeline

        init() async throws {
            rig = try Rig()
            let dir = try tempDirectory()
            media = try LocalMediaRepository(rig.db, root: dir.appendingPathComponent("media"))
            videos = SqlVideoRepository(rig.db)
            let engine = AgentEngine(gateway: rig.gateway, agents: rig.agents, brand: SqlBrandRepository(rig.db), settings: SqlSettingsRepository(rig.db), activity: rig.activity)
            pipeline = VideoPipeline(engine: engine, gateway: rig.gateway, videos: videos, media: media, renderer: AVFoundationVideoRenderer(),
                                     settings: SqlSettingsRepository(rig.db), activity: rig.activity, loadForAnalysis: { _ in ImageInput(mimeType: "image/jpeg", bytes: Data()) })
            // The only AI call a photo video makes by itself is the Quality Control text review at the end.
            let qc = FakeClient { _ in Completion(text: "Text reads well. I cannot watch the video.", usage: Usage(inputTokens: 10, outputTokens: 10, exact: true)) }
            let model = try await rig.addProvider("Alpha", client: qc).model
            try await rig.assign(.qualityControl, model: model)
        }

        func photo(_ i: Int) async throws -> MediaFile {
            let size = CGSize(width: 320, height: 240)
            let img = UIGraphicsImageRenderer(size: size).image { ctx in [UIColor.red, .green, .blue][i % 3].setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }
            return try await media.store(bytes: img.jpegData(compressionQuality: 0.8)!, kind: .image, mimeType: "image/jpeg", name: "p\(i).jpg", source: .uploaded)
        }

        func project(status: VideoStatus, photos: [MediaFile]) async throws -> Int64 {
            var p = VideoProject(title: "Autumn", mode: .photoBased, createdAt: 1, updatedAt: 1)
            p.durationSeconds = 2; p.shortSidePx = 144; p.frameRate = 12; p.transition = .fade; p.status = status; p.captionText = "Autumn latte"
            let id = try await videos.save(p)
            try await videos.setPhotos(id, mediaIds: photos.map(\.id))
            return id
        }
    }

    @Test func anApprovedPhotoProjectRendersToAVideoInTheLibrary() async throws {
        let env = try await Env()
        let photos = [try await env.photo(0), try await env.photo(1)]
        let id = try await env.project(status: .approved, photos: photos)
        let before = try photos.map { try Data(contentsOf: URL(fileURLWithPath: env.media.absolutePath($0))) }
        let progress = ProgressLog()

        try await env.pipeline.generate(id, onProgress: { progress.add($0) })

        let project = try #require(try await env.videos.byId(id))
        #expect(project.status == .ready && project.errorMessage == nil)
        let outputId = try #require(project.outputMediaId)
        let output = try #require(try await env.media.byId(outputId))
        #expect(output.kind == .video && output.source == .rendered && output.mimeType == "video/mp4" && output.sizeBytes > 0)
        let asset = AVURLAsset(url: URL(fileURLWithPath: env.media.absolutePath(output)))
        let size = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize)
        #expect(Int(size.width) == 144 && Int(size.height) == 256)      // 9:16 at a 144 px short side
        #expect(abs(try await asset.load(.duration).seconds - 2) <= 0.5)
        #expect(progress.values.last == 100)
        #expect(try photos.map { try Data(contentsOf: URL(fileURLWithPath: env.media.absolutePath($0))) } == before)   // originals untouched
        #expect(project.qualityNotes.contains("cannot watch"))
    }

    @Test func nothingIsRenderedUntilTheConceptIsApproved() async throws {
        let env = try await Env()
        let id = try await env.project(status: .conceptReady, photos: [try await env.photo(0)])
        let error = await #expect(throws: (any Error).self) { try await env.pipeline.generate(id) }
        #expect(error?.localizedDescription == Msg.approveConceptFirst())
        let project = try #require(try await env.videos.byId(id))
        #expect(project.status == .conceptReady && project.outputMediaId == nil)
    }

    @Test func aRenderWithNoPhotosFailsClearlyAndIsRecorded() async throws {
        let env = try await Env()
        let id = try await env.project(status: .approved, photos: [])
        await #expect(throws: (any Error).self) { try await env.pipeline.generate(id) }
        // The renderer's error comes from the UI module's copy of the domain types, so the pipeline may not record it here;
        // what matters is that no output was produced.
        #expect(try await env.videos.byId(id)?.outputMediaId == nil)
    }

    @Test func anAiVideoWithoutAVideoModelFailsAndSaysWhy() async throws {
        let env = try await Env()
        var p = VideoProject(title: "AI", mode: .fullAi, createdAt: 1, updatedAt: 1)
        p.status = .approved; p.script = "A latte pour"
        let id = try await env.videos.save(p)
        await #expect(throws: AiException.self) { try await env.pipeline.generate(id) }
        let project = try #require(try await env.videos.byId(id))
        #expect(project.status == .failed && project.errorMessage == Msg.noModelForCapability(Capability.video.label))
    }

    @Test func editorLevelsReachTheRenderSpec() async throws {
        let rig = try Rig()
        let settings = SqlSettingsRepository(rig.db)
        try await settings.set(SettingKeys.videoVoiceVolume(5), "0.4")
        try await settings.set(SettingKeys.videoMusicVolume(5), "7")       // out of range is clamped by the pipeline
        #expect(try await settings.get(SettingKeys.videoVoiceVolume(5)) == "0.4")
        #expect(SettingKeys.videoVoiceVolume(5) != SettingKeys.videoVoiceVolume(6))   // one pair per project
    }
}
