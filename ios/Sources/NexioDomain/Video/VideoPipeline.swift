import Foundation

/// A line of text shown over the video between two moments.
public struct TextOverlay: Codable, Sendable, Equatable, Identifiable {
    public enum Position: String, Codable, Sendable, CaseIterable { case top, center, bottom }
    public var id = UUID()
    public var text: String
    public var start: Double
    public var end: Double
    public var position: Position
    /// nil: the plain caption look. `headline`: big bold title in the corner of the frame, `subtitle`: the spoken line near the bottom.
    public enum Look: String, Codable, Sendable { case headline, subtitle, chip }
    public var look: Look?
    /// A word or phrase of `text` painted in the accent colour (case ignored).
    public var highlight: String?
    /// Colours as "#RRGGBB" and the letter case of the headline, from the video's style; nil keeps white letters with a yellow accent in capitals.
    public var textHex: String?
    public var accentHex: String?
    public var uppercase: Bool?
    /// For a `chip`: its place in the stack down the left side (0, 1), or 9 for the price label.
    public var slot: Int?
    public init(text: String, start: Double, end: Double, position: Position = .bottom, look: Look? = nil, highlight: String? = nil,
                textHex: String? = nil, accentHex: String? = nil, uppercase: Bool? = nil, slot: Int? = nil) {
        self.text = text; self.start = start; self.end = end; self.position = position; self.look = look; self.highlight = highlight
        self.textHex = textHex; self.accentHex = accentHex; self.uppercase = uppercase; self.slot = slot
    }
    public func isVisible(at t: Double) -> Bool { t >= start && t < end && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// How long each photo stays on screen. With no custom times every photo gets an equal share of the project length;
/// with custom times the video is as long as they add up to.
public enum VideoTimeline {
    public static let minSlide = 0.5, maxSlide = 30.0, step = 0.5

    /// Custom times are kept per photo (by media id) so that reordering photos does not shuffle them.
    /// `fixed` holds the own length of every video clip in the list: a clip plays for its whole length.
    public static func durations(photoIds: [Int64], projectSeconds: Int, custom: [String: Double], fixed: [Int64: Double] = [:]) -> [Double] {
        guard !photoIds.isEmpty else { return [] }
        let equal = max(Double(projectSeconds), 1) / Double(photoIds.count)
        return photoIds.map { id in
            if let own = fixed[id] { return max(own, minSlide) }
            guard !custom.isEmpty else { return equal }
            return min(max(custom["\(id)"] ?? max(equal, minSlide), minSlide), maxSlide)
        }
    }

    public static func totalSeconds(_ durations: [Double]) -> Int { max(1, Int((durations.reduce(0, +) - 1e-9).rounded(.up))) }

    /// The photo showing at time `t`, and when it started. Past the end, the last photo.
    public static func slide(at t: Double, durations: [Double]) -> (index: Int, start: Double) {
        var start = 0.0
        for (i, d) in durations.enumerated() {
            if t < start + d || i == durations.count - 1 { return (i, start) }
            start += d
        }
        return (0, 0)
    }

    public static func encode<T: Encodable>(_ value: T) -> String { (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "" }
    public static func decodeTimes(_ text: String?) -> [String: Double] { text.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:] }
    public static func decodeOverlays(_ text: String?) -> [TextOverlay] { text.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([TextOverlay].self, from: $0) } ?? [] }
}

/// Everything the local editor needs. Local editing assembles media; it does not generate footage.
public struct RenderSpec: Sendable {
    public var photos: [String]
    public var width: Int, height: Int, frameRate: Int, durationSeconds: Int
    public var transition: VideoTransition
    public var caption: String
    public var voiceoverPath: String?
    public var musicPath: String?
    /// Editor levels, 0...1. Music sits under the voiceover unless the owner changes it.
    public var voiceVolume: Float = 1.0
    public var musicVolume: Float = 0.25
    /// One entry per photo when the owner set their own times; nil means equal shares of `durationSeconds`.
    public var slideSeconds: [Double]?
    public var overlays: [TextOverlay] = []
    public init(photos: [String], width: Int, height: Int, frameRate: Int, durationSeconds: Int, transition: VideoTransition,
                caption: String, voiceoverPath: String?, musicPath: String?) {
        self.photos = photos; self.width = width; self.height = height; self.frameRate = frameRate; self.durationSeconds = durationSeconds
        self.transition = transition; self.caption = caption; self.voiceoverPath = voiceoverPath; self.musicPath = musicPath
    }
}

/// Reads text aloud with a voice built into the phone: free, offline, no key. It speaks the language the text is written in.
public protocol LocalSpeechSynthesizer: Sendable {
    func speak(text: String) async throws -> GeneratedSpeech
}

public protocol VideoRenderer: Sendable {
    /// Renders to a temporary MP4 and returns its path.
    func render(_ spec: RenderSpec, onProgress: @escaping @Sendable (Int) -> Void) async throws -> String
    /// Joins generated clips, in order, with the voiceover, music and text layers.
    func assemble(_ spec: ClipSpec, onProgress: @escaping @Sendable (Int) -> Void) async throws -> String
}

public extension VideoRenderer {
    func assemble(_ spec: ClipSpec, onProgress: @escaping @Sendable (Int) -> Void) async throws -> String { throw AiException.unsupported(.video) }
}

public protocol VideoRepository: Sendable {
    func observeAll() -> Feed<[VideoProject]>
    func observe(_ id: Int64) -> Feed<VideoProject?>
    func observePhotos(_ id: Int64) -> Feed<[MediaFile]>
    func byId(_ id: Int64) async throws -> VideoProject?
    @discardableResult func save(_ project: VideoProject) async throws -> Int64
    func delete(_ project: VideoProject) async throws
    func photos(_ id: Int64) async throws -> [MediaFile]
    func setPhotos(_ id: Int64, mediaIds: [Int64]) async throws
}

public extension VideoProject {
    func outputSize() -> (width: Int, height: Int) {
        let longSide = shortSidePx * max(aspectWidth, aspectHeight) / min(aspectWidth, aspectHeight)
        let even = longSide + longSide % 2
        return aspectWidth >= aspectHeight ? (even, shortSidePx) : (shortSidePx, even)
    }
}

/// The two Video Studio workflows from the product spec, stopping at the owner's approval.
public final class VideoPipeline: Sendable {
    private static let maxAnalysedPhotos = 8
    private static let maxPolls = 90
    private static let defaultVoice = "alloy"

    private let engine: AgentEngine
    private let gateway: AiGateway
    private let videos: VideoRepository
    private let media: MediaRepository
    private let renderer: VideoRenderer
    private let settings: SettingsRepository
    private let activity: ActivityRepository
    /// Must return an image small enough to send to a provider, not the original file.
    private let loadForAnalysis: @Sendable (String) throws -> ImageInput
    private let pollMillis: UInt64
    private let clock: NexioClock
    /// The free voice built into the phone; nil where there is none (tests).
    private let localSpeech: LocalSpeechSynthesizer?
    /// The frame of a clip file at the given second (or its last frame, when shorter) as a small image, so the next scene can start where the
    /// previous one is cut; nil where unavailable (tests).
    private let lastFrame: (@Sendable (String, Double) async -> ImageInput?)?
    /// Open-source video tools run in a Claude container; nil where there is none (tests).
    private let cloud: CloudStudio?
    /// How Kling videos are made (resolution, references, check, joining), from KlingConfig.json.
    private let studio: KlingStudioConfig
    /// Picture work only the app can do: frames for the check, references prepared from photos. nil in tests.
    private let tools: VideoMediaTools?

    public init(engine: AgentEngine, gateway: AiGateway, videos: VideoRepository, media: MediaRepository, renderer: VideoRenderer,
                settings: SettingsRepository, activity: ActivityRepository, clock: NexioClock = .system,
                localSpeech: LocalSpeechSynthesizer? = nil,
                lastFrame: (@Sendable (String, Double) async -> ImageInput?)? = nil, cloud: CloudStudio? = nil,
                studio: KlingStudioConfig = KlingStudioConfig(), tools: VideoMediaTools? = nil,
                loadForAnalysis: @escaping @Sendable (String) throws -> ImageInput, pollMillis: UInt64 = 10_000) {
        self.engine = engine; self.gateway = gateway; self.videos = videos; self.media = media; self.renderer = renderer
        self.settings = settings; self.activity = activity; self.clock = clock; self.localSpeech = localSpeech; self.lastFrame = lastFrame; self.cloud = cloud
        self.studio = studio; self.tools = tools
        self.loadForAnalysis = loadForAnalysis; self.pollMillis = pollMillis
    }

    /// The Kling studio settings this pipeline uses, for the screens.
    public var studioConfig: KlingStudioConfig { studio }

    @discardableResult
    private func update(_ id: Int64, _ change: (inout VideoProject) -> Void) async throws -> VideoProject {
        guard var p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        change(&p); p.updatedAt = clock.now()
        try await videos.save(p)
        return p
    }

    private func format(_ p: VideoProject) -> String { "\(p.durationSeconds) seconds, \(p.aspectWidth):\(p.aspectHeight)" }

    private func notes(_ tasks: [AgentTask]) -> String {
        tasks.filter { $0.status == .waitingApproval }.map(\.reviewNotes).joined(separator: "\n")
    }

    public func prepareConcept(_ id: Int64) async throws {
        guard let project = try await videos.byId(id) else { return }
        do {
            if project.mode == .fullAi { try await fullAiConcept(project) } else { try await photoConcept(project) }
            try await update(id) { $0.status = .conceptReady; $0.errorMessage = nil }
            try await activity.log(Msg.logVideoConceptReady(), detail: project.title)
        } catch let e as AiException {
            try await update(id) { $0.status = .failed; $0.errorMessage = e.message }
            throw e
        }
    }

    private func fullAiConcept(_ p: VideoProject) async throws {
        let script = try await engine.runSpecialist(.video, title: Msg.taskVideoScript(p.title),
            brief: "Write a screenplay for a commercial film for this objective: \(p.objective). Format: \(format(p)). Write it like a film: a short list of fixed characters, location and look first, then numbered shots with action, camera and light, and any voiceover. Each shot must follow from the previous one. It must feel like real footage filmed by people, and build to the product or offer.")
        let check = try await engine.runSpecialist(.marketing, title: Msg.taskObjectiveCheck(p.title),
            brief: "Check that this script serves the objective \"\(p.objective)\". State what to change, briefly.\n\n\(script.output)")
        let visual = try await engine.runSpecialist(.visual, title: Msg.taskVisualDirection(p.title),
            brief: "Prepare the visual direction for this video as one consistent look shot on a real camera: lens, light, colour grade, wardrobe, locations and the exact look of the product, kept identical in every shot.\n\nScript:\n\(script.output)\n\nMarketing notes:\n\(check.output)")
        let scenes = try await engine.runSpecialist(.video, title: Msg.taskScenes(p.title),
            brief: "Prepare the scene list and one generation prompt for a video provider. Format: \(format(p)). Keep characters, location, light and product identical across scenes and make each shot continue from the previous one.\n\n\(SceneStudio.filmStyle)\n\nScript:\n\(script.output)\n\nVisual direction:\n\(visual.output)")
        try await update(p.id) {
            $0.script = script.output; $0.visualDirection = visual.output; $0.storyboard = scenes.output
            $0.qualityNotes = notes([script, visual, scenes])
        }
    }

    private func photoConcept(_ p: VideoProject) async throws {
        let photos = try await videos.photos(p.id)
        if photos.isEmpty { throw AiException(.invalidRequest, Msg.choosePhoto()) }
        // Video clips are not sent for analysis; only the still photos are.
        let images = try photos.filter { $0.kind == .image }.prefix(Self.maxAnalysedPhotos).map { try loadForAnalysis(media.absolutePath($0)) }
        let analysis = try await engine.runSpecialist(.visual, title: Msg.taskPhotoAnalysis(p.title),
            brief: "Describe what these photographs show and how they could work together in a marketing video.", images: images)
        let concept = try await engine.runSpecialist(.content, title: Msg.taskVideoConcept(p.title),
            brief: "Create a video concept and a short on-screen caption for: \(p.objective).\n\nPhotos:\n\(analysis.output)")
        let storyboard = try await engine.runSpecialist(.video, title: Msg.taskStoryboard(p.title),
            brief: "Create a storyboard ordering these \(photos.count) photos for a \(format(p)) video.\n\n\(concept.output)")
        try await update(p.id) {
            $0.script = concept.output; $0.visualDirection = analysis.output; $0.storyboard = storyboard.output
            $0.qualityNotes = notes([analysis, concept, storyboard])
        }
    }

    /// Runs only after the owner approved the concept, because this step spends the most money.
    public func generate(_ id: Int64, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard let project = try await videos.byId(id) else { return }
        guard project.status == .approved else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        do {
            let output = project.mode == .fullAi ? try await aiVideo(project) : try await photoVideo(project, onProgress)
            try await update(id) { $0.status = .qcReview; $0.outputMediaId = output.id }
            let review = try await engine.runSpecialist(.qualityControl, title: Msg.taskVideoTextReview(project.title),
                brief: "Check this video's script and on-screen text. You cannot watch the video; say so if that matters.\n\nScript:\n\(project.script)\n\nOn-screen text:\n\(project.captionText)\n\nVoiceover:\n\(project.voiceoverText)")
            try await update(id) { $0.status = .ready; $0.qualityNotes = review.output }
            try await activity.log(Msg.logVideoReady(), detail: project.title)
        } catch let e as AiException {
            try await update(id) { $0.status = .failed; $0.errorMessage = e.message }
            throw e
        } catch is CancellationError {
            // iOS suspended or ended the task; record it so the owner sees why, then let the cancellation continue.
            await Task.detached { _ = try? await self.update(id) { $0.status = .failed; $0.errorMessage = Msg.videoStoppedBySystem() } }.value
            throw CancellationError()
        }
    }

    private func aiVideo(_ p: VideoProject) async throws -> MediaFile {
        try await update(p.id) { $0.status = .generating; $0.errorMessage = nil }
        let job = try await gateway.startVideo(role: .video, prompt: p.storyboard.trimmingCharacters(in: .whitespaces).isEmpty ? p.script : p.storyboard,
                                               aspectWidth: p.aspectWidth, aspectHeight: p.aspectHeight, seconds: p.durationSeconds, reference: nil)
        try await update(p.id) { $0.providerJobId = job.jobId }
        for _ in 0..<Self.maxPolls {
            try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
            switch try await gateway.pollVideo(role: .video, job: job, seconds: p.durationSeconds) {
            case .running: continue
            case .failed(let message): throw AiException(.server, message)
            case .finished(let bytes, let mime):
                return try await media.store(bytes: bytes, kind: .video, mimeType: mime, name: "\(p.title).mp4", source: .aiGenerated)
            }
        }
        throw AiException(.server, Msg.videoTimeout(job.jobId))
    }

    /// The voiceover (the owner's recording, or typed text spoken by a voice) and the music for a project.
    private func voiceoverAndMusic(_ p: VideoProject) async throws -> (voiceover: MediaFile?, music: MediaFile?) {
        var voiceover: MediaFile?
        if let vid = p.voiceoverMediaId { voiceover = try await media.byId(vid) }
        if voiceover == nil && !p.voiceoverText.trimmingCharacters(in: .whitespaces).isEmpty {
            let stored = ((try await settings.get(SettingKeys.voice)) ?? "").trimmingCharacters(in: .whitespaces)
            let plan = try await voicePlan(p.id)
            let speech: GeneratedSpeech
            if plan == .phone, let localSpeech {
                speech = try await localSpeech.speak(text: p.voiceoverText)
            } else {
                do {
                    switch plan {
                    // The cloned voice id belongs to ElevenLabs alone, so the request is pinned to that provider.
                    case .cloned(let voice): speech = try await gateway.speech(role: .video, voice: voice, text: p.voiceoverText, only: .elevenlabs, language: Self.speechLanguage)
                    case .elevenLabs:
                        // A stored voice that is not an ElevenLabs id (OpenAI's "alloy") cannot be used there; a natural premade voice is.
                        let voice = stored.count >= 20 && stored.allSatisfy({ $0.isLetter || $0.isNumber }) ? stored : Self.elevenLabsVoice
                        speech = try await gateway.speech(role: .video, voice: voice, text: p.voiceoverText, only: .elevenlabs, language: Self.speechLanguage)
                    case .provider, .phone: speech = try await gateway.speech(role: .video, voice: stored.isEmpty ? Self.defaultVoice : stored, text: p.voiceoverText)
                    }
                } catch let e as AiException where e.error == .notConfigured && localSpeech != nil {
                    // No speech provider is set up: the free voice of the phone reads it instead of stopping the video.
                    speech = try await localSpeech!.speak(text: p.voiceoverText)
                }
            }
            let ext = speech.mimeType == "audio/mpeg" ? "mp3" : "wav"
            let saved = try await media.store(bytes: speech.bytes, kind: .audio, mimeType: speech.mimeType, name: "\(p.title) voiceover.\(ext)", source: .aiGenerated)
            voiceover = saved
            try await update(p.id) { $0.voiceoverMediaId = saved.id }
        }
        var music: MediaFile?
        if let mid = p.musicMediaId { music = try await media.byId(mid) }
        return (voiceover, music)
    }

    /// Who reads the voiceover. A human-sounding voice is the default: the owner's cloned voice, else ElevenLabs when it is set up. The phone's
    /// own voice reads it only when the owner chose it or there is nothing better.
    enum VoicePlan: Equatable { case cloned(String), elevenLabs, provider, phone }

    func voicePlan(_ id: Int64) async throws -> VoicePlan {
        let cloned = ((try await settings.get(SettingKeys.clonedVoiceId)) ?? "").trimmingCharacters(in: .whitespaces)
        let clonedOff = try await settings.get(SettingKeys.videoUseClonedVoice(id)) == "0"
        let chosen = try await settings.get(SettingKeys.videoUseFreeVoice(id))
        if chosen == "1" { return .phone }
        if !cloned.isEmpty && !clonedOff { return .cloned(cloned) }
        if await gateway.has(.elevenlabs) { return .elevenLabs }
        return chosen == "0" ? .provider : .phone
    }

    /// The language the voiceover is written in. ElevenLabs speaks Uzbek, so it is written in the app language; the phone has no Uzbek voice,
    /// so for it Uzbek becomes Russian.
    func voiceLanguage(_ id: Int64) async -> String {
        switch (try? await voicePlan(id)) ?? .phone {
        case .cloned, .elevenLabs: SceneStudio.textLanguage
        case .provider, .phone: SceneStudio.voiceLanguage
        }
    }

    static var speechLanguage: String? { ["uz", "ru", "en"].contains(AppLanguage.code) ? AppLanguage.code : nil }
    /// ElevenLabs' premade "George": a warm, natural male narrator that Eleven v3 speaks in every language it knows.
    static let elevenLabsVoice = "JBFqnCBsd6RMkjVDRZzb"

    private func levels(_ id: Int64) async throws -> (voice: Float, music: Float) {
        var voice: Float = 1, music: Float = 0.25
        if let v = try await settings.get(SettingKeys.videoVoiceVolume(id)), let f = Float(v) { voice = min(max(f, 0), 1) }
        if let v = try await settings.get(SettingKeys.videoMusicVolume(id)), let f = Float(v) { music = min(max(f, 0), 1) }
        return (voice, music)
    }

    private func photoVideo(_ p: VideoProject, _ onProgress: @escaping @Sendable (Int) -> Void) async throws -> MediaFile {
        try await update(p.id) { $0.status = .rendering; $0.errorMessage = nil }
        let (voiceover, music) = try await voiceoverAndMusic(p)
        let size = p.outputSize()
        let photoFiles = try await videos.photos(p.id)
        if photoFiles.contains(where: { $0.kind == .video }) {
            return try await mixedVideo(p, files: photoFiles, voiceover: voiceover, music: music, onProgress)
        }
        let custom = VideoTimeline.decodeTimes(try await settings.get(SettingKeys.videoSlideSeconds(p.id)))
        let times = VideoTimeline.durations(photoIds: photoFiles.map(\.id), projectSeconds: p.durationSeconds, custom: custom)
        var spec = RenderSpec(
            photos: photoFiles.map { media.absolutePath($0) }, width: size.width, height: size.height,
            frameRate: p.frameRate, durationSeconds: p.durationSeconds, transition: p.transition, caption: p.captionText,
            voiceoverPath: voiceover.map { media.absolutePath($0) }, musicPath: music.map { media.absolutePath($0) })
        if !custom.isEmpty { spec.slideSeconds = times; spec.durationSeconds = VideoTimeline.totalSeconds(times) }
        spec.overlays = VideoTimeline.decodeOverlays(try await settings.get(SettingKeys.videoOverlays(p.id)))
        let lv = try await levels(p.id)
        spec.voiceVolume = lv.voice; spec.musicVolume = lv.music
        let path = try await renderer.render(spec, onProgress: onProgress)
        return try await media.registerFile(path: path, kind: .video, mimeType: "video/mp4", name: "\(p.title).mp4", source: .rendered)
    }

    /// A project that mixes photos and video clips. Each photo becomes a silent clip of its own time, then every clip is joined in
    /// order on this phone with the voiceover, music and text. A video clip plays for its whole length and keeps its own sound.
    /// A photo's time is rounded up to whole seconds here.
    private func mixedVideo(_ p: VideoProject, files: [MediaFile], voiceover: MediaFile?, music: MediaFile?,
                            _ onProgress: @escaping @Sendable (Int) -> Void) async throws -> MediaFile {
        let size = p.outputSize()
        let custom = VideoTimeline.decodeTimes(try await settings.get(SettingKeys.videoSlideSeconds(p.id)))
        var fixed: [Int64: Double] = [:]
        for f in files where f.kind == .video {
            guard let ms = f.durationMs, ms > 0 else {
                throw AiException(.invalidRequest, localized("A video clip could not be read. Remove it and add it again.", "Не удалось прочитать видеоклип. Уберите его и добавьте снова.", uz: "Videoklipni o'qib bo'lmadi. Uni olib tashlab, qayta qo'shing."))
            }
            fixed[f.id] = Double(ms) / 1000
        }
        let times = VideoTimeline.durations(photoIds: files.map(\.id), projectSeconds: p.durationSeconds, custom: custom, fixed: fixed)
        var temporary: [String] = []
        defer { for path in temporary { try? FileManager.default.removeItem(atPath: path) } }
        var paths: [String] = []
        for (i, f) in files.enumerated() {
            try Task.checkCancellation()
            if f.kind == .video { paths.append(media.absolutePath(f)); continue }
            let photo = RenderSpec(photos: [media.absolutePath(f)], width: size.width, height: size.height, frameRate: p.frameRate,
                                   durationSeconds: VideoTimeline.totalSeconds([times[i]]), transition: p.transition == .zoom ? .zoom : .none,
                                   caption: "", voiceoverPath: nil, musicPath: nil)
            let count = files.count
            let clip = try await renderer.render(photo, onProgress: { onProgress((i * 100 + $0) * 70 / (count * 100)) })
            temporary.append(clip); paths.append(clip)
        }
        let lv = try await levels(p.id)
        let spec = ClipSpec(clips: paths, width: size.width, height: size.height, caption: p.captionText,
                            overlays: VideoTimeline.decodeOverlays(try await settings.get(SettingKeys.videoOverlays(p.id))),
                            voiceoverPath: voiceover.map { media.absolutePath($0) }, musicPath: music.map { media.absolutePath($0) },
                            voiceVolume: lv.voice, musicVolume: lv.music)
        let path = try await renderer.assemble(spec, onProgress: { onProgress(70 + $0 * 30 / 100) })
        return try await media.registerFile(path: path, kind: .video, mimeType: "video/mp4", name: "\(p.title).mp4", source: .rendered)
    }

    // MARK: Scene studio: an AI video built shot by shot

    public func scenes(_ id: Int64) async throws -> [VideoScene] { SceneStudio.decode(try await settings.get(SceneStudio.key(id))) }

    public func saveScenes(_ id: Int64, _ scenes: [VideoScene]) async throws {
        try await settings.set(SceneStudio.key(id), scenes.isEmpty ? "" : SceneStudio.encode(scenes))
    }

    /// The owner's presenter photo file; nil when none was chosen or the file is gone.
    private func presenterFile() async -> MediaFile? {
        guard let raw = try? await settings.get(SettingKeys.presenterMediaId), let id = Int64(raw), let file = try? await media.byId(id), file.kind == .image else { return nil }
        return file
    }

    /// The owner's presenter photo, as a small image; nil when none was chosen or the file is gone.
    private func presenterImage() async -> ImageInput? {
        guard let file = await presenterFile() else { return nil }
        return try? loadForAnalysis(media.absolutePath(file))
    }

    /// The presenter's photo prepared as references: a close-up of the face and the whole figure. Never the video's shape.
    private func presenterReferences(_ file: MediaFile) throws -> [ImageInput] {
        let path = media.absolutePath(file)
        if let tools { return try tools.personReferences(at: path) }
        return [try loadForAnalysis(path)]
    }

    // MARK: The product, by its ID

    /// The warehouse product of a video with its real photos, checked to belong to it.
    struct ResolvedProduct: Sendable {
        let product: Product
        let files: [MediaFile]
        let images: [ImageInput]
    }

    private func warehouse() async -> [Product] {
        guard let text = try? await settings.get(AutopilotKeys.products), let data = text.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Product].self, from: data)) ?? []
    }

    /// The product of the video, found by its ID in the warehouse, with its 2 to 4 real photos. Stops with a clear error, before anything
    /// is paid, when the ID is unknown, a photo does not belong to that product, a photo is gone, or there are too few photos.
    /// nil when the video has no product.
    func resolveProduct(_ id: Int64) async throws -> ResolvedProduct? {
        let rawId = ((try await settings.get(SettingKeys.videoProductId(id))) ?? "").trimmingCharacters(in: .whitespaces)
        let rawMedia = ((try await settings.get(SettingKeys.videoProductMedia(id))) ?? "").trimmingCharacters(in: .whitespaces)
        if rawId.isEmpty && rawMedia.isEmpty { return nil }
        let products = await warehouse()
        let product: Product
        if !rawId.isEmpty {
            guard let uuid = UUID(uuidString: rawId), let found = products.first(where: { $0.id == uuid }) else {
                throw AiException(.invalidRequest, localized("The product of this video (ID \(rawId)) is not in the warehouse any more. Choose the product again.",
                                                             "Товара этого видео (ID \(rawId)) больше нет на складе. Выберите товар заново.",
                                                             uz: "Bu video tovari (ID \(rawId)) omborda yo'q. Tovarni qaytadan tanlang."))
            }
            if let mid = Int64(rawMedia), !found.allPhotoIds.contains(mid) {
                throw AiException(.invalidRequest, localized("The product photo of this video (media \(mid)) does not belong to “\(found.name)” (ID \(rawId)). Nothing was sent to Kling. Choose the product again.",
                                                             "Фото товара в этом видео (медиа \(mid)) не принадлежит товару «\(found.name)» (ID \(rawId)). В Kling ничего не отправлено. Выберите товар заново.",
                                                             uz: "Bu videodagi tovar rasmi (media \(mid)) «\(found.name)» (ID \(rawId)) tovariga tegishli emas. Kling'ga hech narsa yuborilmadi. Tovarni qaytadan tanlang."))
            }
            product = found
        } else {
            // A video made before products travelled by ID: its photo must belong to exactly one warehouse product.
            let owners = products.filter { p in Int64(rawMedia).map { p.allPhotoIds.contains($0) } ?? false }
            guard owners.count == 1, let found = owners.first else {
                throw AiException(.invalidRequest, localized("The product photo of this video belongs to no single warehouse product. Choose the product again (Product photo > Change).",
                                                             "Фото товара в этом видео не привязано к одному товару склада. Выберите товар заново («Фото товара» → «Сменить»).",
                                                             uz: "Bu videodagi tovar rasmi ombordagi bitta tovarga bog'lanmagan. Tovarni qaytadan tanlang («Tovar rasmi» → «Almashtirish»)."))
            }
            product = found
            try await settings.set(SettingKeys.videoProductId(id), found.id.uuidString)
        }
        var files: [MediaFile] = []
        for mid in product.allPhotoIds.prefix(studio.maxProductPhotos) {
            guard let f = try await media.byId(mid), f.kind == .image else {
                throw AiException(.invalidRequest, localized("A photo of “\(product.name)” (media \(mid)) is missing from the Media Library. Add it again in the warehouse.",
                                                             "Фото товара «\(product.name)» (медиа \(mid)) пропало из медиатеки. Добавьте его снова на складе.",
                                                             uz: "«\(product.name)» rasmi (media \(mid)) Media kutubxonasida yo'q. Uni omborda qayta qo'shing."))
            }
            files.append(f)
        }
        guard files.count >= studio.minProductPhotos else {
            throw AiException(.invalidRequest, localized("“\(product.name)” has \(files.count) photo(s); a video needs \(studio.minProductPhotos) to \(studio.maxProductPhotos) real photos of the product from different angles. Add them in Autopilot > Warehouse.",
                                                         "У товара «\(product.name)» \(files.count) фото, а для видео нужно \(studio.minProductPhotos)–\(studio.maxProductPhotos) реальных фото товара с разных сторон. Добавьте их: Автопилот → Склад.",
                                                         uz: "«\(product.name)» tovarida \(files.count) ta rasm bor; video uchun tovarning turli tomondan \(studio.minProductPhotos)–\(studio.maxProductPhotos) ta haqiqiy rasmi kerak. Ularni qo'shing: Avtopilot → Ombor."))
        }
        let images = try files.map { f -> ImageInput in
            let path = media.absolutePath(f)
            return try tools?.productReference(at: path) ?? loadForAnalysis(path)
        }
        return ResolvedProduct(product: product, files: files, images: images)
    }

    /// The main product photo of one video, as a small image; nil when there is no usable product.
    private func productImage(_ id: Int64) async -> ImageInput? {
        guard let product = try? await resolveProduct(id), let file = product.files.first else { return nil }
        return try? loadForAnalysis(media.absolutePath(file))
    }

    /// An exact description of how the product really looks, written once by a vision model from its photos and kept until the photos
    /// change. It goes into the prompt next to the product's Element. Nil without a product or a vision model.
    func productLook(_ id: Int64) async -> String? {
        guard let resolved = try? await resolveProduct(id), let first = resolved.files.first else { return nil }
        let stamp = resolved.product.id.uuidString + ":" + resolved.files.map { String($0.id) }.joined(separator: ",")
        let key = SettingKeys.videoProductLook(id)
        if let saved = (try? await settings.get(key)) ?? nil, saved.hasPrefix(stamp + "|") { return String(saved.dropFirst(stamp.count + 1)) }
        guard let image = try? loadForAnalysis(media.absolutePath(first)), let p = try? await videos.byId(id),
              let answer = try? await gateway.complete(role: .video, system: SceneStudio.productLookSystem,
                                                       messages: [.user(SceneStudio.productLookPrompt(brief: brief(p)), images: [image])], capability: .vision) else { return nil }
        let look = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !look.isEmpty else { return nil }
        try? await settings.set(key, stamp + "|" + look)
        return look
    }

    /// The text the scenes are written from: the owner's idea first, then whatever the concept step produced.
    private func brief(_ p: VideoProject) -> String {
        [p.objective, p.script, p.storyboard, p.visualDirection].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n\n")
    }

    /// Claude when the owner has an Anthropic key; otherwise the agent's own model.
    private func claudeIfAvailable() async -> ProviderType? { await gateway.has(.anthropic) ? .anthropic : nil }

    /// Asks the Video agent whether the idea is enough to write the film. Returns the questions to ask the owner; empty means go ahead.
    public func clarify(_ id: Int64) async throws -> [SceneStudio.Question] {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let idea = brief(p)
        guard !idea.isEmpty else { throw AiException(.invalidRequest, localized("Write your idea first.", "Сначала напишите свою идею.", uz: "Avval g'oyangizni yozing.")) }
        // A clear enough idea needs no questions, and with Claude unavailable the video is made from the idea as it is.
        guard SceneStudio.PromptPolicy.needsClaude(idea: idea, useClaude: try await claudeSwitchedOn(id)) else { return [] }
        do {
            let answer = try await gateway.complete(role: .video, system: SceneStudio.clarifySystem,
                                                    messages: [.user(SceneStudio.clarifyPrompt(idea: idea, presenter: await presenterImage() != nil))])
            return SceneStudio.parseQuestions(answer.text)
        } catch is AiException { return [] }
    }

    /// Claude, as the director, writes the shot list; each shot's Kling prompt is built from it with the template. Replaces the list only
    /// when the answer is usable. It also fills the voiceover and the caption when the owner left them empty.
    @discardableResult
    public func planScenes(_ id: Int64) async throws -> [VideoScene] {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let brief = brief(p)
        guard !brief.isEmpty else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        let presenter = await presenterFile() != nil
        let product = try await resolveProduct(id)
        let look = product == nil ? nil : await productLook(id)
        let task = KlingDirector.prompt(brief: brief, totalSeconds: p.durationSeconds, aspect: "\(p.aspectWidth):\(p.aspectHeight)", presenter: presenter,
                                        product: product.map { (id: $0.product.id.uuidString, name: $0.product.name, look: look) }, config: studio,
                                        speak: await voiceLanguage(id), captionLanguage: SceneStudio.textLanguage, style: await videoStyle(id))
        let answer = try await gateway.complete(role: .video, system: KlingDirector.system, messages: [.user(task)], only: await claudeIfAvailable())
        var scenes: [VideoScene] = [], voiceover = "", caption = ""
        if let plan = try KlingDirector.parse(answer.text, totalSeconds: p.durationSeconds, config: studio, productId: product?.product.id.uuidString,
                                              productName: product?.product.name, productLook: look) {
            scenes = plan.scenes; voiceover = plan.voiceover; caption = plan.caption
            await writeLog(id) { $0.shotList = answer.text; $0.styleBible = plan.styleBible; $0.entries = [] }
        } else {
            // An answer in the older scene format still works: each scene prompt is put through the template when it is shot.
            let legacy = SceneStudio.parsePlan(answer.text, totalSeconds: p.durationSeconds)
            guard !legacy.scenes.isEmpty else { throw AiException(.server, Msg.planUnreadable()) }
            scenes = legacy.scenes; voiceover = legacy.voiceover; caption = legacy.caption
            await writeLog(id) { $0.shotList = answer.text; $0.styleBible = nil; $0.entries = [] }
        }
        try await saveScenes(id, scenes)
        // The headlines and subtitles Claude wrote for the shots become the video's text layers, replacing the ones of an older plan.
        let titled = KlingDirector.overlays(for: scenes, transitionSeconds: studio.transitionSeconds, style: await videoStyle(id))
        if !titled.isEmpty { try await settings.set(SettingKeys.videoOverlays(id), VideoTimeline.encode(titled)) }
        try await update(id) {
            if $0.voiceoverText.trimmingCharacters(in: .whitespaces).isEmpty { $0.voiceoverText = voiceover }
            if $0.captionText.trimmingCharacters(in: .whitespaces).isEmpty { $0.captionText = caption }
        }
        return scenes
    }

    /// The style the owner picked for this video before making it.
    public func videoStyle(_ id: Int64) async -> VideoStyle {
        let raw = (try? await settings.get(SettingKeys.videoStyle(id))) ?? nil
        return raw.flatMap(VideoStyle.init(rawValue:)) ?? .default
    }

    public func setVideoStyle(_ id: Int64, _ style: VideoStyle) async {
        try? await settings.set(SettingKeys.videoStyle(id), style.rawValue)
    }

    /// The quality the clips of this video are being made at.
    public func renderQuality(_ id: Int64) async -> RenderQuality {
        guard studio.draftPreview else { return .final }
        let raw = (try? await settings.get(SettingKeys.videoRenderQuality(id))) ?? nil
        return raw.flatMap(RenderQuality.init(rawValue:)) ?? .draft
    }

    /// The whole video from one tap: plan the shots if there are none, generate every missing clip in order (each checked by Claude), join
    /// them with the voice. Without `quality`, a new video starts as a cheaper preview when the studio is set so.
    public func generateVideo(_ id: Int64, quality: RenderQuality? = nil, onStage: @escaping @Sendable (String) -> Void = { _ in }, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        if let quality { try await settings.set(SettingKeys.videoRenderQuality(id), quality.rawValue) }
        try await shootScenes(id, onStage: onStage, onProgress: { onProgress(5 + $0 * 80 / 100) })
        onStage(localized("Joining the scenes and adding the voice…", "Склеиваю сцены и добавляю голос…", uz: "Sahnalar birlashtirilib, ovoz qo'shilyapti…"))
        try await assembleScenes(id, onProgress: { onProgress(85 + $0 * 15 / 100) })
    }

    /// After the owner approved the preview: every clip is made again at the final quality, from the same shots and the same first frames.
    public func renderFinal(_ id: Int64, onStage: @escaping @Sendable (String) -> Void = { _ in }, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        var all = try await scenes(id)
        guard !all.isEmpty else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        for i in all.indices {
            if let old = all[i].clipMediaId, let file = try? await media.byId(old) { try? await media.delete(file) }
            all[i].clipMediaId = nil; all[i].check = nil; all[i].attempts = nil; all[i].failure = nil; all[i].pendingJob = nil; all[i].quality = nil
        }
        try await saveScenes(id, all)
        try await generateVideo(id, quality: .final, onStage: onStage, onProgress: onProgress)
    }

    private func claudeSwitchedOn(_ id: Int64) async throws -> Bool { try await settings.get(SettingKeys.videoUseClaude(id)) == "1" }

    /// Makes the shot list. Claude writes it; the owner's raw text goes to Kling only when Claude cannot be reached and the studio
    /// allows it (`allowRawIdeaFallback`), because a raw idea makes weak, inconsistent shots.
    private func planOrUseIdea(_ id: Int64) async throws {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let idea = brief(p)
        do { try await planScenes(id); return }
        catch let e as AiException where e.error != .invalidRequest && !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard studio.allowRawIdeaFallback else {
                throw AiException(e.error, localized("Claude could not write the shot list, so nothing was sent to Kling: ", "Claude не смог написать шот-лист, поэтому в Kling ничего не отправлено: ", uz: "Claude shot-listni yoza olmadi, shuning uchun Kling'ga hech narsa yuborilmadi: ") + e.message)
            }
        }
        let scenes = SceneStudio.PromptPolicy.directScenes(idea: idea, totalSeconds: p.durationSeconds)
        guard !scenes.isEmpty else { throw AiException(.invalidRequest, localized("Write your idea first.", "Сначала напишите свою идею.", uz: "Avval g'oyangizni yozing.")) }
        try await saveScenes(id, scenes)
    }

    /// Plans the scenes when there are none and generates every clip still missing, in order. Progress runs 0...100.
    private func shootScenes(_ id: Int64, onStage: @escaping @Sendable (String) -> Void, onProgress: @escaping @Sendable (Int) -> Void) async throws {
        if try await scenes(id).isEmpty {
            onStage(localized("Writing the shot list…", "Пишу шот-лист…", uz: "Shot-list yozilyapti…")); onProgress(0)
            try await planOrUseIdea(id)
        }
        let all = try await scenes(id)
        let todo = all.filter { $0.clipMediaId == nil && !$0.prompt.trimmingCharacters(in: .whitespaces).isEmpty }
        for (n, scene) in todo.enumerated() {
            try Task.checkCancellation()
            onStage(localized("Shooting scene \(n + 1) of \(todo.count)…", "Снимаю сцену \(n + 1) из \(todo.count)…", uz: "\(n + 1)-sahna olinyapti (jami \(todo.count))…"))
            try await generateScene(id, sceneId: scene.id, onProgress: { p in onProgress((n * 100 + p) / max(todo.count, 1)) })
        }
    }

    // MARK: One shot

    /// A scene the owner typed (or written in the older format) is treated as a shot whose action is its text. Like before, it shows the
    /// presenter and the product when the video has them, and continues the scene before it.
    private func shotOf(_ scene: VideoScene, presenter: Bool, product: ResolvedProduct?) -> Shot {
        if let shot = scene.shot { return shot }
        var uses: [String] = []
        if presenter { uses.append(KlingPrompt.presenterTag) }
        if product != nil { uses.append(KlingPrompt.productTag) }
        return Shot(seconds: scene.seconds, uses: uses, subject: "", action: scene.prompt, continuesPrevious: true, productId: product?.product.id.uuidString)
    }

    /// Generates the clip of one scene, lets Claude check it, and makes it again (up to the studio's limit) while the check fails. A clip that
    /// still fails is kept and marked for the owner. A scene that already has a clip is generated again only on request.
    public func generateScene(_ id: Int64, sceneId: UUID, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard try await videos.byId(id) != nil else { throw AiException(.invalidRequest, Msg.projectGone()) }
        guard let start = try await scenes(id).first(where: { $0.id == sceneId }) else { return }
        guard !start.prompt.trimmingCharacters(in: .whitespaces).isEmpty else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        func save(_ change: (inout VideoScene) -> Void) async throws {
            var latest = try await scenes(id)
            if let i = latest.firstIndex(where: { $0.id == sceneId }) { change(&latest[i]); try await saveScenes(id, latest) }
        }
        do {
            // The product and its photos are checked first: a wrong product stops here, before anything is paid.
            let product = try await resolveProduct(id)
            let canCheck = studio.qcEnabled && tools != nil
            let attempts = 1 + (canCheck ? studio.qcMaxRetries : 0)
            for attempt in 1...attempts {
                try Task.checkCancellation()
                let shot = try await shootOnce(id, sceneId: sceneId, product: product, attempt: attempt, onProgress: { p in onProgress(min(99, ((attempt - 1) * 100 + p) / attempts)) })
                let check = await checkClip(shot.clip, scene: shot.scene, product: product, presenter: shot.presenterImages)
                try await save { $0.check = check; $0.attempts = attempt }
                await writeLog(id) { log in
                    if let i = log.entries.lastIndex(where: { $0.scene == shot.index + 1 && $0.attempt == attempt }) { log.entries[i].check = check }
                }
                if check.verdict != .failed || attempt == attempts { onProgress(100); return }
                // Not good enough and tries are left: the clip is dropped and made again.
                try await save { $0.clipMediaId = nil; $0.generatedWith = nil }
                try? await media.delete(shot.clip)
            }
        } catch let e as AiException {
            try? await save { $0.failure = e.message }
            throw e
        }
    }

    private struct ShotResult { let clip: MediaFile; let scene: VideoScene; let index: Int; let presenterImages: [ImageInput] }

    /// One try at one clip: references, first frame, prompt, the Kling job, and the clip stored in the Media Library.
    private func shootOnce(_ id: Int64, sceneId: UUID, product: ResolvedProduct?, attempt: Int, onProgress: @escaping @Sendable (Int) -> Void) async throws -> ShotResult {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let all = try await scenes(id)
        guard let index = all.firstIndex(where: { $0.id == sceneId }) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let scene = all[index]
        func save(_ change: (inout VideoScene) -> Void) async throws {
            var latest = try await scenes(id)
            if let i = latest.firstIndex(where: { $0.id == sceneId }) { change(&latest[i]); try await saveScenes(id, latest) }
        }
        let quality = await renderQuality(id)
        let presenter = await presenterFile()
        let shot = shotOf(scene, presenter: presenter != nil, product: product)
        let usesPresenter = shot.hasPresenter && presenter != nil
        let usesProduct = shot.hasProduct && product != nil
        var presenterImages: [ImageInput] = []
        if usesPresenter, let presenter { presenterImages = try presenterReferences(presenter) }

        let job: VideoJob
        if let pending = scene.pendingJob {
            // Interrupted last time: the provider is still making (and billing) this clip, so wait for that one.
            job = pending.job
        } else {
            // The face and the product are references for the whole clip (Elements built from their photos, or refer_image), never a frame:
            // the uploaded photos are never shown.
            var elements: [VideoElement] = [], references: [VideoReference] = [], files: [RenderLogFile] = []
            var sources: [ImageInput] = []
            if usesPresenter, let presenter {
                sources += presenterImages
                files.append(RenderLogFile(role: KlingPrompt.presenterTag, mediaId: presenter.id, name: presenter.displayName, sha256: presenter.sha256))
                if studio.useElements && presenterImages.count >= 2 {
                    elements.append(try await element(KlingPrompt.presenterTag, files: [presenter], images: presenterImages, name: "Presenter",
                                                      description: "The brand presenter: keep this exact face, hair, skin tone, build and clothes.", tag: "o_102"))
                } else if let face = presenterImages.first {
                    references.append(VideoReference(id: KlingPrompt.presenterTag, role: "the presenter, with exactly this face, hair, skin tone, build and clothes", image: face))
                }
            }
            if usesProduct, let product {
                sources += product.images
                files += product.files.map { RenderLogFile(role: KlingPrompt.productTag, mediaId: $0.id, name: $0.displayName, sha256: $0.sha256) }
                if studio.useElements && product.images.count >= 2 {
                    elements.append(try await element(KlingPrompt.productTag, files: product.files, images: product.images, name: product.product.name,
                                                      description: "Product \(product.product.name): keep this exact shape, size, colours, logo and text.", tag: "o_104"))
                } else {
                    for (i, image) in product.images.enumerated() {
                        // Names that are not part of each other, as Kling asks: @product, @view2, @view3.
                        references.append(VideoReference(id: i == 0 ? KlingPrompt.productTag : "view\(i + 1)",
                                                         role: i == 0 ? "the product, with exactly this shape, size, colours, logo and text" : "another photo of @\(KlingPrompt.productTag)", image: image))
                    }
                }
            }

            // The prompt: the shot from the template (the owner's own edits to a planned shot are kept as written).
            let look = usesProduct ? await productLook(id) : nil
            var prompt = scene.shot == nil ? KlingPrompt.render(shot, config: studio, productName: usesProduct ? product?.product.name : nil, productLook: look) : scene.prompt
            // A reference that is not there must not be named: Kling would not know it.
            if !usesPresenter { prompt = prompt.replacingOccurrences(of: "@\(KlingPrompt.presenterTag)", with: "the presenter") }
            if !usesProduct { prompt = prompt.replacingOccurrences(of: "@\(KlingPrompt.productTag)", with: "the product") }

            // The first frame: the previous shot's cut for a continuous move, else a new still of this scene with the presenter in it.
            var firstFrame: ImageInput?, firstFrameNote = "none", openingId: Int64?
            if shot.continuesPrevious, index > 0, let previous = all[index - 1].clipMediaId, let clip = try? await media.byId(previous), let lastFrame {
                firstFrame = await lastFrame(media.absolutePath(clip), Double(all[index - 1].seconds))
                if firstFrame != nil { firstFrameNote = "previous shot's last frame" }
            }
            let wantsOpening = studio.openingFrame == "always" || (studio.openingFrame == "presenter" && usesPresenter)
            if firstFrame == nil, wantsOpening, !elements.isEmpty {
                let opening = try await openingFrame(id, scene: scene, shot: shot, index: index, project: p, elements: elements, sources: sources,
                                                     productName: usesProduct ? product?.product.name : nil)
                firstFrame = opening.image; openingId = opening.mediaId; firstFrameNote = "generated still (media \(opening.mediaId))"
            }
            // The last guard: an uploaded photo is never the first frame of a clip.
            if let frame = firstFrame, let tools, sources.contains(where: { tools.looksAlike(frame.bytes, $0.bytes) }) {
                throw AiException(.invalidRequest, localized("The first frame of scene \(index + 1) is the uploaded photo itself, so the clip was not made. Generate the scene again.",
                                                             "Стартовый кадр сцены \(index + 1) совпадает с загруженным фото, поэтому клип не создан. Создайте сцену заново.",
                                                             uz: "\(index + 1)-sahnaning birinchi kadri yuklangan rasmning o'zi, shuning uchun klip yaratilmadi. Sahnani qayta yarating."))
            }

            let options = VideoRenderOptions(resolution: studio.resolution(quality), audio: studio.audio, multiShot: false, omniModel: studio.omniModel)
            var entry = RenderLogEntry(at: clock.now(), scene: index + 1, attempt: attempt, quality: quality.rawValue, productId: usesProduct ? product?.product.id.uuidString : nil,
                                       productName: usesProduct ? product?.product.name : nil, references: files, elements: elements, firstFrame: firstFrameNote, prompt: prompt,
                                       kling: ["resolution": options.resolution ?? "", "duration": String(scene.seconds), "aspect": "\(p.aspectWidth):\(p.aspectHeight)",
                                               "audio": options.audio ?? "", "multi_shot": "false", "omni_model": options.omniModel ?? "",
                                               "references": references.map(\.id).joined(separator: ","), "first_frame": firstFrame == nil ? "no" : "yes"])
            do {
                job = try await gateway.startVideo(role: .video, prompt: prompt, aspectWidth: p.aspectWidth, aspectHeight: p.aspectHeight, seconds: scene.seconds,
                                                   reference: firstFrame, references: references, elements: elements, options: options)
            } catch let e as AiException {
                entry.error = e.message
                await writeLog(id) { $0.entries.append(entry) }
                throw e
            }
            entry.jobId = job.jobId; entry.kling["model"] = job.label
            await writeLog(id) { $0.entries.append(entry) }
            try await save { $0.pendingJob = VideoScene.PendingJob(job); $0.openingFrameMediaId = openingId ?? $0.openingFrameMediaId }
        }
        for poll in 0..<Self.maxPolls {
            try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
            onProgress(min(90, poll * 5))
            switch try await gateway.pollVideo(role: .video, job: job, seconds: scene.seconds) {
            case .running: continue
            case .failed(let message):
                try? await save { $0.pendingJob = nil }
                await writeLog(id) { log in if let i = log.entries.lastIndex(where: { $0.jobId == job.jobId }) { log.entries[i].error = message } }
                throw AiException(.server, message)
            case .finished(let bytes, let mime):
                let clip = try await media.store(bytes: bytes, kind: .video, mimeType: mime, name: "\(p.title) scene \(index + 1).mp4", source: .sceneClip)
                try await save { $0.clipMediaId = clip.id; $0.failure = nil; $0.generatedWith = job.label; $0.pendingJob = nil; $0.quality = quality.rawValue }
                onProgress(100)
                let saved = try await scenes(id).first(where: { $0.id == sceneId }) ?? scene
                return ShotResult(clip: clip, scene: saved, index: index, presenterImages: presenterImages)
            }
        }
        // Out of patience, not failed: the job stays, and the next run waits for it again.
        throw AiException(.server, Msg.videoTimeout(job.jobId))
    }

    // MARK: Elements and first frames

    /// The Kling Element of the presenter or the product, built once from its photos and reused while the photos stay the same.
    private func element(_ role: String, files: [MediaFile], images: [ImageInput], name: String, description: String, tag: String) async throws -> VideoElement {
        let hash = String(Hashing.sha256(Data((role + "|" + files.map(\.sha256).joined(separator: ",")).utf8)).prefix(24))
        let key = SettingKeys.klingElement(role, hash)
        var saved = ((try? await settings.get(key)) ?? nil)?.trimmingCharacters(in: .whitespaces) ?? ""
        if !saved.isEmpty && !saved.hasPrefix("task:") { return VideoElement(id: role, elementId: saved) }
        if saved.isEmpty {
            let task = try await gateway.createElement(role: .video, ElementRequest(name: name, description: description, frontal: images[0], others: Array(images.dropFirst().prefix(3)), tag: tag))
            saved = "task:" + task
            try await settings.set(key, saved)
        }
        let task = String(saved.dropFirst("task:".count))
        for _ in 0..<Self.maxPolls {
            try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
            switch try await gateway.pollElement(role: .video, taskId: task) {
            case .running: continue
            case .finished(let elementId):
                try await settings.set(key, elementId)
                return VideoElement(id: role, elementId: elementId)
            case .failed(let message):
                try await settings.set(key, "")
                throw AiException(.server, localized("Kling could not build the reference of the \(role) from its photos: ", "Kling не смог собрать референс (\(role)) из фото: ", uz: "Kling rasmlardan (\(role)) referensini yig'a olmadi: ") + message)
            }
        }
        throw AiException(.server, Msg.videoTimeout(task))
    }

    /// A new still of the scene with the Elements in it, used as the clip's first frame. Made once per scene; a final render starts on the
    /// same still. A still that turns out to be one of the uploaded photos is thrown away and made again once.
    private func openingFrame(_ id: Int64, scene: VideoScene, shot: Shot, index: Int, project p: VideoProject, elements: [VideoElement], sources: [ImageInput],
                              productName: String?) async throws -> (image: ImageInput, mediaId: Int64) {
        if let mid = scene.openingFrameMediaId, let file = try? await media.byId(mid),
           let bytes = try? Data(contentsOf: URL(fileURLWithPath: media.absolutePath(file))) {
            return (ImageInput(mimeType: file.mimeType, bytes: bytes), mid)
        }
        let prompt = KlingPrompt.openingFrame(shot, config: studio, productName: productName)
        for _ in 0..<2 {
            let job = try await gateway.startSceneFrame(role: .video, model: studio.imageModel, prompt: prompt, aspectWidth: p.aspectWidth, aspectHeight: p.aspectHeight,
                                                        elements: Array(elements.prefix(3)), resolution: studio.imageResolution)
            var still: (Data, String)?
            for _ in 0..<Self.maxPolls {
                try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
                switch try await gateway.pollSceneFrame(role: .video, job: job) {
                case .running: continue
                case .failed(let message): throw AiException(.server, message)
                case .finished(let bytes, let mime): still = (bytes, mime)
                }
                break
            }
            guard let found = still else { throw AiException(.server, Msg.videoTimeout(job.jobId)) }
            let bytes = found.0, mime = found.1
            if let tools, sources.contains(where: { tools.looksAlike(bytes, $0.bytes) }) { continue }
            let file = try await media.store(bytes: bytes, kind: .image, mimeType: mime, name: "\(p.title) scene \(index + 1) first frame.png", source: .sceneClip)
            return (ImageInput(mimeType: mime, bytes: bytes), file.id)
        }
        throw AiException(.server, localized("Kling returned the uploaded photo instead of a new frame of the scene twice. Scene \(index + 1) was not made.",
                                             "Kling дважды вернул загруженное фото вместо нового кадра сцены. Сцена \(index + 1) не создана.",
                                             uz: "Kling ikki marta sahnaning yangi kadri o'rniga yuklangan rasmni qaytardi. \(index + 1)-sahna yaratilmadi."))
    }

    // MARK: Checking a clip

    /// Claude looks at a few frames of the clip next to the product and face photos. Without frames or a vision model the clip is kept as
    /// not checked: the check never blocks a video by itself.
    private func checkClip(_ clip: MediaFile, scene: VideoScene, product: ResolvedProduct?, presenter: [ImageInput]) async -> ShotCheck {
        guard studio.qcEnabled, let tools else { return ShotCheck(verdict: .notChecked) }
        let frames = await tools.frames(ofVideoAt: media.absolutePath(clip), count: studio.qcFramesPerShot, upTo: Double(scene.seconds))
        guard !frames.isEmpty else { return ShotCheck(verdict: .notChecked, issues: [localized("The frames could not be read.", "Не удалось прочитать кадры.", uz: "Kadrlarni o'qib bo'lmadi.")]) }
        let shot = scene.shot
        let showsProduct = shot?.hasProduct ?? (product != nil)
        let showsPresenter = shot?.hasPresenter ?? !presenter.isEmpty
        let productImages = showsProduct ? Array((product?.images ?? []).prefix(2)) : []
        let faceImages = showsPresenter ? Array(presenter.prefix(1)) : []
        let prompt = KlingDirector.checkPrompt(shot: shot, productName: product?.product.name, productImages: productImages.count, presenterImages: faceImages.count, frames: frames.count)
        do {
            let answer = try await gateway.complete(role: .qualityControl, system: KlingDirector.checkSystem, messages: [.user(prompt, images: productImages + faceImages + frames)],
                                                    capability: .vision, only: await claudeIfAvailable())
            return KlingDirector.parseCheck(answer.text) ?? ShotCheck(verdict: .notChecked, issues: [localized("The check's answer could not be read.", "Ответ проверки не удалось прочитать.", uz: "Tekshiruv javobini o'qib bo'lmadi.")])
        } catch {
            return ShotCheck(verdict: .notChecked, issues: [(error as? AiException)?.message ?? error.localizedDescription])
        }
    }

    // MARK: The log

    /// The log of one video: product, reference files, the prompt of every shot, the Kling settings and the check. Kept in the settings.
    public func renderLog(_ id: Int64) async -> RenderLog {
        guard let text = try? await settings.get(RenderLog.key(id)), let data = text.data(using: .utf8),
              let log = try? JSONDecoder().decode(RenderLog.self, from: data) else { return RenderLog(projectId: id) }
        return log
    }

    private func writeLog(_ id: Int64, _ change: (inout RenderLog) -> Void) async {
        var log = await renderLog(id)
        change(&log)
        if log.entries.count > RenderLog.maxEntries { log.entries.removeFirst(log.entries.count - RenderLog.maxEntries) }
        try? await settings.set(RenderLog.key(id), VideoTimeline.encode(log))
    }

    /// The spoken text, when there is none: written from the scenes, in the voice language. Never stops the video; without it the video is silent.
    private func ensureVoiceover(_ p: VideoProject, scenes: [VideoScene]) async -> VideoProject {
        guard p.voiceoverMediaId == nil, p.voiceoverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return p }
        let list = scenes.enumerated().map { "\($0.offset + 1). \($0.element.prompt)" }.joined(separator: "\n")
        let prompt = "Write the voiceover for this video: \(SceneStudio.voiceWords(SceneStudio.totalSeconds(scenes))), natural spoken \(await voiceLanguage(p.id)), no stage directions. Answer with the spoken text only.\n\nScenes:\n\(list)"
        guard let answer = try? await gateway.complete(role: .video, system: SceneStudio.system, messages: [.user(prompt)]) else { return p }
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return p }
        return (try? await update(p.id) { $0.voiceoverText = text }) ?? p
    }

    /// Adds the voice to a finished video that has none. The spoken text is written from the scenes when there is none, the phone's free voice
    /// (or the owner's chosen voice) reads it, and the result becomes the project's video. Nothing else about the video changes.
    public func addVoice(_ id: Int64, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard var p = try await videos.byId(id), let outId = p.outputMediaId, let file = try await media.byId(outId) else {
            throw AiException(.invalidRequest, localized("There is no finished video yet.", "Готового видео ещё нет.", uz: "Tayyor video hali yo'q."))
        }
        let all = try await scenes(id)
        p = await ensureVoiceover(p, scenes: all)
        guard p.voiceoverMediaId != nil || !p.voiceoverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AiException(.invalidRequest, localized("There is no voiceover text. Write it under Text and sound.", "Нет текста озвучки. Напишите его в разделе «Текст и звук».", uz: "Ovozli izoh matni yo'q. Uni «Matn va ovoz» bo'limida yozing."))
        }
        let (voiceover, _) = try await voiceoverAndMusic(p)
        guard let voiceover else { throw AiException(.server, localized("The voice could not be made.", "Не удалось создать голос.", uz: "Ovozni yaratib bo'lmadi.")) }
        try await update(id) { $0.status = .rendering; $0.errorMessage = nil }
        do {
            let size = p.outputSize(), lv = try await levels(id)
            // The video already carries its text and music; only the voice is laid over it.
            let spec = ClipSpec(clips: [media.absolutePath(file)], width: size.width, height: size.height, caption: "", overlays: [],
                                voiceoverPath: media.absolutePath(voiceover), musicPath: nil, voiceVolume: lv.voice, musicVolume: 0)
            let path = try await renderer.assemble(spec, onProgress: onProgress)
            let output = try await media.registerFile(path: path, kind: .video, mimeType: "video/mp4", name: "\(p.title).mp4", source: .rendered)
            try await update(id) { $0.status = .ready; $0.outputMediaId = output.id; $0.qualityNotes = localized("Voice added to the video.", "Голос добавлен в видео.", uz: "Ovoz videoga qo'shildi.") }
        } catch let e as AiException {
            // The video that was there stays; only the attempt failed.
            try await update(id) { $0.status = .ready; $0.errorMessage = nil; $0.qualityNotes = e.message }
            throw e
        }
    }

    // MARK: Cloud studio: open-source video tools in a Claude container

    /// Makes the whole video with one of the open-source tools in a Claude container. The voice is made here first (the owner's recording, the
    /// cloned voice, ElevenLabs or the phone's voice), so the container needs no keys. A session still running from an earlier tap is waited
    /// for instead of being started again.
    public func cloudVideo(_ id: Int64, kind: CloudStudioKind, link: String? = nil, onStage: @escaping @Sendable (String) -> Void = { _ in },
                           onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard CloudStudio.enabled, let cloud else { throw AiException.unsupported(.video) }
        guard var p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        // Editing footage or clipping a long video needs no idea of its own: the material is the idea.
        let idea = brief(p).isEmpty && (kind.needsFootage || kind.needsLink) ? "Make the strongest short social video from this material." : brief(p)
        guard !idea.isEmpty else { throw AiException(.invalidRequest, localized("Write your idea first.", "Сначала напишите свою идею.", uz: "Avval g'oyangizni yozing.")) }
        do {
            try await update(id) { $0.status = .generating; $0.errorMessage = nil }
            var session = (try await settings.get(CloudStudio.sessionKey(id)))?.trimmingCharacters(in: .whitespaces) ?? ""
            if session.isEmpty && kind.shootsRealFootage {
                // Real people and places come from the video provider, not from code: Claude gets real footage to build on. Without a video
                // model Claude renders everything itself in 3D.
                do { try await shootScenes(id, onStage: onStage, onProgress: { onProgress($0 * 30 / 100) }) }
                catch let e as AiException where e.error == .notConfigured {}
                p = try await videos.byId(id) ?? p
            }
            if session.isEmpty {
                onStage(localized("Writing and recording the voice…", "Пишу и записываю голос…", uz: "Ovoz matni yozilib, yozib olinyapti…"))
                p = await ensureCloudVoiceover(p, idea: idea)
                let voice = try? await voiceoverAndMusic(p).voiceover
                let voiceData = voice.flatMap { f in (try? Data(contentsOf: URL(fileURLWithPath: media.absolutePath(f)))).map { ($0, f.mimeType) } }
                var images: [(String, ImageInput)] = []
                if let presenter = await presenterImage() { images.append(("presenter", presenter)) }
                if let product = await productImage(id) { images.append(("product", product)) }
                let size = p.outputSize()
                let look = await productLook(id)
                var job = CloudStudio.Job(kind: kind, title: p.title, brief: look.map { idea + "\n\nThe product, exactly as it really is (match it, never a different shape or size): " + $0 } ?? idea, width: size.width, height: size.height, seconds: p.durationSeconds,
                                          voiceover: voiceData, images: images, textLanguage: SceneStudio.textLanguage)
                let trimmed = link?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                job.link = trimmed.isEmpty ? nil : trimmed
                if kind.needsFootage || kind.shootsRealFootage || kind == .auto { job.footage = try await cloudFootage(id) }
                session = try await cloud.start(job, onStage: onStage)
                try await settings.set(CloudStudio.sessionKey(id), session)
            }
            let bytes = try await cloud.finish(session, onStage: onStage, onProgress: onProgress)
            try await settings.set(CloudStudio.sessionKey(id), "")
            let output = try await media.store(bytes: bytes, kind: .video, mimeType: "video/mp4", name: "\(p.title).mp4", source: .aiGenerated)
            try await update(id) { $0.status = .ready; $0.outputMediaId = output.id; $0.qualityNotes = localized("Made in a Claude container with \(kind.label).", "Сделано в контейнере Claude: \(kind.label).", uz: "Claude konteynerida yaratildi: \(kind.label).") }
            try await activity.log(Msg.logVideoReady(), detail: p.title)
        } catch let e as AiException {
            // A session that is over cannot be waited for again; one still working is kept for the next tap.
            if let session = try? await settings.get(CloudStudio.sessionKey(id)), !session.isEmpty, await cloud.isOver(session) {
                try? await settings.set(CloudStudio.sessionKey(id), "")
            }
            try await update(id) { $0.status = .failed; $0.errorMessage = e.message }
            throw e
        } catch is CancellationError {
            // Only the waiting stopped; the container keeps working and the next tap picks it up.
            await Task.detached { _ = try? await self.update(id) { $0.status = .failed; $0.errorMessage = Msg.videoStoppedBySystem() } }.value
            throw CancellationError()
        }
    }

    /// The project's own photos and videos, then its generated scene clips, in order. Very large files are left out: each is uploaded whole.
    private func cloudFootage(_ id: Int64) async throws -> [(String, String)] {
        let maxFile: Int64 = 300 << 20, maxTotal: Int64 = 1 << 30
        var files = try await videos.photos(id)
        for scene in try await scenes(id) { if let cid = scene.clipMediaId, let clip = try await media.byId(cid) { files.append(clip) } }
        var total: Int64 = 0, list: [(String, String)] = []
        for f in files where f.sizeBytes <= maxFile && total + f.sizeBytes <= maxTotal {
            total += f.sizeBytes
            let path = media.absolutePath(f), ext = URL(fileURLWithPath: path).pathExtension
            // The container tells photos from videos by the extension, so the name always carries the file's own.
            let name = ext.isEmpty || f.displayName.lowercased().hasSuffix("." + ext.lowercased()) ? f.displayName : f.displayName + "." + ext
            list.append((name, path))
        }
        return list
    }

    /// Ends the container work of a project the owner stopped, so it does not keep spending.
    public func stopCloudVideo(_ id: Int64) async throws {
        guard let cloud, let session = try await settings.get(CloudStudio.sessionKey(id)), !session.isEmpty else { return }
        try await cloud.stop(session)
        try await settings.set(CloudStudio.sessionKey(id), "")
        try await update(id) { $0.status = .failed; $0.errorMessage = localized("Stopped.", "Остановлено.", uz: "To'xtatildi.") }
    }

    /// The spoken text for a cloud video when the owner wrote none; without it the video has no voice.
    private func ensureCloudVoiceover(_ p: VideoProject, idea: String) async -> VideoProject {
        guard p.voiceoverMediaId == nil, p.voiceoverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return p }
        let prompt = "Write the voiceover for this video: \(SceneStudio.voiceWords(p.durationSeconds)), natural spoken \(await voiceLanguage(p.id)), no stage directions. Answer with the spoken text only.\n\n<idea>\n\(idea)\n</idea>"
        guard let answer = try? await gateway.complete(role: .video, system: SceneStudio.system, messages: [.user(prompt)]) else { return p }
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return p }
        return (try? await update(p.id) { $0.voiceoverText = text }) ?? p
    }

    /// Joins the scene clips into the final video on this phone. With `partial`, the scenes that have a clip are joined and the rest are left
    /// out, which is how an interrupted run is finished. A voice that cannot be made does not stop the video: it is joined without it and the
    /// reason is written to the project's notes.
    public func assembleScenes(_ id: Int64, partial: Bool = false, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard var p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let all = try await scenes(id)
        let usable = all.filter { $0.clipMediaId != nil }
        guard !usable.isEmpty, partial || SceneStudio.missingClips(all).isEmpty else { throw AiException(.invalidRequest, localized("Every scene needs a generated clip first.", "Сначала у каждой сцены должен быть созданный клип.", uz: "Avval har bir sahnada yaratilgan klip bo'lishi kerak.")) }
        do {
            try await update(id) { $0.status = .rendering; $0.errorMessage = nil }
            var paths: [String] = []
            for scene in usable {
                guard let clipId = scene.clipMediaId, let clip = try await media.byId(clipId) else { throw AiException(.invalidRequest, localized("A scene clip is missing from the Media Library. Generate it again.", "Клип сцены отсутствует в Медиатеке. Создайте его заново.", uz: "Sahna klipi Media kutubxonasida yo'q. Uni qayta yarating.")) }
                paths.append(media.absolutePath(clip))
            }
            p = await ensureVoiceover(p, scenes: usable)
            var voiceover: MediaFile?, music: MediaFile?
            var note = ""
            do { (voiceover, music) = try await voiceoverAndMusic(p) }
            catch is CancellationError { throw CancellationError() }
            catch {
                note = localized("The video was joined without a voice: ", "Видео собрано без голоса: ", uz: "Video ovozsiz birlashtirildi: ") + ((error as? AiException)?.message ?? error.localizedDescription)
                if let mid = p.musicMediaId { music = try? await media.byId(mid) }
            }
            if voiceover != nil {
                note = localized("Voice added to the video.", "Голос добавлен в видео.", uz: "Ovoz videoga qo'shildi.")
            }
            if voiceover == nil && note.isEmpty && p.voiceoverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                note = localized("The video has no voice: there is no voiceover text. Write it under Text and sound.", "В видео нет голоса: нет текста озвучки. Напишите его в разделе «Текст и звук».", uz: "Videoda ovoz yo'q: ovozli izoh matni yo'q. Uni «Matn va ovoz» bo'limida yozing.")
            }
            let size = p.outputSize(), lv = try await levels(id)
            var spec = ClipSpec(clips: paths, width: size.width, height: size.height, caption: p.captionText,
                                overlays: VideoTimeline.decodeOverlays(try await settings.get(SettingKeys.videoOverlays(id))),
                                voiceoverPath: voiceover.map { media.absolutePath($0) }, musicPath: music.map { media.absolutePath($0) }, voiceVolume: lv.voice, musicVolume: lv.music)
            // The provider may have made a clip longer than planned (it makes only some lengths); each is cut to its scene.
            spec.clipSeconds = usable.map { Double($0.seconds) }
            spec.transitionSeconds = studio.transitionSeconds
            spec.frameRate = studio.outputFrameRate > 0 ? studio.outputFrameRate : nil
            spec.bitsPerPixel = studio.bitsPerPixel
            spec.musicFadeSeconds = studio.musicFadeSeconds
            // Shots Claude did not pass after every retry are named for the owner, next to the preview.
            let flagged = all.enumerated().filter { $0.element.check?.verdict == .failed }
            if !flagged.isEmpty {
                let list = flagged.map { "\($0.offset + 1): " + ($0.element.check?.issues.joined(separator: "; ") ?? "") }.joined(separator: "\n")
                note = localized("Check the scenes that did not pass Claude's check:\n", "Проверьте сцены, которые не прошли проверку Claude:\n", uz: "Claude tekshiruvidan o'tmagan sahnalarni ko'ring:\n") + list + (note.isEmpty ? "" : "\n" + note)
            }
            if await renderQuality(id) == .draft {
                note = localized("Preview at \(studio.draftResolution). Tap Final render to make it at \(studio.finalResolution).",
                                 "Черновик \(studio.draftResolution). Нажмите «Финальный рендер», чтобы сделать его в \(studio.finalResolution).",
                                 uz: "Qoralama \(studio.draftResolution). \(studio.finalResolution) sifatida yaratish uchun «Yakuniy render»ni bosing.") + (note.isEmpty ? "" : "\n" + note)
            }
            let path = try await renderer.assemble(spec, onProgress: onProgress)
            let output = try await media.registerFile(path: path, kind: .video, mimeType: "video/mp4", name: "\(p.title).mp4", source: .rendered)
            try await update(id) { $0.status = .ready; $0.outputMediaId = output.id; $0.qualityNotes = note }
            try await activity.log(Msg.logVideoReady(), detail: p.title)
        } catch let e as AiException {
            try await update(id) { $0.status = .failed; $0.errorMessage = e.message }
            throw e
        }
    }
}
