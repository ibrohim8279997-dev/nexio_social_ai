import Foundation

/// A line of text shown over the video between two moments.
public struct TextOverlay: Codable, Sendable, Equatable, Identifiable {
    public enum Position: String, Codable, Sendable, CaseIterable { case top, center, bottom }
    public var id = UUID()
    public var text: String
    public var start: Double
    public var end: Double
    public var position: Position
    public init(text: String, start: Double, end: Double, position: Position = .bottom) { self.text = text; self.start = start; self.end = end; self.position = position }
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

    public init(engine: AgentEngine, gateway: AiGateway, videos: VideoRepository, media: MediaRepository, renderer: VideoRenderer,
                settings: SettingsRepository, activity: ActivityRepository, clock: NexioClock = .system,
                localSpeech: LocalSpeechSynthesizer? = nil,
                lastFrame: (@Sendable (String, Double) async -> ImageInput?)? = nil, cloud: CloudStudio? = nil,
                loadForAnalysis: @escaping @Sendable (String) throws -> ImageInput, pollMillis: UInt64 = 10_000) {
        self.engine = engine; self.gateway = gateway; self.videos = videos; self.media = media; self.renderer = renderer
        self.settings = settings; self.activity = activity; self.clock = clock; self.localSpeech = localSpeech; self.lastFrame = lastFrame; self.cloud = cloud
        self.loadForAnalysis = loadForAnalysis; self.pollMillis = pollMillis
    }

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

    /// The owner's presenter photo, as a small image; nil when none was chosen or the file is gone.
    private func presenterImage() async -> ImageInput? {
        guard let raw = try? await settings.get(SettingKeys.presenterMediaId), let id = Int64(raw), let file = try? await media.byId(id), file.kind == .image else { return nil }
        return try? loadForAnalysis(media.absolutePath(file))
    }

    /// The product photo of one video, as a small image; nil when none was chosen.
    private func productImage(_ id: Int64) async -> ImageInput? {
        guard let raw = try? await settings.get(SettingKeys.videoProductMedia(id)), let mid = Int64(raw), let file = try? await media.byId(mid), file.kind == .image else { return nil }
        return try? loadForAnalysis(media.absolutePath(file))
    }

    /// An exact description of how the product really looks, written once by a vision model from the product photo and kept until the photo
    /// changes. Video models draw a product from words: "smartwatch" gives a big square watch even when the product is a slim band, so the
    /// shape, proportions and size must be spelled out in every scene. Nil without a product photo or a vision model.
    func productLook(_ id: Int64) async -> String? {
        guard let raw = try? await settings.get(SettingKeys.videoProductMedia(id)), !raw.isEmpty, let image = await productImage(id) else { return nil }
        let key = SettingKeys.videoProductLook(id)
        if let saved = (try? await settings.get(key)) ?? nil, saved.hasPrefix(raw + "|") { return String(saved.dropFirst(raw.count + 1)) }
        guard let p = try? await videos.byId(id),
              let answer = try? await gateway.complete(role: .video, system: SceneStudio.productLookSystem,
                                                       messages: [.user(SceneStudio.productLookPrompt(brief: brief(p)), images: [image])], capability: .vision) else { return nil }
        let look = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !look.isEmpty else { return nil }
        try? await settings.set(key, raw + "|" + look)
        return look
    }

    /// The text the scenes are written from: the owner's idea first, then whatever the concept step produced.
    private func brief(_ p: VideoProject) -> String {
        [p.objective, p.script, p.storyboard, p.visualDirection].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n\n")
    }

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

    /// Asks the Video agent to split the script into scenes. Replaces the list only when the answer is usable.
    /// It also fills the voiceover and the caption when the owner left them empty.
    @discardableResult
    public func planScenes(_ id: Int64) async throws -> [VideoScene] {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let brief = brief(p)
        guard !brief.isEmpty else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        let presenter = await presenterImage() != nil
        var system = presenter ? SceneStudio.system + "\n\n" + SceneStudio.presenterRule : SceneStudio.system
        if let look = await productLook(id) { system += "\n\n" + SceneStudio.productRule(look) }
        let answer = try await gateway.complete(role: .video, system: system,
                                                messages: [.user(SceneStudio.prompt(brief: brief, totalSeconds: p.durationSeconds, aspect: "\(p.aspectWidth):\(p.aspectHeight)", presenter: presenter,
                                                                                    speak: await voiceLanguage(id)))])
        let plan = SceneStudio.parsePlan(answer.text, totalSeconds: p.durationSeconds)
        guard !plan.scenes.isEmpty else { throw AiException(.server, Msg.planUnreadable()) }
        try await saveScenes(id, plan.scenes)
        try await update(id) {
            if $0.voiceoverText.trimmingCharacters(in: .whitespaces).isEmpty { $0.voiceoverText = plan.voiceover }
            if $0.captionText.trimmingCharacters(in: .whitespaces).isEmpty { $0.captionText = plan.caption }
        }
        return plan.scenes
    }

    /// The whole video from one tap: plan the scenes if there are none, generate every missing clip in order, join them with the voice.
    /// Each scene starts from the last frame of the one before it (the first from the presenter photo), so the cuts connect.
    public func generateVideo(_ id: Int64, onStage: @escaping @Sendable (String) -> Void = { _ in }, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        try await shootScenes(id, onStage: onStage, onProgress: { onProgress(5 + $0 * 80 / 100) })
        onStage(localized("Joining the scenes and adding the voice…", "Склеиваю сцены и добавляю голос…", uz: "Sahnalar birlashtirilib, ovoz qo'shilyapti…"))
        try await assembleScenes(id, onProgress: { onProgress(85 + $0 * 15 / 100) })
    }

    private func claudeSwitchedOn(_ id: Int64) async throws -> Bool { try await settings.get(SettingKeys.videoUseClaude(id)) == "1" }

    /// Makes the scene list: Claude writes it when the idea needs that (or `use_claude` is on); otherwise, or when Claude cannot be reached,
    /// the owner's own text becomes the scenes and goes to Kling as it is.
    private func planOrUseIdea(_ id: Int64) async throws {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        let idea = brief(p)
        if SceneStudio.PromptPolicy.needsClaude(idea: idea, useClaude: try await claudeSwitchedOn(id)) {
            do { try await planScenes(id); return }
            catch let e as AiException where !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && e.error != .invalidRequest { /* Claude is down: use the idea */ }
        }
        let scenes = SceneStudio.PromptPolicy.directScenes(idea: idea, totalSeconds: p.durationSeconds)
        guard !scenes.isEmpty else { throw AiException(.invalidRequest, localized("Write your idea first.", "Сначала напишите свою идею.", uz: "Avval g'oyangizni yozing.")) }
        try await saveScenes(id, scenes)
    }

    /// Plans the scenes when there are none and generates every clip still missing, in order. Progress runs 0...100.
    private func shootScenes(_ id: Int64, onStage: @escaping @Sendable (String) -> Void, onProgress: @escaping @Sendable (Int) -> Void) async throws {
        if try await scenes(id).isEmpty {
            onStage(localized("Writing the scenes…", "Пишу сцены…", uz: "Sahnalarni yozyapman…")); onProgress(0)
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

    /// Generates the clip of one scene with the video provider. A scene that already has a clip is generated again only on request.
    public func generateScene(_ id: Int64, sceneId: UUID, onProgress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        guard let p = try await videos.byId(id) else { throw AiException(.invalidRequest, Msg.projectGone()) }
        var all = try await scenes(id)
        guard let index = all.firstIndex(where: { $0.id == sceneId }) else { return }
        let scene = all[index]
        guard !scene.prompt.trimmingCharacters(in: .whitespaces).isEmpty else { throw AiException(.invalidRequest, Msg.approveConceptFirst()) }
        func save(_ change: (inout VideoScene) -> Void) async throws {
            var latest = try await scenes(id)
            if let i = latest.firstIndex(where: { $0.id == sceneId }) { change(&latest[i]); try await saveScenes(id, latest) }
        }
        do {
            let job: VideoJob
            if let pending = scene.pendingJob {
                // Interrupted last time: the provider is still making (and billing) this clip, so wait for that one.
                job = pending.job
            } else {
                // The owner's face and product are appearance references in every scene, never a frame: the presenter is in the whole video,
                // moving, and the photo itself is never shown. A provider that cannot take references opens the clip on the first one instead.
                // Each scene after the first opens on the frame where the one before it is cut, so the cuts connect.
                var references: [VideoReference] = []
                if let face = await presenterImage() {
                    references.append(VideoReference(id: "presenter", role: "the presenter: keep exactly this face, hair, skin, build and clothes", image: face))
                }
                // The product photo goes with every scene: a scene without it gets whatever the model imagines from the product's name.
                if let product = await productImage(id) {
                    references.append(VideoReference(id: "product", role: "the product: keep exactly this shape, proportions, size, colours and label", image: product))
                }
                var reference: ImageInput?
                if index > 0, let previous = all[index - 1].clipMediaId, let clip = try? await media.byId(previous), let lastFrame {
                    reference = await lastFrame(media.absolutePath(clip), Double(all[index - 1].seconds))
                }
                // Scenes written before the look was known still get it, so the product is never left to the model's guess.
                var prompt = scene.prompt
                if let look = await productLook(id), !prompt.contains(look) {
                    prompt += "\n\nThe product, exactly as it really is (this overrides any other description of the product above): " + look
                }
                job = try await gateway.startVideo(role: .video, prompt: prompt, aspectWidth: p.aspectWidth, aspectHeight: p.aspectHeight, seconds: scene.seconds,
                                                   reference: reference, references: references)
                try await save { $0.pendingJob = VideoScene.PendingJob(job) }
            }
            for poll in 0..<Self.maxPolls {
                try await Task.sleep(nanoseconds: pollMillis * 1_000_000)
                onProgress(min(90, poll * 5))
                switch try await gateway.pollVideo(role: .video, job: job, seconds: scene.seconds) {
                case .running: continue
                case .failed(let message):
                    try? await save { $0.pendingJob = nil }
                    throw AiException(.server, message)
                case .finished(let bytes, let mime):
                    let clip = try await media.store(bytes: bytes, kind: .video, mimeType: mime, name: "\(p.title) scene \(index + 1).mp4", source: .sceneClip)
                    try await save { $0.clipMediaId = clip.id; $0.failure = nil; $0.generatedWith = job.label; $0.pendingJob = nil }
                    onProgress(100)
                    all = try await scenes(id)
                    return
                }
            }
            // Out of patience, not failed: the job stays, and the next run waits for it again.
            throw AiException(.server, Msg.videoTimeout(job.jobId))
        } catch let e as AiException {
            try? await save { $0.failure = e.message }
            throw e
        }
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
