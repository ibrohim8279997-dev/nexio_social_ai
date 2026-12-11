import Foundation

/// One shot of an AI video: what to generate, for how long, and the clip once it exists.
public struct VideoScene: Codable, Sendable, Equatable, Identifiable {
    public static let minSeconds = 2, maxSeconds = 10, maxScenes = 12

    public var id = UUID()
    public var prompt: String
    public var seconds: Int
    /// The generated clip in the Media Library; nil until it was generated.
    public var clipMediaId: Int64?
    public var failure: String?
    /// "Provider / Model" that generated the clip; nil for clips made before this was recorded.
    public var generatedWith: String?
    /// The provider's job while the clip is being made. It survives the app being closed, so the next run waits for the same job (already paid
    /// for) instead of starting and paying for a new one.
    public var pendingJob: PendingJob?
    /// The shot as the director wrote it; nil for a scene the owner typed. The prompt above is built from it with the template.
    public var shot: Shot?
    /// What Claude found when it looked at the clip; `.failed` after the retries means the owner should look at it.
    public var check: ShotCheck?
    /// How many times the clip was made (the first try and the automatic retries).
    public var attempts: Int?
    /// "draft" or "final": the quality the clip was made at.
    public var quality: String?
    /// The still generated for this scene and used as the clip's first frame, kept so a final render starts on the same picture.
    public var openingFrameMediaId: Int64?

    public struct PendingJob: Codable, Sendable, Equatable {
        public var jobId: String; public var providerId: Int64; public var modelRowId: Int64; public var expenseId: Int64?; public var label: String
        public init(_ job: VideoJob) { jobId = job.jobId; providerId = job.providerId; modelRowId = job.modelRowId; expenseId = job.expenseId; label = job.label }
        public var job: VideoJob { VideoJob(jobId: jobId, providerId: providerId, modelRowId: modelRowId, expenseId: expenseId, label: label) }
    }

    public init(prompt: String, seconds: Int, clipMediaId: Int64? = nil, failure: String? = nil, generatedWith: String? = nil) {
        self.prompt = prompt; self.seconds = min(max(seconds, Self.minSeconds), Self.maxSeconds); self.clipMediaId = clipMediaId; self.failure = failure; self.generatedWith = generatedWith
    }
}

/// What the local assembler needs to join generated clips into one video.
public struct ClipSpec: Sendable {
    public var clips: [String]
    public var width: Int, height: Int
    public var caption: String
    public var overlays: [TextOverlay]
    public var voiceoverPath: String?
    public var musicPath: String?
    public var voiceVolume: Float, musicVolume: Float
    /// The planned length of each clip. A provider makes only some lengths (5 or 10 seconds, for example), so a longer clip is cut to its
    /// plan and the video stays as long as the owner asked. nil keeps every clip whole.
    public var clipSeconds: [Double]?
    /// Cross-dissolve between clips, seconds; 0 joins them with straight cuts.
    public var transitionSeconds: Double = 0
    /// Frame rate of the joined video; nil keeps the first clip's own (Kling makes 24 fps), so frames are never repeated or dropped.
    public var frameRate: Int?
    /// Bits per pixel per frame of the phone's encodes; nil keeps the renderer's default.
    public var bitsPerPixel: Double?
    /// The music fades in and out over this many seconds and is looped when shorter than the video.
    public var musicFadeSeconds: Double = 0
    public init(clips: [String], width: Int, height: Int, caption: String, overlays: [TextOverlay], voiceoverPath: String?, musicPath: String?, voiceVolume: Float = 1, musicVolume: Float = 0.25) {
        self.clips = clips; self.width = width; self.height = height; self.caption = caption; self.overlays = overlays
        self.voiceoverPath = voiceoverPath; self.musicPath = musicPath; self.voiceVolume = voiceVolume; self.musicVolume = musicVolume
    }
}

public enum SceneStudio {
    public static func key(_ projectId: Int64) -> String { "video_\(projectId)_scenes" }

    public static func encode(_ scenes: [VideoScene]) -> String { VideoTimeline.encode(scenes) }
    public static func decode(_ text: String?) -> [VideoScene] {
        text.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([VideoScene].self, from: $0) } ?? []
    }

    public static func totalSeconds(_ scenes: [VideoScene]) -> Int { scenes.reduce(0) { $0 + $1.seconds } }
    public static func missingClips(_ scenes: [VideoScene]) -> [VideoScene] { scenes.filter { $0.clipMediaId == nil } }

    // MARK: When Claude is needed

    /// Kling gets the owner's own words whenever they are enough. Claude (the screenwriter) is asked only when the idea is too short, too
    /// tangled to send as it is, or the owner switched `use_claude` on. Without Claude, the idea goes to Kling untouched.
    public enum PromptPolicy {
        public static let shortIdea = 80, complexIdea = 700

        public static func needsClaude(idea: String, useClaude: Bool) -> Bool {
            let text = idea.trimmingCharacters(in: .whitespacesAndNewlines)
            return useClaude || text.count < shortIdea || text.count > complexIdea
        }

        /// The idea as it is, in as many scenes as the length needs (up to 10 s each). Several scenes repeat the whole idea and say which part
        /// of it they are, so each clip is a self-contained shot.
        public static func directScenes(idea: String, totalSeconds: Int) -> [VideoScene] {
            let text = idea.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            let total = max(totalSeconds, VideoScene.minSeconds)
            let count = min(max((total + VideoScene.maxSeconds - 1) / VideoScene.maxSeconds, 1), VideoScene.maxScenes)
            return (0..<count).map { i in
                let share = total / count + (i < total % count ? 1 : 0)
                return VideoScene(prompt: count == 1 ? text : "\(text)\n\nThis is part \(i + 1) of \(count) of one continuous video.", seconds: share)
            }
        }
    }

    // MARK: Planning with the Video agent

    /// The look every video must have: a cinema-grade commercial, polished like a film trailer but photorealistic.
    public static let filmStyle = """
    Style: a premium cinema commercial, the kind shown before a feature film. Photorealistic, shot on a cinema camera with anamorphic or fast \
    prime lenses, shallow depth of field, deliberate camera moves (slow push-ins, smooth tracking, crane and gimbal reveals, a few slow-motion hero \
    shots), dramatic motivated lighting with soft haze and lens flares, rich filmic colour grade with one consistent palette. Real skin texture, \
    real fabric, steam, dust and reflections. Confident, natural performances. Never CGI, 3D render, cartoon, plastic skin, over-saturated \
    "AI look", impossible physics, morphing objects, distorted hands or garbled text.
    """

    /// Used when the owner picked a presenter photo: that person hosts every video and reviews the product.
    public static let presenterRule = """
    A presenter hosts the video: the person in the reference photo. They are in every scene, alive and moving: walking in, turning, gesturing, \
    talking to the camera, picking up and showing the product, reacting to it. The photo only tells how they look; never show the photo, a still \
    pose or the plain backdrop it was taken on. Place them in real settings that suit the story. Call them "the presenter" and describe the same \
    face, hair, build and clothes in every scene.
    """

    public static let productLookSystem = """
    You describe a product photo for a video generator that draws products from words. Be exact and physical; a wrong word changes the shape \
    the generator draws. Describe only what the photo shows.
    """

    public static func productLookPrompt(brief: String) -> String {
        """
        The video is about:
        <brief>
        \(brief)
        </brief>
        Describe the product in the photo in English, in 60 to 110 words, as one paragraph: the most precise category word that matches its real \
        shape (for example "slim fitness band", not "smartwatch", when it is a narrow band), the overall shape, proportions (width to length, \
        thickness), real-world size (how wide it is on a wrist, in a hand or on a table), the screen or face shape and how much of the body it \
        fills, strap or parts, colours, materials and finish, and any logo or text. End with one sentence beginning "It is not" that names the \
        wrong shapes a generator is likely to draw instead. Answer with the paragraph only.
        """
    }

    /// Used when the project has a product photo: its exact look is part of the continuity bible.
    public static func productRule(_ look: String) -> String {
        """
        THE PRODUCT, exactly as it really is (from its photo): \(look)
        Copy this description word for word into every scene prompt where the product appears, and never call it by a looser name that suggests \
        another shape or size. Show it at its true scale on the body or in the hand.
        """
    }

    public static let system = """
    You are the Video agent of NEXIO SOCIAL AI. You are a screenwriter and director of short commercial films for an AI video generator. \
    You think like a filmmaker: the video is one story with a hook, a development and a payoff, and it sells the product or service without \
    feeling like an ad. The shots follow each other like a real edited film, with matching characters, wardrobe, location, time of day, \
    light, colour grade, product appearance and screen direction, so that each cut feels natural.

    First fix one continuity bible: who appears (age, face, hair, clothes), where it happens, the time of day and weather, the colour palette \
    and look, and exactly how the product looks. Then write each scene prompt as one continuous shot on its own: shot size and lens, subject \
    and action, setting, camera movement, light and mood, in plain visual language. The generator remembers nothing between scenes, so copy \
    the relevant continuity details word for word into every scene prompt. Each scene must start from where the previous one ended (the same \
    place, light and character position, or a clearly motivated cut), and the last scene must close the story with the product and a calm, \
    confident end frame. No text overlays or logos drawn in the prompts.

    \(filmStyle)
    """

    public static func prompt(brief: String, totalSeconds: Int, aspect: String, presenter: Bool = false, speak: String = voiceLanguage) -> String {
        """
        Video goal and script:
        <brief>
        \(brief)
        </brief>
        Total length about \(totalSeconds) seconds, format \(aspect).
        \(presenter ? presenterRule : "")

        Split it into at most \(VideoScene.maxScenes) scenes of \(VideoScene.minSeconds) to \(VideoScene.maxSeconds) seconds each that together fit the total length.
        Order them as a film: an opening hook in the first seconds, the story, then the product payoff. Every scene prompt must begin with the \
        same continuity details (people, wardrobe, location, light, colour grade, product) and end with how the shot ends, so the next scene continues from it.
        Also write the voiceover the presenter or narrator says, in \(speak), \(voiceWords(totalSeconds)), natural spoken language that fits the scenes, \
        and a short on-screen caption in \(textLanguage).
        Answer with JSON only: {"scenes":[{"prompt":"...","seconds":5}],"voiceover":"...","caption":"..."}
        """
    }

    /// How much to say so the voice lasts the whole video: about two words a second, the pace of the phone's calm voice. A range, not a
    /// ceiling, so the text is not written much shorter than the video (the voice would then stop halfway).
    public static func voiceWords(_ seconds: Int) -> String {
        let words = max(seconds * 2, 6)
        return "between \(words * 85 / 100) and \(words) words, enough to be spoken over the whole \(seconds) seconds"
    }

    /// Everything written for the viewer follows the app language. The voiceover is the exception where the phone has no voice for the language
    /// (Uzbek): it is then written in Russian, which the free voice of the phone reads.
    public static var textLanguage: String { localized("English", "Russian", uz: "Uzbek") }
    public static var voiceLanguage: String { AppLanguage.code == "en" ? "English" : "Russian" }

    /// The scenes plus the voiceover and caption the agent wrote for them.
    public struct Plan: Sendable { public var scenes: [VideoScene]; public var voiceover: String; public var caption: String }

    public static func parsePlan(_ text: String, totalSeconds: Int) -> Plan {
        let root = LenientJson.parse(text) as? [String: Any]
        func clean(_ key: String) -> String { (root?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        return Plan(scenes: parse(text, totalSeconds: totalSeconds), voiceover: clean("voiceover"), caption: clean("caption"))
    }

    // MARK: Asking the owner when the idea is too thin

    /// One multiple-choice question; the owner may also type their own answer.
    public struct Question: Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var text: String
        public var options: [String]
        public init(text: String, options: [String]) { self.text = text; self.options = options }
    }

    public static let maxQuestions = 4

    public static let clarifySystem = """
    You are the screenwriter of NEXIO SOCIAL AI. Before writing a commercial film you decide whether the owner's idea is enough to write it. \
    It is enough when you know what is being shown or sold, for whom, and the main message. If it is too short, vague or unclear, you ask a few \
    short questions, as a quick multiple-choice test, and nothing else. Never ask what you can sensibly decide yourself.
    """

    public static func clarifyPrompt(idea: String, presenter: Bool) -> String {
        """
        Owner's idea:
        <idea>
        \(idea)
        </idea>
        \(presenter ? "A presenter from the owner's photo will host the video as a review." : "")
        Write the questions in \(localized("English", "Russian", uz: "Uzbek")). Ask at most \(maxQuestions) questions, each with 2 to 4 short answer options.
        Answer with JSON only. Enough information: {"enough":true}. Not enough: {"enough":false,"questions":[{"question":"...","options":["...","..."]}]}
        """
    }

    /// Empty when the idea is enough, or when the answer cannot be read (the video is then written from the idea as it is).
    public static func parseQuestions(_ text: String) -> [Question] {
        guard let root = LenientJson.parse(text) as? [String: Any], (root["enough"] as? Bool) == false, let list = root["questions"] as? [Any] else { return [] }
        return list.prefix(maxQuestions).compactMap { item in
            guard let o = item as? [String: Any], let q = (o["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return nil }
            let options = ((o["options"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return Question(text: q, options: Array(options.prefix(4)))
        }
    }

    /// Cleans what the agent returned: bad entries dropped, lengths clamped, and the total squeezed to the requested length.
    public static func parse(_ text: String, totalSeconds: Int) -> [VideoScene] {
        guard let root = LenientJson.parse(text) as? [String: Any], let list = root["scenes"] as? [Any] else { return [] }
        var scenes: [VideoScene] = list.prefix(VideoScene.maxScenes).compactMap { item in
            guard let o = item as? [String: Any], let p = (o["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
            let seconds = (o["seconds"] as? NSNumber)?.intValue ?? Int((o["seconds"] as? String) ?? "") ?? 5
            return VideoScene(prompt: p, seconds: seconds)
        }
        // Over the total: shorten the longest scenes first, never below the minimum.
        while totalSeconds >= VideoScene.minSeconds, SceneStudio.totalSeconds(scenes) > totalSeconds,
              let i = scenes.indices.filter({ scenes[$0].seconds > VideoScene.minSeconds }).max(by: { scenes[$0].seconds < scenes[$1].seconds }) {
            scenes[i].seconds -= 1
        }
        return scenes
    }
}
