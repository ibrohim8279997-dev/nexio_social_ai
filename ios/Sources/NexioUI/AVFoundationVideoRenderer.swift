import Foundation
import AVFoundation
import UIKit
import ImageIO
import NexioDomain

/// Assembles photos into an MP4 on this phone. It cuts, fades or slowly zooms between the photos, burns in the caption,
/// and lays a voiceover and music under it. It does not generate footage: realistic motion needs an external AI video service.
/// The photos are only read, never changed.
/// AVAssetExportSession is documented as safe to start, cancel and read from several threads; this carries it across them.
private final class ExportBox: @unchecked Sendable { let session: AVAssetExportSession; init(_ s: AVAssetExportSession) { session = s } }

struct AVFoundationVideoRenderer: VideoRenderer {
    /// Bytes free for the app's own files; injected so the low-storage path can be tested.
    var freeBytes: @Sendable () -> Int64 = {
        let values = try? URL(fileURLWithPath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }

    static func bitrate(width: Int, height: Int, fps: Int, bitsPerPixel: Double = 0.07) -> Int { max(400_000, Int(Double(width * height * fps) * bitsPerPixel)) }

    /// A rough size for the export screen: video bitrate plus 128 kbit/s of audio.
    static func estimatedBytes(width: Int, height: Int, fps: Int, seconds: Int, withAudio: Bool) -> Int64 {
        Int64(Double(bitrate(width: width, height: height, fps: fps) + (withAudio ? 128_000 : 0)) / 8 * Double(max(seconds, 1)))
    }

    func render(_ spec: RenderSpec, onProgress: @escaping @Sendable (Int) -> Void) async throws -> String {
        guard !spec.photos.isEmpty else { throw AiException(.invalidRequest, Msg.videoNeedsPhoto()) }
        let width = spec.width + spec.width % 2, height = spec.height + spec.height % 2
        let fps = min(max(spec.frameRate, 12), 60), seconds = max(spec.durationSeconds, 1)
        let hasAudio = spec.voiceoverPath != nil || spec.musicPath != nil

        // Refuse early, before any file is written, if the phone clearly cannot hold the result (twice the estimate: video + the mixed copy).
        let needed = Self.estimatedBytes(width: width, height: height, fps: fps, seconds: seconds, withAudio: hasAudio) * 2
        if freeBytes() < needed { throw AiException(.invalidRequest, Msg.notEnoughStorage()) }

        let images = try spec.photos.map { path -> UIImage in
            guard let image = Self.load(path, maxSide: CGFloat(max(width, height)) * 1.5) else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
            return image
        }

        let silent = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("render-\(UUID().uuidString).mp4")
        let final = hasAudio ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mix-\(UUID().uuidString).mp4") : silent
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: silent); try? FileManager.default.removeItem(at: final) } }

        try await writeFrames(images: images, spec: spec, width: width, height: height, fps: fps, seconds: seconds, to: silent, onProgress: onProgress)
        if hasAudio { try await mix(silent: silent, into: final, spec: spec, seconds: seconds) ; try? FileManager.default.removeItem(at: silent) }
        try await validate(final, width: width, height: height, seconds: seconds)
        keep = true
        onProgress(100)
        return final.path
    }

    // MARK: Frames

    private func writeFrames(images: [UIImage], spec: RenderSpec, width: Int, height: Int, fps: Int, seconds: Int, to url: URL,
                             onProgress: @escaping @Sendable (Int) -> Void) async throws {
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch { throw AiException(.server, Msg.videoExportFailed(error.localizedDescription)) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Self.bitrate(width: width, height: height, fps: fps), AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                              AVVideoExpectedSourceFrameRateKey: fps],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(input) else { throw AiException(.server, Msg.videoExportFailed("input")) }
        writer.add(input)
        guard writer.startWriting() else { throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? "start")) }
        writer.startSession(atSourceTime: .zero)

        let total = fps * seconds
        // Each photo has its own time; with no custom times they are equal shares of the length.
        let durations = (spec.slideSeconds?.count == images.count ? spec.slideSeconds : nil) ?? Array(repeating: Double(seconds) / Double(images.count), count: images.count)
        for frame in 0..<total {
            if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { throw AiException(.server, Msg.videoExportFailed("pool")) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw AiException(.server, Msg.videoExportFailed("buffer")) }
            let t = Double(frame) / Double(fps)
            let (index, startedAt) = VideoTimeline.slide(at: t, durations: durations)
            let perSlide = durations[index]
            let local = min(max((t - startedAt) / perSlide, 0), 1)
            Self.draw(into: buffer, width: width, height: height, images: images, index: index, local: local, secondsLeftInSlide: startedAt + perSlide - t,
                      fade: min(0.5, perSlide * 0.25), transition: spec.transition, caption: spec.caption,
                      overlays: spec.overlays.filter { $0.isVisible(at: t) })
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
                writer.cancelWriting(); throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? "append"))
            }
            if frame % max(fps / 2, 1) == 0 { onProgress(Int(Double(frame) / Double(total) * 90)); await Task.yield() }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? "finish")) }
    }

    private static func draw(into buffer: CVPixelBuffer, width: Int, height: Int, images: [UIImage], index: Int, local: Double,
                             secondsLeftInSlide: Double, fade: Double, transition: VideoTransition, caption: String, overlays: [TextOverlay]) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        // UIKit drawing expects a top-left origin.
        ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        let size = CGSize(width: width, height: height)
        UIColor.black.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
        let zoom = transition == .zoom ? 1 + 0.08 * local : 1
        fill(images[index], in: size, zoom: zoom, alpha: 1)
        if transition == .fade, index + 1 < images.count, secondsLeftInSlide < fade {
            fill(images[index + 1], in: size, zoom: 1, alpha: 1 - secondsLeftInSlide / fade)
        }
        drawCaption(caption, in: size)
        for overlay in overlays { drawOverlay(overlay, in: size) }
    }

    /// Aspect-fill: the photo covers the frame, cropped at the edges, never stretched.
    private static func fill(_ image: UIImage, in size: CGSize, zoom: Double, alpha: Double) {
        let scale = max(size.width / image.size.width, size.height / image.size.height) * zoom
        let w = image.size.width * scale, h = image.size.height * scale
        image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h), blendMode: .normal, alpha: alpha)
    }

    private static func drawCaption(_ text: String, in size: CGSize) { drawText(text, position: .bottom, in: size) }

    /// The accent colour of titles: the warm yellow of the sample ads.
    private static let accent = UIColor(red: 1.0, green: 0.76, blue: 0.10, alpha: 1)

    private static func color(_ hex: String?) -> UIColor? {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Headlines and subtitles are drawn like a commercial: heavy letters straight on the picture with a soft shadow, no box, one word in the
    /// accent colour. A layer without a look keeps the plain boxed caption.
    private static func drawOverlay(_ o: TextOverlay, in size: CGSize, at time: Double? = nil) {
        guard let look = o.look else { drawText(o.text, position: o.position, in: size); return }
        let trimmed = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        // Text fades in over a quarter of a second while it rises a little, and fades out before it ends.
        var alpha: CGFloat = 1, lift: CGFloat = 0
        if let time {
            let appear = min(max((time - o.start) / 0.25, 0), 1), vanish = min(max((o.end - time) / 0.2, 0), 1)
            alpha = CGFloat(min(appear, vanish)); lift = CGFloat(1 - appear) * size.height * 0.015
        }
        guard alpha > 0.01 else { return }
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setAlpha(alpha)
        if look == .chip { drawChip(o, text: trimmed, in: size, lift: lift); return }

        let headline = look == .headline
        let textColor = color(o.textHex) ?? UIColor.white
        let dark = (textColor.cgColor.components?.first ?? 1) < 0.3
        // A soft dark veil behind light letters keeps them readable on a bright picture.
        if !dark, let veil = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [UIColor.black.withAlphaComponent(0.5).cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
            if headline { ctx.drawLinearGradient(veil, start: .zero, end: CGPoint(x: 0, y: size.height * 0.32), options: []) }
            else { ctx.drawLinearGradient(veil, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: size.height * 0.62), options: []) }
        }
        let text = headline && (o.uppercase ?? true) ? trimmed.uppercased() : trimmed
        let style = NSMutableParagraphStyle()
        style.alignment = headline ? .left : .center
        style.lineBreakMode = .byWordWrapping
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.75)
        shadow.shadowBlurRadius = size.width * (headline ? 0.012 : 0.008)
        shadow.shadowOffset = CGSize(width: 0, height: size.width * 0.004)
        let font = UIFont.systemFont(ofSize: size.width * (headline ? 0.095 : 0.052), weight: headline ? .black : .heavy)
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor, .paragraphStyle: style, .shadow: shadow])
        if dark { attributed.removeAttribute(.shadow, range: NSRange(location: 0, length: attributed.length)) }
        if let word = o.highlight?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty {
            let range = (text as NSString).range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
            // A style without an accent colour (the minimal one) leaves the word as it is.
            let accentColor: UIColor? = (o.accentHex == nil && o.textHex != nil) ? nil : (color(o.accentHex) ?? accent)
            if range.location != NSNotFound, let accentColor { attributed.addAttribute(.foregroundColor, value: accentColor, range: range) }
        }
        let maxWidth = size.width * (headline ? 0.86 : 0.84)
        let bounds = attributed.boundingRect(with: CGSize(width: maxWidth, height: size.height * 0.4), options: [.usesLineFragmentOrigin], context: nil)
        let y: CGFloat = (headline ? size.height * 0.085 : size.height * 0.80 - bounds.height) + lift
        attributed.draw(with: CGRect(x: (size.width - maxWidth) / 2, y: y, width: maxWidth, height: ceil(bounds.height) + 4), options: [.usesLineFragmentOrigin], context: nil)
    }

    /// A rounded label of the infographic look ("4 MICROPHONES"), stacked down the left side; the price label (slot 9) is larger, centred and low.
    private static func drawChip(_ o: TextOverlay, text: String, in size: CGSize, lift: CGFloat) {
        let price = o.slot == 9
        let font = UIFont.systemFont(ofSize: size.width * (price ? 0.06 : 0.034), weight: .heavy)
        let label = NSAttributedString(string: text.uppercased(), attributes: [.font: font, .foregroundColor: color(o.textHex) ?? UIColor.white, .kern: 0.6])
        let measured = label.size()
        let padX = size.width * (price ? 0.05 : 0.03), padY = size.width * (price ? 0.025 : 0.016)
        let w = ceil(measured.width) + padX * 2, h = ceil(measured.height) + padY * 2
        let x = price ? (size.width - w) / 2 : size.width * 0.07
        let y = (price ? size.height * 0.72 : size.height * 0.30 + CGFloat(o.slot ?? 0) * (h + size.width * 0.02)) + lift
        let box = CGRect(x: x, y: y, width: w, height: h)
        (color(o.accentHex) ?? UIColor(red: 0.04, green: 0.12, blue: 0.30, alpha: 1)).withAlphaComponent(price ? 1 : 0.88).setFill()
        UIBezierPath(roundedRect: box, cornerRadius: h / 2).fill()
        if !price {
            UIColor.white.withAlphaComponent(0.7).setStroke()
            let outline = UIBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), cornerRadius: h / 2); outline.lineWidth = 1.5; outline.stroke()
        }
        label.draw(at: CGPoint(x: x + padX, y: y + padY))
    }

    private static func drawText(_ text: String, position: TextOverlay.Position, in size: CGSize) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let style = NSMutableParagraphStyle(); style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size.width * 0.055, weight: .bold), .foregroundColor: UIColor.white, .paragraphStyle: style]
        let maxWidth = size.width * 0.86
        let bounds = (trimmed as NSString).boundingRect(with: CGSize(width: maxWidth, height: size.height * 0.4), options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
        let originY: CGFloat = switch position {
        case .top: size.height * 0.08 + 8
        case .center: (size.height - bounds.height) / 2
        case .bottom: size.height * 0.86 - bounds.height
        }
        let box = CGRect(x: (size.width - maxWidth) / 2, y: originY, width: maxWidth, height: bounds.height).insetBy(dx: -12, dy: -8)
        UIColor.black.withAlphaComponent(0.55).setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 12).fill()
        (trimmed as NSString).draw(with: CGRect(x: box.minX + 12, y: box.minY + 8, width: maxWidth, height: bounds.height), options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)
    }

    private static func load(_ path: String, maxSide: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide]
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: Joining generated clips

    func assemble(_ spec: ClipSpec, onProgress: @escaping @Sendable (Int) -> Void) async throws -> String {
        guard !spec.clips.isEmpty else { throw AiException(.invalidRequest, Msg.videoExportFailed("no clips")) }
        let width = spec.width + spec.width % 2, height = spec.height + spec.height % 2
        let target = CGSize(width: width, height: height)

        // Room for the joined copy, estimated from the clips themselves.
        let clipBytes = spec.clips.reduce(Int64(0)) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0) }
        if freeBytes() < clipBytes * 2 + (32 << 20) { throw AiException(.invalidRequest, Msg.notEnoughStorage()) }

        let composition = AVMutableComposition()
        // With a cross-dissolve the clips alternate between two tracks (A/B) so they can overlap; without one, one track is enough.
        let dissolve = spec.clips.count > 1 ? max(spec.transitionSeconds, 0) : 0
        let lanes = dissolve > 0 ? 2 : 1
        var videoTracks: [AVMutableCompositionTrack] = []
        for _ in 0..<lanes {
            guard let t = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AiException(.server, Msg.videoExportFailed("video track")) }
            videoTracks.append(t)
        }
        // Created only when a clip has sound: an empty audio track can stop the export.
        var clipAudio: [AVMutableCompositionTrack?] = Array(repeating: nil, count: lanes)
        struct Placed { let start: CMTime; let duration: CMTime; let lane: Int; let transform: CGAffineTransform; var end: CMTime { start + duration } }
        var placed: [Placed] = []
        var cursor = CMTime.zero
        var anyClipAudio = false
        var clipFps: Float = 0
        for (i, path) in spec.clips.enumerated() {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw AiException(.invalidRequest, Msg.videoExportFailed("clip without video")) }
            var duration = try await asset.load(.duration)
            // A clip longer than its plan is cut to it, so the video is as long as asked.
            if let planned = spec.clipSeconds, i < planned.count, planned[i] > 0 {
                duration = CMTimeMinimum(duration, CMTime(seconds: planned[i], preferredTimescale: 600))
            }
            if i == 0 { clipFps = (try? await source.load(.nominalFrameRate)) ?? 0 }
            var start = cursor
            if dissolve > 0, let previous = placed.last {
                // The overlap is never longer than a third of either clip.
                let overlap = min(dissolve, duration.seconds / 3, previous.duration.seconds / 3)
                if overlap > 0.02 { start = cursor - CMTime(seconds: overlap, preferredTimescale: 600) }
            }
            let lane = i % lanes
            try videoTracks[lane].insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: start)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                if clipAudio[lane] == nil { clipAudio[lane] = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
                try clipAudio[lane]?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audio, at: start); anyClipAudio = true
            }
            let transform = Self.fillTransform(natural: try await source.load(.naturalSize), preferred: try await source.load(.preferredTransform), target: target)
            placed.append(Placed(start: start, duration: duration, lane: lane, transform: transform))
            cursor = start + duration
        }
        let total = cursor

        // Each clip plays on its own, then dissolves into the next over their overlap.
        var instructions: [AVMutableVideoCompositionInstruction] = []
        for i in placed.indices {
            let c = placed[i]
            let inStart = i > 0 ? CMTimeMaximum(c.start, placed[i - 1].end) : c.start
            let outEnd = i + 1 < placed.count ? CMTimeMinimum(c.end, placed[i + 1].start) : c.end
            if outEnd > inStart {
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTracks[c.lane])
                layer.setTransform(c.transform, at: inStart)
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: inStart, end: outEnd); instruction.layerInstructions = [layer]
                instructions.append(instruction)
            }
            if i + 1 < placed.count, c.end > placed[i + 1].start {
                let next = placed[i + 1]
                let range = CMTimeRange(start: next.start, end: c.end)
                let from = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTracks[c.lane])
                from.setTransform(c.transform, at: range.start)
                from.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0, timeRange: range)
                let to = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTracks[next.lane])
                to.setTransform(next.transform, at: range.start)
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = range; instruction.layerInstructions = [from, to]
                instructions.append(instruction)
            }
        }
        onProgress(20)

        // Voiceover and music sit under or over the clips' own sound; the clips' sound is lowered when either is present.
        var params: [AVMutableAudioMixInputParameters] = []
        let hasBed = spec.voiceoverPath != nil || spec.musicPath != nil
        if anyClipAudio {
            let level: Float = hasBed ? 0.3 : 1
            for lane in 0..<lanes {
                guard let track = clipAudio[lane] else { continue }
                let p = AVMutableAudioMixInputParameters(track: track); p.setVolume(level, at: .zero)
                // The sound dissolves with the picture.
                for i in placed.indices.dropLast() where placed[i].end > placed[i + 1].start {
                    let range = CMTimeRange(start: placed[i + 1].start, end: placed[i].end)
                    if placed[i].lane == lane { p.setVolumeRamp(fromStartVolume: level, toEndVolume: 0, timeRange: range) }
                    if placed[i + 1].lane == lane { p.setVolumeRamp(fromStartVolume: 0, toEndVolume: level, timeRange: range) }
                }
                params.append(p)
            }
        }
        for (path, volume) in [(spec.voiceoverPath, spec.voiceVolume), (spec.musicPath, spec.musicVolume)] {
            guard let path else { continue }
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first, let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                // The voice is required: a voiceover that has no sound must stop the video, never be skipped silently.
                if path == spec.voiceoverPath { throw AiException(.server, Msg.videoExportFailed("the voiceover has no sound")) }
                continue
            }
            let p = AVMutableAudioMixInputParameters(track: track); p.setVolume(volume, at: .zero)
            if path == spec.voiceoverPath {
                let length = try await asset.load(.duration)
                try Self.insertVoice(audio, length: length, into: track, video: total)
                // A voice that reaches the end of the picture fades out in a breath instead of clicking off.
                let end = CMTimeMinimum(CMTime(seconds: Self.fittedVoiceSeconds(voice: length.seconds, video: total.seconds), preferredTimescale: 600), total)
                if end.seconds > 0.4 { p.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: end - CMTime(seconds: 0.15, preferredTimescale: 600), end: end)) }
            } else {
                // Music shorter than the video is looped, so it never stops before the picture does.
                let length = try await asset.load(.duration)
                var at = CMTime.zero
                while at < total, length.seconds > 0.25 {
                    let piece = CMTimeMinimum(length, total - at)
                    try track.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: audio, at: at)
                    at = at + piece
                    if spec.musicFadeSeconds <= 0 { break }   // without fades the music plays once, as before
                }
                let fade = min(spec.musicFadeSeconds, total.seconds / 4)
                if fade > 0.05 {
                    let fadeTime = CMTime(seconds: fade, preferredTimescale: 600)
                    p.setVolumeRamp(fromStartVolume: 0, toEndVolume: volume, timeRange: CMTimeRange(start: .zero, duration: CMTimeMinimum(fadeTime, CMTime(seconds: 0.5, preferredTimescale: 600))))
                    p.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: total - fadeTime, end: total))
                }
            }
            params.append(p)
        }

        let videoComposition = AVMutableVideoComposition()
        // The clips' own frame rate (Kling makes 24 fps): a different rate would repeat or drop frames and the motion would judder.
        let fps = min(max(spec.frameRate ?? (clipFps >= 12 ? Int(clipFps.rounded()) : 30), 12), 60)
        videoComposition.renderSize = target; videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps)); videoComposition.instructions = instructions
        let styled = spec.overlays.contains { $0.look != nil }
        let texts = (spec.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || styled ? [] : [TextOverlay(text: spec.caption, start: 0, end: total.seconds + 1, position: .bottom)])
            + spec.overlays.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.end > $0.start }
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        let joined = tmp.appendingPathComponent("joined-\(UUID().uuidString).mp4")
        let burned = tmp.appendingPathComponent("burned-\(UUID().uuidString).mp4")
        let output = texts.isEmpty ? joined : tmp.appendingPathComponent("final-\(UUID().uuidString).mp4")
        var keep = false
        defer { try? FileManager.default.removeItem(at: burned); if !texts.isEmpty { try? FileManager.default.removeItem(at: joined) }; if !keep { try? FileManager.default.removeItem(at: output) } }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { throw AiException(.server, Msg.videoExportFailed("export")) }
        session.videoComposition = videoComposition
        session.audioTimePitchAlgorithm = .spectral   // a voice fitted to the video keeps its pitch
        if !params.isEmpty { let mix = AVMutableAudioMix(); mix.inputParameters = params; session.audioMix = mix }
        session.outputURL = joined; session.outputFileType = .mp4
        let box = ExportBox(session)
        let watcher = Task { while !Task.isCancelled { onProgress(20 + Int(box.session.progress * 75)); try? await Task.sleep(for: .milliseconds(300)) } }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in box.session.exportAsynchronously { c.resume() } }
        } onCancel: { box.session.cancelExport() }
        watcher.cancel()
        try Task.checkCancellation()
        guard session.status == .completed else { try? FileManager.default.removeItem(at: joined); throw AiException(.server, Msg.videoExportFailed(session.error?.localizedDescription ?? "export")) }
        if !texts.isEmpty {
            // Text is drawn frame by frame with the same drawing code as photo videos, then the sound is put back untouched.
            try await burnText(into: joined, texts: texts, size: target, bitsPerPixel: spec.bitsPerPixel ?? 0.07, to: burned) { onProgress(70 + $0 / 5) }
            try await mux(video: burned, audioFrom: joined, to: output)
        }
        let seconds = Int(total.seconds.rounded())
        try await validate(output, width: width, height: height, seconds: seconds)
        keep = true
        onProgress(100)
        return output.path
    }

    /// Aspect-fill into the frame: the clip covers it, cropped at the edges, never stretched; rotation is respected.
    static func fillTransform(natural: CGSize, preferred: CGAffineTransform, target: CGSize) -> CGAffineTransform {
        let box = CGRect(origin: .zero, size: natural).applying(preferred)
        guard box.width > 0, box.height > 0 else { return preferred }
        let scale = max(target.width / box.width, target.height / box.height)
        return preferred
            .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (target.width - box.width * scale) / 2, y: (target.height - box.height * scale) / 2))
    }

    /// Re-encodes the picture with the text layers drawn into the frames they belong to. Video only; sound is added back by `mux`.
    private func burnText(into input: URL, texts: [TextOverlay], size: CGSize, bitsPerPixel: Double = 0.07, to output: URL, onProgress: @escaping (Int) -> Void) async throws {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AiException(.server, Msg.videoExportFailed("no video track")) }
        let seconds = try await asset.load(.duration).seconds
        let fps = max(1, Int((try await track.load(.nominalFrameRate)).rounded()))
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        guard reader.canAdd(readerOutput) else { throw AiException(.server, Msg.videoExportFailed("reader")) }
        reader.add(readerOutput)
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Self.bitrate(width: width, height: height, fps: fps, bitsPerPixel: bitsPerPixel), AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                              AVVideoExpectedSourceFrameRateKey: fps],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw AiException(.server, Msg.videoExportFailed("input")) }
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "start")) }
        writer.startSession(atSourceTime: .zero)
        var written = 0
        while let sample = readerOutput.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); writer.cancelWriting(); throw CancellationError() }
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            Self.drawOverlays(on: buffer, texts.filter { $0.isVisible(at: time.seconds) }, at: time.seconds)
            guard adaptor.append(buffer, withPresentationTime: time) else { writer.cancelWriting(); throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? "append")) }
            written += 1
            if written % 15 == 0 { onProgress(min(99, Int(time.seconds / max(seconds, 0.1) * 100))); await Task.yield() }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw AiException(.server, Msg.videoExportFailed(writer.error?.localizedDescription ?? "finish")) }
    }

    private static func drawOverlays(on buffer: CVPixelBuffer, _ overlays: [TextOverlay], at time: Double) {
        guard !overlays.isEmpty else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)   // UIKit drawing expects a top-left origin
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        for o in overlays { drawOverlay(o, in: CGSize(width: width, height: height), at: time) }
    }

    /// Puts the sound of `audioFrom` under the picture of `video`, without re-encoding either.
    private func mux(video: URL, audioFrom: URL, to output: URL) async throws {
        let composition = AVMutableComposition()
        let v = AVURLAsset(url: video), a = AVURLAsset(url: audioFrom)
        guard let vSource = try await v.loadTracks(withMediaType: .video).first, let vTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AiException(.server, Msg.videoExportFailed("video track")) }
        let duration = try await v.load(.duration)
        try vTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: vSource, at: .zero)
        for source in try await a.loadTracks(withMediaType: .audio) {
            guard let t = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            try t.insertTimeRange(CMTimeRange(start: .zero, duration: min(try await a.load(.duration), duration)), of: source, at: .zero)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw AiException(.server, Msg.videoExportFailed("mux")) }
        session.outputURL = output; session.outputFileType = .mp4
        let box = ExportBox(session)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in box.session.exportAsynchronously { c.resume() } }
        guard session.status == .completed else { throw AiException(.server, Msg.videoExportFailed(session.error?.localizedDescription ?? "mux")) }
    }

    // MARK: Audio

    private func mix(silent: URL, into final: URL, spec: RenderSpec, seconds: Int) async throws {
        let composition = AVMutableComposition()
        let video = AVURLAsset(url: silent)
        guard let sourceTrack = try await video.loadTracks(withMediaType: .video).first,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AiException(.server, Msg.videoExportFailed("video track")) }
        let videoDuration = try await video.load(.duration)
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: sourceTrack, at: .zero)
        var params: [AVMutableAudioMixInputParameters] = []
        for (path, volume) in [(spec.voiceoverPath, spec.voiceVolume), (spec.musicPath, spec.musicVolume)] {
            guard let path else { continue }
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first, let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            if path == spec.voiceoverPath {
                try await Self.insertVoice(audio, length: try await asset.load(.duration), into: target, video: videoDuration)
            } else {
                let length = min(try await asset.load(.duration), videoDuration)
                try target.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: audio, at: .zero)
            }
            let p = AVMutableAudioMixInputParameters(track: target); p.setVolume(volume, at: .zero); params.append(p)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { throw AiException(.server, Msg.videoExportFailed("export")) }
        session.audioTimePitchAlgorithm = .spectral
        let mixer = AVMutableAudioMix(); mixer.inputParameters = params
        session.audioMix = mixer
        session.outputURL = final; session.outputFileType = .mp4
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in nonisolated(unsafe) let s = session; s.exportAsynchronously { c.resume() } }
        guard session.status == .completed else { throw AiException(.server, Msg.videoExportFailed(session.error?.localizedDescription ?? "export")) }
    }

    /// The longest a voice is slowed down and the most it is sped up to fit the video; beyond that it would stop sounding natural.
    static let voiceSlowest = 1.2, voiceFastest = 1.3

    /// How long the voice plays once fitted to the video: it should end just before the picture does, so it neither stops halfway
    /// nor is cut off mid-word. The stretch is limited so the voice still sounds like speech.
    static func fittedVoiceSeconds(voice: Double, video: Double) -> Double {
        guard voice > 0.5, video > 1 else { return voice }
        let aim = max(video - 0.4, video * 0.95)
        return voice * min(max(aim / voice, 1 / voiceFastest), voiceSlowest)
    }

    /// Lays the voice from the start of the video, stretched or squeezed to its length (pitch is kept by the export), and cuts what is
    /// still past the end.
    private static func insertVoice(_ audio: AVAssetTrack, length: CMTime, into track: AVMutableCompositionTrack, video: CMTime) throws {
        let range = CMTimeRange(start: .zero, duration: length)
        try track.insertTimeRange(range, of: audio, at: .zero)
        let fitted = fittedVoiceSeconds(voice: length.seconds, video: video.seconds)
        if abs(fitted - length.seconds) > 0.05 { track.scaleTimeRange(range, toDuration: CMTime(seconds: fitted, preferredTimescale: 600)) }
        if fitted > video.seconds { track.removeTimeRange(CMTimeRange(start: video, end: CMTime(seconds: fitted, preferredTimescale: 600))) }
    }

    // MARK: Validation

    /// The file must play: a video track of the right size and about the right length.
    private func validate(_ url: URL, width: Int, height: Int, seconds: Int) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AiException(.server, Msg.videoExportFailed("no video track")) }
        let size = try await track.load(.naturalSize)
        guard Int(size.width) == width, Int(size.height) == height, abs(duration - Double(seconds)) <= 1.0 else {
            throw AiException(.server, Msg.videoExportFailed("unexpected size or length"))
        }
    }
}
