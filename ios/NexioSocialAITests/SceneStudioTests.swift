import Testing
import Foundation
import UIKit
import AVFoundation
import NexioDomain
import NexioStore
@testable import NexioUI

struct SceneParsingTests {
    @Test func scenesAreReadFromChattyJsonAndClamped() {
        let text = #"Here: {"scenes":[{"prompt":"Latte pour, close up","seconds":5},{"prompt":"  ","seconds":3},{"prompt":"Cafe door","seconds":99},{"prompt":"Cheers","seconds":"4"},{"seconds":4}]}"#
        let scenes = SceneStudio.parse(text, totalSeconds: 60)
        #expect(scenes.map(\.prompt) == ["Latte pour, close up", "Cafe door", "Cheers"])
        #expect(scenes.map(\.seconds) == [5, VideoScene.maxSeconds, 4])
    }

    @Test func theTotalIsSqueezedToTheRequestedLengthLongestFirst() {
        let json = #"{"scenes":[{"prompt":"a","seconds":10},{"prompt":"b","seconds":10},{"prompt":"c","seconds":4}]}"#
        let scenes = SceneStudio.parse(json, totalSeconds: 15)
        #expect(SceneStudio.totalSeconds(scenes) <= 15)
        #expect(scenes.allSatisfy { $0.seconds >= VideoScene.minSeconds })
        #expect(scenes[2].seconds <= 4)
    }

    @Test func moreThanTheMaximumNumberOfScenesAreCut() {
        let many = "{\"scenes\":[" + (0..<30).map { "{\"prompt\":\"s\($0)\",\"seconds\":2}" }.joined(separator: ",") + "]}"
        #expect(SceneStudio.parse(many, totalSeconds: 600).count == VideoScene.maxScenes)
    }

    @Test func unreadableAnswersGiveNoScenes() {
        #expect(SceneStudio.parse("I would rather chat.", totalSeconds: 15).isEmpty)
        #expect(SceneStudio.parse(#"{"scenes":"none"}"#, totalSeconds: 15).isEmpty)
    }

    @Test func scenesSurviveSavingAndTheLengthIsClampedOnCreation() {
        let s = [VideoScene(prompt: "x", seconds: 1), VideoScene(prompt: "y", seconds: 500, clipMediaId: 9)]
        #expect(s.map(\.seconds) == [VideoScene.minSeconds, VideoScene.maxSeconds])
        #expect(SceneStudio.decode(SceneStudio.encode(s)) == s)
        #expect(SceneStudio.decode("garbage").isEmpty && SceneStudio.decode(nil).isEmpty)
        #expect(SceneStudio.missingClips(s).map(\.prompt) == ["x"])
    }

    @Test func thePlanningPromptAsksForJsonAndTheSystemPromptForSelfContainedShots() {
        let p = SceneStudio.prompt(brief: "Cosy coffee", totalSeconds: 20, aspect: "9:16")
        #expect(p.contains("Cosy coffee") && p.contains("20 seconds") && p.contains("9:16") && p.contains("JSON only"))
        #expect(SceneStudio.system.contains("on its own"))
    }
}

/// A video provider that returns real, small MP4 clips and counts what it was asked.
private final class ClipClient: AiClient, @unchecked Sendable {
    private let lock = NSLock()
    private var prompts: [String] = []
    var plan = #"{"scenes":[{"prompt":"Latte pour, close up","seconds":2},{"prompt":"Cafe door opens","seconds":2}]}"#
    var clip: Data
    var failVideo = false
    var looks = 0
    var textDown = false
    var plannerCalls = 0
    var systems: [String] = []
    var userTexts: [String] = []
    var referenceIds: [[String]] = []
    init(clip: Data) { self.clip = clip }
    var asked: [String] { lock.withLock { prompts } }

    func listModels() async throws -> [DiscoveredModel] { [] }
    func complete(_ request: CompletionRequest) async throws -> Completion {
        // A request with a picture is the product being described.
        if request.messages.contains(where: { !$0.images.isEmpty }) {
            lock.withLock { looks += 1 }
            return Completion(text: "A slim fitness band, 2 cm wide. It is not a square smartwatch.", usage: Usage(inputTokens: 5, outputTokens: 5, exact: true))
        }
        lock.withLock { systems.append(request.system); userTexts.append(request.messages.map(\.text).joined(separator: "\n")); plannerCalls += 1 }
        if textDown { throw AiException(.server, "Claude is down") }
        return Completion(text: plan, usage: Usage(inputTokens: 5, outputTokens: 5, exact: true))
    }
    func startVideo(_ request: VideoRequest) async throws -> String {
        if failVideo { throw AiException(.server, "provider is down") }
        lock.withLock { prompts.append(request.prompt); referenceIds.append(request.references.map(\.id)) }
        return "job-\(request.prompt.count)"
    }
    func pollVideo(_ jobId: String) async throws -> VideoJobState { .finished(bytes: clip, mimeType: "video/mp4") }
}

@Suite(.serialized) struct SceneStudioPipelineTests {
    private struct Env {
        let rig: Rig, media: LocalMediaRepository, videos: SqlVideoRepository, pipeline: VideoPipeline, client: ClipClient, settings: SqlSettingsRepository

        init(failVideo: Bool = false, studio: KlingStudioConfig? = nil) async throws {
            rig = try Rig()
            media = try LocalMediaRepository(rig.db, root: try tempDirectory().appendingPathComponent("media"))
            videos = SqlVideoRepository(rig.db); settings = SqlSettingsRepository(rig.db)
            // One real one-second clip, made with the app's own renderer, stands in for what a provider returns.
            let dir = try tempDirectory()
            let size = CGSize(width: 160, height: 90)
            let photo = dir.appendingPathComponent("p.jpg")
            try UIGraphicsImageRenderer(size: size).image { ctx in UIColor.orange.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.8)!.write(to: photo)
            let spec = RenderSpec(photos: [photo.path], width: 160, height: 90, frameRate: 12, durationSeconds: 1, transition: .none, caption: "", voiceoverPath: nil, musicPath: nil)
            let clipPath = try await AVFoundationVideoRenderer().render(spec, onProgress: { _ in })
            client = ClipClient(clip: try Data(contentsOf: URL(fileURLWithPath: clipPath))); client.failVideo = failVideo

            let pid = try await rig.providers.saveProvider(AIProvider(type: .kling, name: "Vid", baseUrl: "https://vid.example"))
            try await rig.credentials.put(CredentialAlias.provider(pid), "k")
            var m = AIModel(providerId: pid, modelId: "veo-test"); m.supportsVideo = true; m.supportsVision = true; m.pricePerVideoSecond = 0.1
            _ = try await rig.providers.saveModel(m)
            rig.factory.set(client, for: pid)
            let engine = AgentEngine(gateway: rig.gateway, agents: rig.agents, brand: SqlBrandRepository(rig.db), settings: settings, activity: rig.activity)
            // No Kling Elements here: the test provider has no Element API, so references go as refer_image.
            var config = studio ?? KlingStudioConfig()
            if studio == nil { config.useElements = false }
            pipeline = VideoPipeline(engine: engine, gateway: rig.gateway, videos: videos, media: media, renderer: AVFoundationVideoRenderer(), settings: settings,
                                     activity: rig.activity, studio: config, loadForAnalysis: { _ in ImageInput(mimeType: "image/jpeg", bytes: Data()) }, pollMillis: 1)
        }

        func project() async throws -> Int64 {
            var p = VideoProject(title: "Promo", mode: .fullAi, createdAt: 1, updatedAt: 1)
            p.objective = "Cosy autumn coffee"; p.script = "A latte, a door, a smile"; p.durationSeconds = 6; p.shortSidePx = 144; p.status = .approved
            return try await videos.save(p)
        }
    }

    @Test func theVideoAgentSplitsTheScriptIntoScenesThatAreSaved() async throws {
        let env = try await Env()
        let id = try await env.project()
        let scenes = try await env.pipeline.planScenes(id)
        #expect(scenes.map(\.prompt) == ["Latte pour, close up", "Cafe door opens"])
        #expect(try await env.pipeline.scenes(id) == scenes)
    }

    @Test func anUnreadablePlanKeepsTheScenesTheOwnerAlreadyHas() async throws {
        let env = try await Env()
        let id = try await env.project()
        let mine = [VideoScene(prompt: "My own shot", seconds: 4)]
        try await env.pipeline.saveScenes(id, mine)
        env.client.plan = "no json here"
        await #expect(throws: (any Error).self) { try await env.pipeline.planScenes(id) }
        #expect(try await env.pipeline.scenes(id) == mine)
    }

    @Test func eachSceneIsGeneratedOnItsOwnAndLinkedToItsClip() async throws {
        let env = try await Env()
        let id = try await env.project()
        let scenes = try await env.pipeline.planScenes(id)
        try await env.pipeline.generateScene(id, sceneId: scenes[0].id)
        let after = try await env.pipeline.scenes(id)
        let clipId = try #require(after[0].clipMediaId)
        #expect(after[1].clipMediaId == nil)                                       // the other scene was not touched or generated
        let file = try #require(try await env.media.byId(clipId))
        #expect(file.kind == .video && file.source == .sceneClip)                  // a part of a video, kept out of the Media Library list
        #expect(env.client.asked.count == 1)
        let sent = try #require(env.client.asked.first)
        #expect(sent.hasPrefix("the scene. Latte pour, close up.") && sent.contains("Avoid: deformed product"))   // the scene through the template
    }

    @Test func claudeWritesTheShotListEvenForAClearIdea() async throws {
        let env = try await Env()
        var p = VideoProject(title: "Direct", mode: .fullAi, createdAt: 1, updatedAt: 1)
        p.objective = String(repeating: "A slim fitness band on a wrist in a bright gym, close-up, slow camera move. ", count: 2); p.durationSeconds = 12; p.shortSidePx = 144; p.status = .approved
        let id = try await env.videos.save(p)
        #expect(try await env.pipeline.clarify(id).isEmpty)                                        // clear enough: no questions
        try await env.pipeline.generateVideo(id)
        #expect(env.client.plannerCalls == 1)                                                     // the shot list was written
        #expect(env.client.asked.count == 2 && env.client.asked[0].contains("Latte pour, close up"))
    }

    @Test func whenClaudeIsDownNothingGoesToKlingUnlessTheRawIdeaIsAllowed() async throws {
        #expect(SceneStudio.PromptPolicy.needsClaude(idea: "coffee", useClaude: false))
        #expect(SceneStudio.PromptPolicy.needsClaude(idea: String(repeating: "x", count: 200), useClaude: true))
        #expect(!SceneStudio.PromptPolicy.needsClaude(idea: String(repeating: "x", count: 200), useClaude: false))
        let env = try await Env()
        env.client.textDown = true
        let id = try await env.project()
        await #expect(throws: AiException.self) { try await env.pipeline.generateVideo(id) }
        #expect(env.client.asked.isEmpty)                                                          // no raw idea was sent

        var allowed = KlingStudioConfig(); allowed.useElements = false; allowed.allowRawIdeaFallback = true
        let open = try await Env(studio: allowed)
        open.client.textDown = true
        let other = try await open.project()
        try await open.pipeline.generateVideo(other)
        #expect(!open.client.asked.isEmpty && open.client.asked.allSatisfy { $0.contains("Cosy autumn coffee") })
    }

    /// A warehouse product with `photos` real photos, chosen for the video by its ID.
    private func product(_ env: Env, project id: Int64, photos: Int) async throws -> Product {
        var product = Product(name: "Band 11", details: "Slim fitness band")
        for i in 0..<photos {
            let photo = try await env.media.store(bytes: Data([1, 2, UInt8(i)]), kind: .image, mimeType: "image/jpeg", name: "band\(i).jpg", source: .uploaded)
            product.addPhoto(photo.id)
        }
        try await env.settings.set(AutopilotKeys.products, VideoTimeline.encode([product]))
        try await env.settings.set(SettingKeys.videoProductId(id), product.id.uuidString)
        return product
    }

    @Test func theProductTravelsByItsIdAndItsPhotosAreItsReferenceInEveryScene() async throws {
        let env = try await Env()
        let id = try await env.project()
        let product = try await product(env, project: id, photos: 2)
        let scenes = try await env.pipeline.planScenes(id)
        #expect(env.client.userTexts.last?.contains("A slim fitness band, 2 cm wide.") == true)  // the director knows the real shape
        #expect(env.client.userTexts.last?.contains(product.id.uuidString) == true)              // and the product's ID
        try await env.pipeline.generateScene(id, sceneId: scenes[0].id)
        try await env.pipeline.generateScene(id, sceneId: scenes[1].id)
        #expect(env.client.asked.allSatisfy { $0.contains("It is not a square smartwatch.") && $0.contains("@product") })
        #expect(env.client.referenceIds == [["product", "view2"], ["product", "view2"]])         // both real photos, in every scene
        #expect(env.client.looks == 1)                                                             // described once, then reused
        let log = await env.pipeline.renderLog(id)
        #expect(log.entries.count == 2 && log.entries.allSatisfy { $0.productId == product.id.uuidString && $0.references.count == 2 })
    }

    @Test func aWrongOrMissingProductStopsBeforeKlingIsPaid() async throws {
        let env = try await Env()
        let id = try await env.project()
        let scenes = try await env.pipeline.planScenes(id)
        // One photo only: too few.
        _ = try await product(env, project: id, photos: 1)
        await #expect(throws: AiException.self) { try await env.pipeline.planScenes(id) }
        await #expect(throws: AiException.self) { try await env.pipeline.generateScene(id, sceneId: scenes[0].id) }
        // A photo that belongs to no warehouse product.
        try await env.settings.set(SettingKeys.videoProductId(id), "")
        let stray = try await env.media.store(bytes: Data([9, 9]), kind: .image, mimeType: "image/jpeg", name: "x.jpg", source: .uploaded)
        try await env.settings.set(SettingKeys.videoProductMedia(id), String(stray.id))
        await #expect(throws: AiException.self) { try await env.pipeline.generateScene(id, sceneId: scenes[0].id) }
        // An ID that is not in the warehouse.
        try await env.settings.set(SettingKeys.videoProductId(id), UUID().uuidString)
        await #expect(throws: AiException.self) { try await env.pipeline.generateScene(id, sceneId: scenes[0].id) }
        #expect(env.client.asked.isEmpty)
    }

    @Test func aFailedSceneRecordsWhyAndCanBeRetried() async throws {
        let env = try await Env(failVideo: true)
        let id = try await env.project()
        let scenes = try await env.pipeline.planScenes(id)
        await #expect(throws: AiException.self) { try await env.pipeline.generateScene(id, sceneId: scenes[0].id) }
        let failed = try await env.pipeline.scenes(id)
        #expect(failed[0].failure == "provider is down" && failed[0].clipMediaId == nil)
        env.client.failVideo = false
        try await env.pipeline.generateScene(id, sceneId: scenes[0].id)
        let ok = try await env.pipeline.scenes(id)
        #expect(ok[0].failure == nil && ok[0].clipMediaId != nil)
    }

    @Test func theFinalVideoNeedsEveryClipAndThenJoinsThemInOrder() async throws {
        let env = try await Env()
        let id = try await env.project()
        let scenes = try await env.pipeline.planScenes(id)
        try await env.pipeline.generateScene(id, sceneId: scenes[0].id)
        await #expect(throws: (any Error).self) { try await env.pipeline.assembleScenes(id) }          // the second scene has no clip yet
        #expect(try await env.videos.byId(id)?.outputMediaId == nil)

        try await env.pipeline.generateScene(id, sceneId: scenes[1].id)
        let progress = ProgressLog()
        try await env.pipeline.assembleScenes(id, onProgress: { progress.add($0) })
        let project = try #require(try await env.videos.byId(id))
        #expect(project.status == .ready)
        let outputId = try #require(project.outputMediaId)
        let output = try #require(try await env.media.byId(outputId))
        let asset = AVURLAsset(url: URL(fileURLWithPath: env.media.absolutePath(output)))
        #expect(abs(try await asset.load(.duration).seconds - 2) <= 0.6)                               // two one-second clips
        let size = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize)
        #expect(Int(size.width) == 144 && Int(size.height) == 256)                                     // the 16:9 clips fill a 9:16 frame
        #expect(progress.values.last == 100 && progress.values == progress.values.sorted())
    }

    @Test func aMissingClipFileIsReportedInsteadOfProducingABrokenVideo() async throws {
        let env = try await Env()
        let id = try await env.project()
        try await env.pipeline.saveScenes(id, [VideoScene(prompt: "x", seconds: 2, clipMediaId: 9_999)])
        await #expect(throws: AiException.self) { try await env.pipeline.assembleScenes(id) }
        #expect(try await env.videos.byId(id)?.status == .failed)
    }
}

@Suite(.serialized) struct ClipAssemblyRendererTests {
    private func clip(_ color: UIColor, size: CGSize = CGSize(width: 160, height: 90), seconds: Int = 1) async throws -> String {
        let dir = try tempDirectory()
        let photo = dir.appendingPathComponent("p.jpg")
        try UIGraphicsImageRenderer(size: size).image { ctx in color.setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.9)!.write(to: photo)
        return try await AVFoundationVideoRenderer().render(RenderSpec(photos: [photo.path], width: Int(size.width), height: Int(size.height), frameRate: 12, durationSeconds: seconds, transition: .none, caption: "", voiceoverPath: nil, musicPath: nil), onProgress: { _ in })
    }

    private func centreColour(_ path: String, at seconds: Double) async throws -> (r: Int, g: Int, b: Int) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image.cropping(to: CGRect(x: image.width / 4, y: image.height / 3, width: image.width / 2, height: image.height / 3))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    @Test func clipsAreJoinedInOrderAtTheRequestedSize() async throws {
        let a = try await clip(.red), b = try await clip(.green)
        let path = try await AVFoundationVideoRenderer().assemble(ClipSpec(clips: [a, b], width: 144, height: 256, caption: "", overlays: [], voiceoverPath: nil, musicPath: nil), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        #expect(abs(try await asset.load(.duration).seconds - 2) <= 0.5)
        let size = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize)
        #expect(Int(size.width) == 144 && Int(size.height) == 256)
        let first = try await centreColour(path, at: 0.4), second = try await centreColour(path, at: 1.5)
        #expect(first.r > first.g && second.g > second.r)                                       // red first, then green
    }

    @Test func aVoiceoverIsMixedAndAnOverlayAppearsOnlyInItsWindow() async throws {
        let a = try await clip(.blue), b = try await clip(.blue)
        // One second of a quiet tone as the voiceover.
        let rate = 8000, samples = rate
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        data.append("RIFF".data(using: .ascii)!); put(UInt32(36 + samples * 2)); data.append("WAVEfmt ".data(using: .ascii)!)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append("data".data(using: .ascii)!); put(UInt32(samples * 2))
        for i in 0..<samples { put(Int16(6000 * sin(Double(i) * 2 * .pi * 440 / Double(rate)))) }
        let voice = try tempDirectory().appendingPathComponent("v.wav"); try data.write(to: voice)

        let overlay = TextOverlay(text: "SALE SALE", start: 1, end: 2, position: .center)
        let withText = try await AVFoundationVideoRenderer().assemble(ClipSpec(clips: [a, b], width: 144, height: 256, caption: "", overlays: [overlay], voiceoverPath: voice.path, musicPath: nil), onProgress: { _ in })
        let without = try await AVFoundationVideoRenderer().assemble(ClipSpec(clips: [a, b], width: 144, height: 256, caption: "", overlays: [], voiceoverPath: nil, musicPath: nil), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: withText); try? FileManager.default.removeItem(atPath: without) }
        #expect(try await AVURLAsset(url: URL(fileURLWithPath: withText)).loadTracks(withMediaType: .audio).count >= 1)
        let inside = try await centreColour(withText, at: 1.5), plain = try await centreColour(without, at: 1.5)
        #expect(inside != plain)                                                                // the box darkens the middle during the window
        #expect(try await centreColour(withText, at: 0.3) == (try await centreColour(without, at: 0.3)))   // and not before it
    }

    @Test func aClipLongerThanItsSceneIsCutSoTheVideoKeepsTheAskedLength() async throws {
        // The provider made 3-second clips for 1-second scenes.
        let a = try await clip(.red, seconds: 3), b = try await clip(.green, seconds: 3)
        var spec = ClipSpec(clips: [a, b], width: 144, height: 256, caption: "", overlays: [], voiceoverPath: nil, musicPath: nil)
        spec.clipSeconds = [1, 1]
        let path = try await AVFoundationVideoRenderer().assemble(spec, onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(abs(try await AVURLAsset(url: URL(fileURLWithPath: path)).load(.duration).seconds - 2) <= 0.2)
        let second = try await centreColour(path, at: 1.5)
        #expect(second.g > second.r)                                                            // green starts right after the cut
    }

    @Test func theVoiceIsFittedToTheVideoWithinNaturalLimits() {
        let fit = AVFoundationVideoRenderer.fittedVoiceSeconds
        #expect(abs(fit(22, 25) - 24.6) < 0.01)                                                 // a little short: slowed to end just before the picture
        #expect(abs(fit(28, 25) - 24.6) < 0.01)                                                 // a little long: sped up instead of cut mid-word
        #expect(abs(fit(10, 25) - 12) < 0.01)                                                   // far too short: slowed no more than 1.2×
        #expect(abs(fit(50, 25) - 50 / 1.3) < 0.01)                                             // far too long: sped up no more than 1.3×, the rest is cut
    }

    @Test func aRotatedPortraitClipFillsTheFrameWithoutStretching() {
        let t = AVFoundationVideoRenderer.fillTransform(natural: CGSize(width: 1920, height: 1080), preferred: CGAffineTransform(rotationAngle: .pi / 2).concatenating(CGAffineTransform(translationX: 1080, y: 0)), target: CGSize(width: 144, height: 256))
        let box = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(t)
        #expect(abs(box.width - 144) < 1 && abs(box.height - 256) < 1 || (box.width >= 144 - 1 && box.height >= 256 - 1))
        #expect(abs(box.midX - 72) < 1 && abs(box.midY - 128) < 1)                              // centred
    }

    @Test func noClipsOrAnUnreadableClipFailsInsteadOfWritingAFile() async throws {
        await #expect(throws: (any Error).self) { try await AVFoundationVideoRenderer().assemble(ClipSpec(clips: [], width: 144, height: 256, caption: "", overlays: [], voiceoverPath: nil, musicPath: nil), onProgress: { _ in }) }
        let junk = try tempDirectory().appendingPathComponent("x.mp4"); try Data("not a video".utf8).write(to: junk)
        await #expect(throws: (any Error).self) { try await AVFoundationVideoRenderer().assemble(ClipSpec(clips: [junk.path], width: 144, height: 256, caption: "", overlays: [], voiceoverPath: nil, musicPath: nil), onProgress: { _ in }) }
    }
}
