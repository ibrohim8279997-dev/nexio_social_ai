import Foundation

// MARK: - Settings of the Kling studio

/// Everything that decides how a Kling video is made. The defaults are here; the app reads `KlingConfig.json` and `KlingPromptTemplate.txt`
/// from its resources and any value written there wins, so the owner can tune them without touching code. No key lives here: the Kling API
/// key stays in the Keychain (API Manager).
public struct KlingStudioConfig: Codable, Sendable, Equatable {
    /// Resolution of the preview clips (cheaper) and of the final render. Kling 3.0: "720p", "1080p", "4k".
    public var draftResolution = "720p"
    public var finalResolution = "1080p"
    /// The studio first makes a cheaper preview; the final render is made after the owner approves it. Off: every video is final at once.
    public var draftPreview = true
    /// Kling 3.0's own endpoints take only frames; a clip with Elements or references goes to this Omni model.
    public var omniModel = "kling-3.0-omni"
    /// Kling Image model for the generated first frame of a scene, and its resolution ("1k" or "2k").
    public var imageModel = "kling-3.0"
    public var imageResolution = "2k"
    /// "off": the clips are silent and the voiceover and music are laid on the phone without breaks. "native": Kling's own sound.
    public var audio = "off"
    /// The presenter and the product go to Kling as Elements built from their photos. Off: the photos go as `refer_image`.
    public var useElements = true
    /// When a new still of the scene is made first and used as the clip's first frame: "presenter" (shots with the presenter that do
    /// not continue the shot before), "always" (every such shot), "never".
    public var openingFrame = "presenter"
    /// Real photos of the product sent as its reference.
    public var minProductPhotos = 2
    public var maxProductPhotos = 4
    /// Length of one shot.
    public var shotMinSeconds = 3
    public var shotMaxSeconds = 6
    /// After a clip is made, Claude looks at a few of its frames next to the product and face photos.
    public var qcEnabled = true
    public var qcFramesPerShot = 4
    /// A clip that fails the check is made again at most this many times, then marked for the owner.
    public var qcMaxRetries = 2
    /// Soft cross-dissolve between shots, seconds. 0: straight cuts.
    public var transitionSeconds = 0.35
    /// Frame rate of the joined video; 0 keeps the clips' own (Kling makes 24 fps).
    public var outputFrameRate = 0
    /// Picture quality of every encode on the phone, bits per pixel per frame (0.18 at 1080x1920, 24 fps is about 9 Mbit/s).
    public var bitsPerPixel = 0.18
    /// Music fades in and out over this many seconds; the voice is never cut mid-word.
    public var musicFadeSeconds = 1.5
    /// Pieces of every shot prompt (see the template).
    public var style = "glossy premium tech-product commercial, vertical 9:16, hyper-detailed hero shot, dramatic studio lighting, rich saturated colour with one accent, crisp macro detail, smooth dynamic camera move, clean empty space for titles"
    public var negative = "deformed product, changed shape, wrong logo, warped text, drawn text, captions, subtitles, letters, numbers, morphing, extra limbs, distorted face, flicker, low quality, watermark, cluttered background"
    public var productMotionRule = "The product itself stays still and keeps its exact shape, size, colours, logo and text; only the camera moves around it."
    /// The template of every shot prompt. Placeholders: {subject} {action} {camera} {lens} {light} {environment} {grade} {mood}
    /// {product_rule} {style} {negative}.
    public var promptTemplate = KlingStudioConfig.defaultTemplate
    /// When Claude cannot be reached, stop with an error (false) instead of sending the owner's raw idea to Kling (true).
    public var allowRawIdeaFallback = false

    public static let defaultTemplate = "{subject}. {action}. Camera: {camera}, {lens}. Light: {light}. Setting: {environment}. Colour grade: {grade}, mood: {mood}. {product_rule} Style: {style}. Avoid: {negative}."

    public init() {}

    /// Every key is optional, so a config file with only a few values keeps the defaults for the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var d = KlingStudioConfig()
        func v<T: Decodable>(_ key: CodingKeys, _ current: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? current }
        d.draftResolution = try v(.draftResolution, d.draftResolution)
        d.finalResolution = try v(.finalResolution, d.finalResolution)
        d.draftPreview = try v(.draftPreview, d.draftPreview)
        d.omniModel = try v(.omniModel, d.omniModel)
        d.imageModel = try v(.imageModel, d.imageModel)
        d.imageResolution = try v(.imageResolution, d.imageResolution)
        d.audio = try v(.audio, d.audio)
        d.useElements = try v(.useElements, d.useElements)
        d.openingFrame = try v(.openingFrame, d.openingFrame)
        d.minProductPhotos = try v(.minProductPhotos, d.minProductPhotos)
        d.maxProductPhotos = try v(.maxProductPhotos, d.maxProductPhotos)
        d.shotMinSeconds = try v(.shotMinSeconds, d.shotMinSeconds)
        d.shotMaxSeconds = try v(.shotMaxSeconds, d.shotMaxSeconds)
        d.qcEnabled = try v(.qcEnabled, d.qcEnabled)
        d.qcFramesPerShot = try v(.qcFramesPerShot, d.qcFramesPerShot)
        d.qcMaxRetries = try v(.qcMaxRetries, d.qcMaxRetries)
        d.transitionSeconds = try v(.transitionSeconds, d.transitionSeconds)
        d.outputFrameRate = try v(.outputFrameRate, d.outputFrameRate)
        d.bitsPerPixel = try v(.bitsPerPixel, d.bitsPerPixel)
        d.musicFadeSeconds = try v(.musicFadeSeconds, d.musicFadeSeconds)
        d.style = try v(.style, d.style)
        d.negative = try v(.negative, d.negative)
        d.productMotionRule = try v(.productMotionRule, d.productMotionRule)
        d.promptTemplate = try v(.promptTemplate, d.promptTemplate)
        d.allowRawIdeaFallback = try v(.allowRawIdeaFallback, d.allowRawIdeaFallback)
        // Values Kling cannot take are brought back into range instead of failing at the first clip.
        d.minProductPhotos = min(max(d.minProductPhotos, 1), 4)
        d.maxProductPhotos = min(max(d.maxProductPhotos, d.minProductPhotos), 4)
        d.shotMinSeconds = min(max(d.shotMinSeconds, 3), VideoScene.maxSeconds)
        d.shotMaxSeconds = min(max(d.shotMaxSeconds, d.shotMinSeconds), VideoScene.maxSeconds)
        d.qcMaxRetries = min(max(d.qcMaxRetries, 0), 5)
        d.qcFramesPerShot = min(max(d.qcFramesPerShot, 1), 6)
        d.transitionSeconds = min(max(d.transitionSeconds, 0), 1)
        self = d
    }

    /// Reads the JSON of the config file; nil or unreadable text keeps the defaults. A non-empty template text replaces the template.
    public static func load(json: Data?, template: String?) -> KlingStudioConfig {
        var config = json.flatMap { try? JSONDecoder().decode(KlingStudioConfig.self, from: $0) } ?? KlingStudioConfig()
        if let t = template?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            // Lines starting with # are comments for the person editing the file.
            let body = t.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { config.promptTemplate = body }
        }
        return config
    }

    public func resolution(_ quality: RenderQuality) -> String { quality == .draft ? draftResolution : finalResolution }
}

/// Preview clips are made cheaper; the final render uses the best resolution.
public enum RenderQuality: String, Codable, Sendable { case draft, final }

// MARK: - The shot list

/// One shot as the director wrote it. The prompt sent to Kling is built from these fields with the template.
public struct Shot: Codable, Sendable, Equatable {
    public var seconds: Int
    /// Who or what from the references is in the shot: "presenter", "product".
    public var uses: [String]
    public var subject: String
    public var action: String
    public var camera: String
    public var lens: String
    public var light: String
    public var environment: String
    public var grade: String
    public var mood: String
    public var negative: String
    /// The shot opens on the last frame of the shot before it (a continuous move), instead of a fresh camera set-up.
    public var continuesPrevious: Bool
    /// The warehouse product (its UUID) the shot shows; nil when it shows none.
    public var productId: String?
    /// The headline the phone writes over this shot, the word of it to colour, and the spoken line shown as a subtitle.
    public var title: String?
    public var highlight: String?
    public var subtitle: String?
    /// Up to two short feature tags drawn as labels, and the price label of the last shot.
    public var labels: [String]?
    public var price: String?

    public init(seconds: Int, uses: [String] = [], subject: String, action: String, camera: String = "", lens: String = "", light: String = "", environment: String = "",
                grade: String = "", mood: String = "", negative: String = "", continuesPrevious: Bool = false, productId: String? = nil) {
        self.seconds = seconds; self.uses = uses; self.subject = subject; self.action = action; self.camera = camera; self.lens = lens; self.light = light
        self.environment = environment; self.grade = grade; self.mood = mood; self.negative = negative; self.continuesPrevious = continuesPrevious; self.productId = productId
    }

    public var hasPresenter: Bool { uses.contains(KlingPrompt.presenterTag) }
    public var hasProduct: Bool { uses.contains(KlingPrompt.productTag) }
}

/// What Claude said about a clip after looking at its frames.
public struct ShotCheck: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable { case passed, failed, notChecked = "not_checked" }
    public var verdict: Verdict
    public var issues: [String]
    public init(verdict: Verdict, issues: [String] = []) { self.verdict = verdict; self.issues = issues }
}

public enum KlingPrompt {
    /// The names the prompt uses for the references: `@presenter`, `@product`. Neither is part of the other, as Kling asks.
    public static let presenterTag = "presenter", productTag = "product"

    /// The prompt of one shot, from the template. Empty fields get a neutral value so the sentence still reads.
    public static func render(_ shot: Shot, config: KlingStudioConfig, productName: String? = nil, productLook: String? = nil) -> String {
        var subject = shot.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        // The references are named with @, so Kling ties them to the Elements; a shot that uses one but does not name it gets the name.
        if shot.hasPresenter && !subject.contains("@\(presenterTag)") && !shot.action.contains("@\(presenterTag)") { subject = "@\(presenterTag) " + subject }
        if shot.hasProduct && !subject.contains("@\(productTag)") && !shot.action.contains("@\(productTag)") {
            subject += (subject.isEmpty ? "" : " with ") + "@\(productTag)"
        }
        if shot.hasProduct, let name = productName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { subject += " (@\(productTag) is the \(name))" }
        let productOnly = shot.hasProduct && !shot.hasPresenter
        let negatives = mergeNegatives(shot.negative, config.negative)
        func or(_ value: String, _ fallback: String) -> String {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return v.isEmpty ? fallback : v
        }
        let values: [String: String] = [
            "subject": or(subject, "the scene"),
            "action": or(shot.action, "a slow, deliberate moment"),
            "camera": or(shot.camera, productOnly ? "slow orbit around the subject" : "slow cinematic push-in"),
            "lens": or(shot.lens, productOnly ? "100mm macro lens" : "35mm lens"),
            "light": or(shot.light, "soft key light with a gentle rim light"),
            "environment": or(shot.environment, "a clean premium set"),
            "grade": or(shot.grade, "rich filmic grade with natural skin tones"),
            "mood": or(shot.mood, "confident and premium"),
            "product_rule": shot.hasProduct ? config.productMotionRule : "",
            "style": config.style,
            "negative": negatives,
        ]
        var text = config.promptTemplate
        for (key, value) in values { text = text.replacingOccurrences(of: "{\(key)}", with: value) }
        text = text.replacingOccurrences(of: "  ", with: " ").replacingOccurrences(of: " .", with: ".").trimmingCharacters(in: .whitespacesAndNewlines)
        // The exact look of the product, from its photo, while the prompt stays inside Kling's recommended 2500 characters.
        if shot.hasProduct, let look = productLook?.trimmingCharacters(in: .whitespacesAndNewlines), !look.isEmpty {
            let withLook = text + " @\(productTag) exactly: " + String(look.prefix(700))
            if withLook.count <= 2500 { text = withLook }
        }
        return String(text.prefix(3000))
    }

    /// The shot's own negatives first, then the studio's, each once.
    static func mergeNegatives(_ own: String, _ base: String) -> String {
        var seen = Set<String>(), out: [String] = []
        for part in (own + "," + base).split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !p.isEmpty, seen.insert(p.lowercased()).inserted { out.append(p) }
        }
        return out.joined(separator: ", ")
    }

    /// The prompt of the still that opens a shot: the first moment of the shot as a photograph, with the same people, product and look.
    public static func openingFrame(_ shot: Shot, config: KlingStudioConfig, productName: String? = nil) -> String {
        var s = shot
        s.action = "the very first moment of this shot: " + (shot.action.isEmpty ? "the subject in place" : shot.action)
        let base = render(s, config: config, productName: productName)
        return "A single photorealistic film still, the first frame of a commercial shot. \(base) It is a new photograph of this scene, not a copy of any reference photo: never a plain studio backdrop, never the pose of a reference photo."
    }
}

// MARK: - The director (Claude)

public enum KlingDirector {
    public static let system = """
    You are the director of fast, glossy social-media product commercials (Instagram Reels, TikTok, YouTube Shorts) for electronics and \
    lifestyle products, writing the shot list that an AI camera (Kling 3.0) films. The reference look is the best tech-brand vertical ads: \
    hyper-detailed hero shots of the product, macro close-ups, glowing cut-away views that show how a feature works, quick hands-on \
    demonstrations, and a confident final hero shot. Every shot is one continuous camera set-up of 3 to 6 seconds with one clear action \
    that shows one thing about the product, a deliberate camera move, a named lens, dramatic light, a defined set, colour grade and mood.

    FILM STRUCTURE. Shot 1 is the hook, a striking image or a person using the product in a real place, in the first two seconds. Then one \
    shot per selling point (four or five of them), each showing that feature visibly: a macro of the detail, a cut-away or x-ray style view \
    of the technology inside, the product doing its job (water beading, dust being sucked in, light, sound, a screen working), or a hand \
    using it. The last shot is a calm, beautiful hero shot of the product on a clean background. The pace is quick: the picture changes \
    every 3 to 6 seconds, never a slow wandering shot.

    LEAVE ROOM FOR TITLES. The phone adds the big headlines, subtitles and the brand logo on top of your footage afterwards. So compose \
    every shot with the subject in the middle and clean, uncluttered space in the upper third or lower third of the vertical frame, and \
    never draw any text, numbers, captions, subtitles or logos yourself.

    LOOK. Premium advertising polish: rich saturated colour with one strong accent (deep cobalt blue with orange or gold, teal and amber, \
    soft peach and cream), gradient studio backdrops or real, well-lit lifestyle interiors, glossy reflections, sharp macro detail, \
    glowing particles, light streaks and water or dust in the air where the feature needs them. The product may be shown as a flawless \
    hyper-real render-quality hero. People look natural and are shot in real homes, streets and offices.

    ONE LOOK FOR THE WHOLE FILM. First fix a style bible: time of day, location family, palette, colour grade, lens family and lighting style. \
    Every shot repeats it word for word in its own fields, because the camera remembers nothing between shots.

    REFERENCES. "@presenter" is the person from the owner's photos (a Kling Element built from them): write "@presenter" in the subject of \
    every shot where they appear and describe what they do, never what the reference photo looks like. "@product" is the product (a Kling \
    Element built from its real photos): write "@product" where it appears. Never describe a reference photo, its plain backdrop or its pose; \
    the presenter is always in a real place, moving naturally.

    PRODUCT SHOTS. In a shot that shows the product on its own, the product stands still and keeps its exact shape, size, colours, logo and \
    text; only the camera moves: orbit, slow push-in, parallax slide past foreground elements, macro slide along a detail, rack focus. Never \
    ask the product to rotate, transform, float or assemble itself. When the presenter holds or wears it, the hands and the product move \
    naturally and slowly, with the product clearly readable.

    CAMERA AND LIGHT VOCABULARY. Lenses: 24mm (wide establishing), 35mm (natural), 50mm (medium), 85mm (portrait close-up), 100mm macro \
    (details). Light: softbox key, rim light, golden hour, studio high-key, practical lights, soft haze. Moves: dolly push-in, pull-back, \
    orbit, crane up, gimbal follow, parallax, macro slide. Use them precisely.

    WRITE FOR THE CAMERA. All shot fields are in English, concrete and visual, present tense, no camera jargon the frame cannot show, no \
    text or captions drawn in the image, no cuts inside a shot, no negations in the positive fields (put what must not happen in "negative").
    """

    /// The task: the brief, the length, who is in it, and the JSON to answer with.
    public static func prompt(brief: String, totalSeconds: Int, aspect: String, presenter: Bool, product: (id: String, name: String, look: String?)?,
                              config: KlingStudioConfig, speak: String, captionLanguage: String, style: VideoStyle = .default) -> String {
        let shots = max(1, Int((Double(totalSeconds) / Double(max(config.shotMaxSeconds, 1))).rounded(.up)))
        var cast: [String] = []
        if presenter { cast.append("@presenter: the brand's presenter, appears in the shots where a person is needed.") }
        if let product {
            cast.append("@product: \(product.name) (product ID \(product.id)). Put \"product_id\": \"\(product.id)\" on every shot that shows it."
                        + (product.look.map { " Its exact look, from its photos: \($0)" } ?? ""))
        }
        return """
        Brief from the owner:
        <brief>
        \(brief)
        </brief>
        Length: \(totalSeconds) seconds in total, format \(aspect). Write \(shots) to \(shots + 1) shots of \(config.shotMinSeconds) to \(config.shotMaxSeconds) seconds each; their seconds must add up to exactly \(totalSeconds).
        \(style.direction)
        References available:
        \(cast.isEmpty ? "none: describe people and objects fully in every shot." : cast.joined(separator: "\n"))

        Order the shots as: hook, then one shot per selling point of the brief (show the feature, do not just show the product), then a final hero shot. Write the voiceover in \(speak), \(SceneStudio.voiceWords(totalSeconds)), as short punchy sentences, one per shot, in the energetic voice of a tech-ad narrator, naming each feature and its benefit; and a short on-screen caption in \(captionLanguage).
        Every shot also carries the text the phone writes over it, in \(captionLanguage): "title" is a bold headline of at most 4 words naming the \
        feature this shot shows (the last shot: the product name or a call to action); "highlight" is the one or two words of the title that matter most \
        (they are painted in the accent colour, copy them exactly from the title); "subtitle" is the line the narrator says during this shot, at most 8 words.\(style.usesLabels ? """

        This style also uses infographic labels: "labels" holds one or two very short tags (at most 3 words, in \(captionLanguage)) naming a spec shown in that shot, for example "4 MICROPHONES". Leave "labels" out of the hook and the last shot. Put "price" (for example "$235") only on the last shot, and only when the brief names a price.
        """ : "")

        Answer with JSON only:
        {"style_bible":"...","shots":[{"seconds":6,"uses":["presenter","product"],"product_id":"...","subject":"@presenter ...","action":"...","camera":"slow dolly push-in","lens":"85mm","light":"...","environment":"...","grade":"...","mood":"...","negative":"...","continues_previous":false,"title":"NOISE CANCELLING","highlight":"NOISE","subtitle":"Four microphones silence the street."\(style.usesLabels ? ",\"labels\":[\"4 MICROPHONES\",\"QN1 CHIP\"],\"price\":\"$235\"" : "")}],"voiceover":"...","caption":"..."}
        """
    }

    public struct Plan: Sendable { public var scenes: [VideoScene]; public var voiceover: String; public var caption: String; public var styleBible: String }

    /// Reads Claude's shot list. A shot that shows a product but names another product's ID is refused, so a wrong product can never be filmed.
    public static func parse(_ text: String, totalSeconds: Int, config: KlingStudioConfig, productId: String?, productName: String?, productLook: String?) throws -> Plan? {
        guard let root = LenientJson.parse(text) as? [String: Any], let list = root["shots"] as? [Any] else { return nil }
        func str(_ o: [String: Any], _ k: String) -> String { ((o[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func setTexts(_ shot: inout Shot, _ o: [String: Any]) {
            let t = str(o, "title"), h = str(o, "highlight"), sub = str(o, "subtitle")
            shot.title = t.isEmpty ? nil : t; shot.highlight = h.isEmpty ? nil : h; shot.subtitle = sub.isEmpty ? nil : sub
            let tags = ((o["labels"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            shot.labels = tags.isEmpty ? nil : Array(tags.prefix(2).map { String($0.prefix(28)) })
            let p = str(o, "price"); shot.price = p.isEmpty ? nil : String(p.prefix(32))
        }
        var shots: [Shot] = []
        for item in list.prefix(VideoScene.maxScenes) {
            guard let o = item as? [String: Any] else { continue }
            let subject = str(o, "subject"), action = str(o, "action")
            guard !(subject.isEmpty && action.isEmpty) else { continue }
            let seconds = (o["seconds"] as? NSNumber)?.intValue ?? Int(str(o, "seconds")) ?? config.shotMinSeconds
            var uses = ((o["uses"] as? [Any]) ?? []).compactMap { ($0 as? String)?.lowercased().trimmingCharacters(in: .whitespaces) }
                .filter { $0 == KlingPrompt.presenterTag || $0 == KlingPrompt.productTag }
            if (subject + action).contains("@\(KlingPrompt.presenterTag)") && !uses.contains(KlingPrompt.presenterTag) { uses.append(KlingPrompt.presenterTag) }
            if (subject + action).contains("@\(KlingPrompt.productTag)") && !uses.contains(KlingPrompt.productTag) { uses.append(KlingPrompt.productTag) }
            var shotProduct: String? = nil
            if uses.contains(KlingPrompt.productTag) {
                let named = str(o, "product_id")
                guard let productId else {
                    // No product was chosen for this video: nothing can stand in for it.
                    uses.removeAll { $0 == KlingPrompt.productTag }
                    shots.append(Shot(seconds: seconds, uses: uses, subject: subject.replacingOccurrences(of: "@\(KlingPrompt.productTag)", with: "the product"),
                                      action: action.replacingOccurrences(of: "@\(KlingPrompt.productTag)", with: "the product"), camera: str(o, "camera"), lens: str(o, "lens"),
                                      light: str(o, "light"), environment: str(o, "environment"), grade: str(o, "grade"), mood: str(o, "mood"), negative: str(o, "negative"),
                                      continuesPrevious: (o["continues_previous"] as? Bool) ?? false))
                    setTexts(&shots[shots.count - 1], o)
                    continue
                }
                if !named.isEmpty && named.lowercased() != productId.lowercased() {
                    throw AiException(.invalidRequest, localized("The shot list names product \(named), but this video is about product \(productId). Nothing was sent to Kling.",
                                                                 "В шот-листе указан товар \(named), а видео про товар \(productId). В Kling ничего не отправлено.",
                                                                 uz: "Shot-listda \(named) tovari ko'rsatilgan, video esa \(productId) tovari haqida. Kling'ga hech narsa yuborilmadi."))
                }
                shotProduct = productId
            }
            shots.append(Shot(seconds: seconds, uses: uses, subject: subject, action: action, camera: str(o, "camera"), lens: str(o, "lens"), light: str(o, "light"),
                              environment: str(o, "environment"), grade: str(o, "grade"), mood: str(o, "mood"), negative: str(o, "negative"),
                              continuesPrevious: (o["continues_previous"] as? Bool) ?? false, productId: shotProduct))
            setTexts(&shots[shots.count - 1], o)
        }
        guard !shots.isEmpty else { return nil }
        shots[0].continuesPrevious = false
        let lengths = fit(shots.map(\.seconds), total: totalSeconds, config: config)
        let scenes = zip(shots, lengths).map { shot, seconds -> VideoScene in
            var s = shot; s.seconds = seconds
            var scene = VideoScene(prompt: KlingPrompt.render(s, config: config, productName: productName, productLook: productLook), seconds: seconds)
            scene.shot = s
            return scene
        }
        return Plan(scenes: scenes, voiceover: str(root, "voiceover"), caption: str(root, "caption"), styleBible: str(root, "style_bible"))
    }

    /// The headline and the subtitle of every shot as text layers on the video's own timeline. Each clip starts a little before the end of the
    /// one before it (the cross-dissolve), so the start of shot i is the sum of the earlier lengths minus one dissolve per cut.
    public static func overlays(for scenes: [VideoScene], transitionSeconds: Double, style: VideoStyle = .default) -> [TextOverlay] {
        let look = style.titleLook
        var out: [TextOverlay] = []
        var cursor = 0.0
        for (i, scene) in scenes.enumerated() {
            let start = max(cursor - (i > 0 ? transitionSeconds : 0), 0), end = start + Double(scene.seconds)
            cursor = start + Double(scene.seconds)
            guard let shot = scene.shot else { continue }
            if let title = shot.title, !title.isEmpty {
                out.append(TextOverlay(text: title, start: start + 0.15, end: end - 0.1, position: .top, look: .headline, highlight: shot.highlight,
                                       textHex: look.text, accentHex: look.accent, uppercase: look.uppercase))
            }
            for (n, tag) in (shot.labels ?? []).enumerated() where style.usesLabels {
                out.append(TextOverlay(text: tag, start: start + 0.5 + Double(n) * 0.25, end: end - 0.1, position: .center, look: .chip, textHex: "#FFFFFF", accentHex: look.chip, slot: n))
            }
            if let price = shot.price, !price.isEmpty, style.usesLabels {
                out.append(TextOverlay(text: price, start: start + 0.6, end: end, position: .center, look: .chip, textHex: "#FFFFFF", accentHex: "#E5262A", slot: 9))
            }
            if let line = shot.subtitle, !line.isEmpty {
                out.append(TextOverlay(text: line, start: start + 0.3, end: end - 0.1, position: .bottom, look: .subtitle, highlight: shot.highlight,
                                       textHex: look.text, accentHex: look.accent, uppercase: false))
            }
        }
        return out
    }

    /// Shot lengths inside the studio's range that add up to the video's length (as near as the range allows).
    static func fit(_ asked: [Int], total: Int, config: KlingStudioConfig) -> [Int] {
        let low = min(config.shotMinSeconds, max(total, 3)), high = config.shotMaxSeconds
        var out = asked.map { min(max($0, low), high) }
        var sum = out.reduce(0, +)
        while sum > total, let i = out.indices.filter({ out[$0] > low }).max(by: { out[$0] < out[$1] }) { out[i] -= 1; sum -= 1 }
        while sum < total, let i = out.indices.filter({ out[$0] < high }).min(by: { out[$0] < out[$1] }) { out[i] += 1; sum += 1 }
        return out
    }

    // MARK: Checking a clip

    public static let checkSystem = """
    You are the quality controller of a premium commercial. You compare frames of a generated clip with the real reference photos and decide \
    whether the clip can be used. You are strict about the product and the face, and you ignore taste.
    """

    public static func checkPrompt(shot: Shot?, productName: String?, productImages: Int, presenterImages: Int, frames: Int) -> String {
        var order: [String] = []
        if productImages > 0 { order.append("\(productImages) real photo(s) of the product \(productName.map { "\"\($0)\"" } ?? "")") }
        if presenterImages > 0 { order.append("\(presenterImages) real photo(s) of the presenter") }
        order.append("\(frames) frame(s) of the generated clip, in time order")
        return """
        The images, in order: \(order.joined(separator: ", then ")).
        The shot was meant to show: \(shot.map { "\($0.subject). \($0.action)" } ?? "see the frames").
        Fail the clip if any of these is true:
        - the product is not the same product as in its photos (shape, proportions, size, colour, screen, strap, logo or printed text differ, or it morphs between frames);
        - the presenter's face differs from their photos or is distorted, or there are extra or broken limbs or fingers;
        - a reference photo itself appears in the clip: a frozen figure on a plain backdrop, the exact pose and framing of a reference photo;
        - text or logos are warped, the picture flickers or melts, or there is a watermark.
        Answer with JSON only: {"pass":true,"issues":[]} or {"pass":false,"issues":["short, concrete problem", "..."]}
        """
    }

    /// nil when the answer cannot be read; the clip is then kept as not checked, never failed by a misunderstanding.
    public static func parseCheck(_ text: String) -> ShotCheck? {
        guard let root = LenientJson.parse(text) as? [String: Any], let pass = root["pass"] as? Bool else { return nil }
        let issues = ((root["issues"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return ShotCheck(verdict: pass ? .passed : .failed, issues: Array(issues.prefix(6)))
    }
}

// MARK: - Tools that need the phone's image code

/// Picture work the pipeline needs and only the app can do (UIKit, AVFoundation). Nil in tests that do not need it.
public protocol VideoMediaTools: Sendable {
    /// `count` frames spread over the first `seconds` of a clip, as small JPEGs.
    func frames(ofVideoAt path: String, count: Int, upTo seconds: Double) async -> [ImageInput]
    /// The person's photo prepared for a Kling Element: a head-and-shoulders close-up first, then the whole figure on a neutral ground.
    /// Never padded to the video's shape, so it cannot pass for a frame.
    func personReferences(at path: String) throws -> [ImageInput]
    /// A product photo prepared as a reference: upright, at least 300 px, within Kling's 1:2.5 to 2.5:1.
    func productReference(at path: String) throws -> ImageInput
    /// True when two pictures are the same image (an uploaded photo coming back as a frame).
    func looksAlike(_ a: Data, _ b: Data) -> Bool
}

// MARK: - The log of one video

public struct RenderLogFile: Codable, Sendable, Equatable {
    public var role: String; public var mediaId: Int64; public var name: String; public var sha256: String
    public init(role: String, mediaId: Int64, name: String, sha256: String) { self.role = role; self.mediaId = mediaId; self.name = name; self.sha256 = sha256 }
}

/// One attempt at one shot: what was sent to Kling and what came of it.
public struct RenderLogEntry: Codable, Sendable, Equatable {
    public var at: Int64
    public var scene: Int
    public var attempt: Int
    public var quality: String
    public var productId: String?
    public var productName: String?
    public var references: [RenderLogFile]
    public var elements: [VideoElement]
    /// "none", "generated still (media N)" or "previous shot's last frame".
    public var firstFrame: String
    public var prompt: String
    public var kling: [String: String]
    public var jobId: String?
    public var check: ShotCheck?
    public var error: String?
    public init(at: Int64, scene: Int, attempt: Int, quality: String, productId: String?, productName: String?, references: [RenderLogFile], elements: [VideoElement],
                firstFrame: String, prompt: String, kling: [String: String], jobId: String? = nil, check: ShotCheck? = nil, error: String? = nil) {
        self.at = at; self.scene = scene; self.attempt = attempt; self.quality = quality; self.productId = productId; self.productName = productName
        self.references = references; self.elements = elements; self.firstFrame = firstFrame; self.prompt = prompt; self.kling = kling
        self.jobId = jobId; self.check = check; self.error = error
    }
}

public struct RenderLog: Codable, Sendable, Equatable {
    public var projectId: Int64
    public var shotList: String?
    public var styleBible: String?
    public var entries: [RenderLogEntry] = []
    public init(projectId: Int64) { self.projectId = projectId }

    public static func key(_ projectId: Int64) -> String { "video_\(projectId)_render_log" }
    public static let maxEntries = 120

    /// Readable JSON, for the owner to copy or share.
    public func pretty() -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
