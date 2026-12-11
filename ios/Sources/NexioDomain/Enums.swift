import Foundation

/// Raw values equal the Android enum names, so data written by either app reads in the other.

public enum AgentRole: String, Codable, CaseIterable, Sendable, Hashable {
    case main = "MAIN", marketing = "MARKETING", content = "CONTENT", visual = "VISUAL"
    case video = "VIDEO", analytics = "ANALYTICS", qualityControl = "QUALITY_CONTROL"

    public var titleEn: String {
        switch self {
        case .main: "Main Agent"
        case .marketing: "Marketing Agent"
        case .content: "Content Agent"
        case .visual: "Visual Agent"
        case .video: "Video Agent"
        case .analytics: "Analytics Agent"
        case .qualityControl: "Quality Control Agent"
        }
    }

    private var titleRu: String {
        switch self {
        case .main: "Главный агент"
        case .marketing: "Агент маркетинга"
        case .content: "Агент контента"
        case .visual: "Визуальный агент"
        case .video: "Видеоагент"
        case .analytics: "Агент аналитики"
        case .qualityControl: "Агент контроля качества"
        }
    }

    private var summaryEn: String {
        switch self {
        case .main: "Coordinates the specialists, checks results and asks for your approval."
        case .marketing: "Business analysis, strategy, audience and competitors."
        case .content: "Posts, captions, hashtags, scripts and content calendars."
        case .visual: "Image concepts, visual direction and image prompts."
        case .video: "Video scripts, storyboards and scene planning."
        case .analytics: "Performance, growth and expense analysis."
        case .qualityControl: "Independent review. Can reject work and return it for correction."
        }
    }

    private var summaryRu: String {
        switch self {
        case .main: "Координирует специалистов, проверяет результаты и просит вашего одобрения."
        case .marketing: "Анализ бизнеса, стратегия, аудитория и конкуренты."
        case .content: "Посты, подписи, хештеги, сценарии и контент-календари."
        case .visual: "Концепции изображений, визуальное направление и запросы для создания изображений."
        case .video: "Сценарии видео, раскадровки и планирование сцен."
        case .analytics: "Анализ результатов, роста и расходов."
        case .qualityControl: "Независимая проверка. Может отклонить работу и вернуть её на доработку."
        }
    }

    private var titleUz: String {
        switch self {
        case .main: "Bosh agent"
        case .marketing: "Marketing agenti"
        case .content: "Kontent agenti"
        case .visual: "Vizual agent"
        case .video: "Video agent"
        case .analytics: "Tahlil agenti"
        case .qualityControl: "Sifat nazorati agenti"
        }
    }

    private var summaryUz: String {
        switch self {
        case .main: "Mutaxassislarni boshqaradi, natijalarni tekshiradi va sizdan tasdiq so'raydi."
        case .marketing: "Biznes tahlili, strategiya, auditoriya va raqobatchilar."
        case .content: "Postlar, sarlavhalar, hashtaglar, ssenariylar va kontent kalendarlari."
        case .visual: "Rasm g'oyalari, vizual yo'nalish va rasm yaratish uchun so'rovlar."
        case .video: "Video ssenariylari, kadrlar rejasi va sahnalarni rejalashtirish."
        case .analytics: "Natijalar, o'sish va xarajatlar tahlili."
        case .qualityControl: "Mustaqil tekshiruv. Ishni rad etib, tuzatishga qaytarishi mumkin."
        }
    }

    public var title: String { localized(titleEn, titleRu, uz: titleUz) }
    public var summary: String { localized(summaryEn, summaryRu, uz: summaryUz) }

    public static let specialists: [AgentRole] = allCases.filter { $0 != .main }
}

public enum ProviderType: String, Codable, CaseIterable, Sendable, Hashable {
    case anthropic = "ANTHROPIC", openai = "OPENAI", groq = "GROQ"
    case openaiCompatible = "OPENAI_COMPATIBLE"
    /// Speech and voice cloning only; it has no text models.
    case elevenlabs = "ELEVENLABS"
    /// Meta Model API (Muse models): OpenAI-compatible, with Muse Image for pictures. It has no video generation.
    case metaAi = "META_AI"
    /// Kling video generation. The key field holds "accessKey:secretKey". It has no text models.
    case kling = "KLING"

    public var defaultBaseUrl: String {
        switch self {
        case .anthropic: "https://api.anthropic.com"
        case .openai: "https://api.openai.com"
        case .groq: "https://api.groq.com/openai"
        case .openaiCompatible: ""
        case .elevenlabs: "https://api.elevenlabs.io"
        case .metaAi: "https://api.meta.ai"
        case .kling: "https://api-singapore.klingai.com"
        }
    }

    public var label: String {
        switch self {
        case .anthropic: "Anthropic Claude"
        case .openai: "OpenAI"
        case .groq: "Groq"
        case .elevenlabs: "ElevenLabs (voice)"
        case .metaAi: "Meta AI (Muse)"
        case .kling: "Kling (video)"
        case .openaiCompatible: localized("OpenAI-compatible", "Совместимый с OpenAI")
        }
    }
}

public enum TaskStatus: String, Codable, Sendable { case queued = "QUEUED", running = "RUNNING", waitingApproval = "WAITING_APPROVAL", needsCorrection = "NEEDS_CORRECTION", completed = "COMPLETED", failed = "FAILED", cancelled = "CANCELLED" }

public enum ContentStatus: String, Codable, CaseIterable, Sendable {
    case draft = "DRAFT", review = "REVIEW", approved = "APPROVED", scheduled = "SCHEDULED"
    case publishing = "PUBLISHING", published = "PUBLISHED", failed = "FAILED"

    public var label: String {
        switch self {
        case .draft: localized("Draft", "Черновик", uz: "Qoralama")
        case .review: localized("Review", "На проверке", uz: "Tekshiruvda")
        case .approved: localized("Approved", "Одобрено", uz: "Tasdiqlangan")
        case .scheduled: localized("Scheduled", "Запланировано", uz: "Rejalashtirilgan")
        case .publishing: localized("Publishing", "Публикуется", uz: "E'lon qilinmoqda")
        case .published: localized("Published", "Опубликовано", uz: "E'lon qilingan")
        case .failed: localized("Failed", "Ошибка", uz: "Xato")
        }
    }
}

public enum ContentType: String, Codable, CaseIterable, Sendable {
    case imagePost = "IMAGE_POST", carousel = "CAROUSEL", reel = "REEL", story = "STORY"

    /// Stays English: prompts sent to agents keep their wording.
    public var labelEn: String {
        switch self {
        case .imagePost: "Image post"
        case .carousel: "Carousel"
        case .reel: "Reel"
        case .story: "Story"
        }
    }

    public var label: String {
        switch self {
        case .imagePost: localized("Image post", "Пост с изображением")
        case .carousel: localized("Carousel", "Карусель")
        case .reel: localized("Reel", "Reels")
        case .story: localized("Story", "Сторис")
        }
    }
}

public enum MediaKind: String, Codable, Sendable { case image = "IMAGE", video = "VIDEO", audio = "AUDIO", document = "DOCUMENT" }
public enum MediaSource: String, Codable, Sendable { case uploaded = "UPLOADED", aiGenerated = "AI_GENERATED", rendered = "RENDERED"
    /// One shot of an AI video. It is a part of a video, so the Media Library does not list it.
    case sceneClip = "SCENE_CLIP" }
public enum VideoMode: String, Codable, Sendable { case fullAi = "FULL_AI", photoBased = "PHOTO_BASED" }
public enum VideoStatus: String, Codable, Sendable { case draft = "DRAFT", conceptReady = "CONCEPT_READY", approved = "APPROVED", generating = "GENERATING", rendering = "RENDERING", qcReview = "QC_REVIEW", ready = "READY", failed = "FAILED" }
public enum VideoTransition: String, Codable, Sendable { case none = "NONE", fade = "FADE", zoom = "ZOOM" }

/// `publishUncertain` exists so an ambiguous network failure on the final publish call can never lead to a blind retry and a duplicate post.
public enum PublishState: String, Codable, Sendable {
    case pending = "PENDING", mediaUploaded = "MEDIA_UPLOADED", containerCreated = "CONTAINER_CREATED"
    case readyToPublish = "READY_TO_PUBLISH", publishUncertain = "PUBLISH_UNCERTAIN", published = "PUBLISHED", failed = "FAILED"
}

public enum CostConfidence: String, Codable, Sendable { case measured = "MEASURED", estimated = "ESTIMATED", unpriced = "UNPRICED" }
public enum RequestType: String, Codable, Sendable { case text = "TEXT", vision = "VISION", image = "IMAGE", video = "VIDEO", speech = "SPEECH", connectionTest = "CONNECTION_TEST" }
public enum NoticeSeverity: String, Codable, Sendable { case info = "INFO", warning = "WARNING", error = "ERROR" }
public enum MigrationRole: String, Codable, Sendable { case source = "SOURCE", destination = "DESTINATION" }
public enum MigrationStatus: String, Codable, Sendable { case preparing = "PREPARING", waitingForPeer = "WAITING_FOR_PEER", confirming = "CONFIRMING", transferring = "TRANSFERRING", verifying = "VERIFYING", completed = "COMPLETED", failed = "FAILED", cancelled = "CANCELLED" }
