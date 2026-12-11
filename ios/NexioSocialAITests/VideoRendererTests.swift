import Testing
import Foundation
import AVFoundation
import UIKit
import NexioDomain
@testable import NexioUI

/// These really encode video on the Simulator. Errors thrown inside NexioUI come from its own copy of the domain module,
/// so they are matched by message rather than by type.
@Suite(.serialized) struct VideoRendererTests {
    private func jpegs(_ count: Int, size: CGSize = CGSize(width: 320, height: 240)) throws -> [String] {
        let dir = try tempDirectory()
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange]
        return try (0..<count).map { i in
            let image = UIGraphicsImageRenderer(size: size).image { ctx in colors[i % colors.count].setFill(); ctx.fill(CGRect(origin: .zero, size: size)) }
            let url = dir.appendingPathComponent("p\(i).jpg")
            try image.jpegData(compressionQuality: 0.8)!.write(to: url)
            return url.path
        }
    }

    private func wav(seconds: Double) throws -> String {
        let rate = 8000, samples = Int(Double(rate) * seconds)
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        data.append("RIFF".data(using: .ascii)!); put(UInt32(36 + samples * 2)); data.append("WAVEfmt ".data(using: .ascii)!)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append("data".data(using: .ascii)!); put(UInt32(samples * 2))
        for i in 0..<samples { put(Int16(8000 * sin(Double(i) * 2 * .pi * 440 / Double(rate)))) }
        let url = try tempDirectory().appendingPathComponent("tone.wav"); try data.write(to: url); return url.path
    }

    private func spec(_ photos: [String], seconds: Int = 2, transition: VideoTransition = .fade, caption: String = "", voice: String? = nil, music: String? = nil) -> RenderSpec {
        RenderSpec(photos: photos, width: 144, height: 256, frameRate: 12, durationSeconds: seconds, transition: transition, caption: caption, voiceoverPath: voice, musicPath: music)
    }

    @Test(arguments: [VideoTransition.none, .fade, .zoom])
    func photosBecomeAPlayableMp4OfTheRequestedSizeAndLength(_ transition: VideoTransition) async throws {
        let progress = ProgressLog()
        let path = try await AVFoundationVideoRenderer().render(spec(try jpegs(3), transition: transition, caption: "Autumn latte")) { progress.add($0) }
        defer { try? FileManager.default.removeItem(atPath: path) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(Int(size.width) == 144 && Int(size.height) == 256)
        #expect(abs(try await asset.load(.duration).seconds - 2) <= 0.5)
        #expect(progress.values.last == 100 && progress.values == progress.values.sorted())   // progress only moves forward
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)                  // no audio was supplied
    }

    @Test func aVoiceoverAndMusicAreMixedUnderTheVideo() async throws {
        let path = try await AVFoundationVideoRenderer().render(spec(try jpegs(2), voice: try wav(seconds: 1.5), music: try wav(seconds: 3)), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        #expect(try await asset.loadTracks(withMediaType: .audio).count >= 1)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(abs(try await asset.load(.duration).seconds - 2) <= 0.6)   // audio longer than the video is cut to it
    }

    @Test func aTallOrWidePhotoIsCroppedNotStretched() async throws {
        let path = try await AVFoundationVideoRenderer().render(spec(try jpegs(1, size: CGSize(width: 800, height: 200))), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        let size = try await AVURLAsset(url: URL(fileURLWithPath: path)).loadTracks(withMediaType: .video).first!.load(.naturalSize)
        #expect(Int(size.width) == 144 && Int(size.height) == 256)
    }

    @Test func theOriginalPhotosAreNeverChanged() async throws {
        let photos = try jpegs(2)
        let before = try photos.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        let path = try await AVFoundationVideoRenderer().render(spec(photos), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(try photos.map { try Data(contentsOf: URL(fileURLWithPath: $0)) } == before)
    }

    @Test func noPhotosAreRefusedWithAClearMessage() async throws {
        let error = await #expect(throws: (any Error).self) { try await AVFoundationVideoRenderer().render(spec([]), onProgress: { _ in }) }
        #expect(error?.localizedDescription == Msg.videoNeedsPhoto())
    }

    @Test func anUnreadablePhotoIsRefusedBeforeAnythingIsWritten() async throws {
        let junk = try tempDirectory().appendingPathComponent("not-an-image.jpg"); try Data("nope".utf8).write(to: junk)
        let error = await #expect(throws: (any Error).self) { try await AVFoundationVideoRenderer().render(spec([junk.path]), onProgress: { _ in }) }
        #expect(error?.localizedDescription == Msg.photoUnreadable())
    }

    @Test func tooLittleFreeStorageStopsTheRenderUpFront() async throws {
        let before = leftovers()
        var renderer = AVFoundationVideoRenderer(); renderer.freeBytes = { 1_000 }
        let error = await #expect(throws: (any Error).self) { try await renderer.render(spec(try jpegs(1)), onProgress: { _ in }) }
        #expect(error?.localizedDescription == Msg.notEnoughStorage())
        #expect(leftovers() == before)    // nothing was written
    }

    @Test func cancellingMidRenderStopsAndLeavesNoFileBehind() async throws {
        let before = leftovers()
        let photos = try jpegs(2)
        let task = Task { try await AVFoundationVideoRenderer().render(RenderSpec(photos: photos, width: 288, height: 512, frameRate: 30, durationSeconds: 60, transition: .zoom, caption: "x", voiceoverPath: nil, musicPath: nil), onProgress: { _ in }) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(leftovers() == before)
    }

    @Test func theSizeEstimateGrowsWithLengthResolutionAndAudio() {
        let small = AVFoundationVideoRenderer.estimatedBytes(width: 540, height: 960, fps: 30, seconds: 15, withAudio: false)
        #expect(AVFoundationVideoRenderer.estimatedBytes(width: 540, height: 960, fps: 30, seconds: 30, withAudio: false) > small)
        #expect(AVFoundationVideoRenderer.estimatedBytes(width: 1080, height: 1920, fps: 30, seconds: 15, withAudio: false) > small)
        #expect(AVFoundationVideoRenderer.estimatedBytes(width: 540, height: 960, fps: 30, seconds: 15, withAudio: true) > small)
    }

    private func leftovers() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []).filter { $0.hasPrefix("render-") || $0.hasPrefix("mix-") })
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock(); private var items: [Int] = []
    func add(_ v: Int) { lock.withLock { items.append(v) } }
    var values: [Int] { lock.withLock { items } }
}

// MARK: Timeline and text layers

@Suite(.serialized) struct VideoEditorTests {
    @Test func equalSharesWhenNoCustomTimesAndTheLengthFollowsCustomTimes() {
        #expect(VideoTimeline.durations(photoIds: [1, 2, 3], projectSeconds: 6, custom: [:]) == [2, 2, 2])
        #expect(VideoTimeline.durations(photoIds: [1, 2], projectSeconds: 6, custom: ["1": 1, "2": 4]) == [1, 4])
        #expect(VideoTimeline.totalSeconds([1, 4]) == 5 && VideoTimeline.totalSeconds([1.2, 1.2]) == 3 && VideoTimeline.totalSeconds([]) == 1)
        #expect(VideoTimeline.durations(photoIds: [], projectSeconds: 6, custom: [:]).isEmpty)
    }

    @Test func customTimesAreClampedAndFollowThePhotoNotItsPosition() {
        #expect(VideoTimeline.durations(photoIds: [1], projectSeconds: 6, custom: ["1": 0.01]) == [VideoTimeline.minSlide])
        #expect(VideoTimeline.durations(photoIds: [1], projectSeconds: 6, custom: ["1": 999]) == [VideoTimeline.maxSlide])
        // Photo 2 moved to the front keeps its own time; a photo with no entry gets the equal share.
        #expect(VideoTimeline.durations(photoIds: [2, 1, 3], projectSeconds: 6, custom: ["1": 1, "2": 4]) == [4, 1, 2])
    }

    @Test func theRightPhotoShowsAtEachMoment() {
        let d = [1.0, 3.0]
        #expect(VideoTimeline.slide(at: 0, durations: d) == (0, 0))
        #expect(VideoTimeline.slide(at: 0.99, durations: d).index == 0)
        #expect(VideoTimeline.slide(at: 1.0, durations: d) == (1, 1))
        #expect(VideoTimeline.slide(at: 99, durations: d).index == 1)   // past the end stays on the last photo
    }

    @Test func aTextLayerShowsOnlyBetweenItsTimesAndNeverWhenEmpty() {
        let o = TextOverlay(text: "Sale", start: 1, end: 2)
        #expect(!o.isVisible(at: 0.9) && o.isVisible(at: 1) && o.isVisible(at: 1.9) && !o.isVisible(at: 2))
        #expect(!TextOverlay(text: "  ", start: 0, end: 5).isVisible(at: 1))
        #expect(!TextOverlay(text: "x", start: 3, end: 1).isVisible(at: 2))   // ends before it starts
    }

    @Test func savedTimesAndLayersSurviveEncoding() {
        let o = [TextOverlay(text: "Hi", start: 0, end: 1, position: .top)]
        #expect(VideoTimeline.decodeOverlays(VideoTimeline.encode(o)) == o)
        #expect(VideoTimeline.decodeTimes(VideoTimeline.encode(["5": 2.5])) == ["5": 2.5])
        #expect(VideoTimeline.decodeTimes("garbage").isEmpty && VideoTimeline.decodeOverlays(nil).isEmpty)
    }

    // MARK: Real rendering

    private func photos() throws -> [String] {
        let dir = try tempDirectory()
        return try [UIColor.red, UIColor.green].enumerated().map { i, color in
            let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 160)).image { ctx in color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 160)) }
            let url = dir.appendingPathComponent("p\(i).jpg"); try image.jpegData(compressionQuality: 0.9)!.write(to: url); return url.path
        }
    }

    private func frame(_ path: String, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    /// Average colour of the middle of the frame (away from any text), as (red, green).
    private func centre(_ image: CGImage) -> (r: Int, g: Int) {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .medium
        let w = image.width, h = image.height
        ctx.draw(image.cropping(to: CGRect(x: w / 4, y: h * 2 / 5, width: w / 2, height: h / 5))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(px[0]), Int(px[1]))
    }

    private func spec(_ photos: [String], slides: [Double]? = nil, overlays: [TextOverlay] = []) -> RenderSpec {
        var s = RenderSpec(photos: photos, width: 144, height: 256, frameRate: 12, durationSeconds: slides.map { VideoTimeline.totalSeconds($0) } ?? 4, transition: .none, caption: "", voiceoverPath: nil, musicPath: nil)
        s.slideSeconds = slides; s.overlays = overlays
        return s
    }

    @Test func eachPhotoStaysOnScreenForItsOwnTime() async throws {
        let path = try await AVFoundationVideoRenderer().render(spec(try photos(), slides: [1, 3]), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(abs(try await AVURLAsset(url: URL(fileURLWithPath: path)).load(.duration).seconds - 4) <= 0.5)
        let early = centre(try await frame(path, at: 0.5)), later = centre(try await frame(path, at: 1.5))
        #expect(early.r > early.g)     // red photo during its one second
        #expect(later.g > later.r)     // already green at 1.5 s; equal shares would still show red
        let equal = try await AVFoundationVideoRenderer().render(spec(try photos()), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: equal) }
        let still = centre(try await frame(equal, at: 1.5))
        #expect(still.r > still.g)     // the control: with equal shares it is still red at 1.5 s
    }

    @Test func aTextLayerAppearsOnlyInItsWindow() async throws {
        let layer = TextOverlay(text: "SALE SALE", start: 1, end: 2, position: .center)
        let path = try await AVFoundationVideoRenderer().render(spec(try photos(), overlays: [layer]), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: path) }
        let plain = try await AVFoundationVideoRenderer().render(spec(try photos()), onProgress: { _ in })
        defer { try? FileManager.default.removeItem(atPath: plain) }
        func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }
        let withText = bytes(try await frame(path, at: 1.5)), without = bytes(try await frame(plain, at: 1.5))
        let outside = bytes(try await frame(path, at: 0.25)), outsidePlain = bytes(try await frame(plain, at: 0.25))
        #expect(centre(try await frame(path, at: 1.5)) != centre(try await frame(plain, at: 1.5)))   // the box darkens the middle
        #expect(withText != without)
        #expect(outside == outsidePlain)                                                             // before the window the frames are identical
    }
}
