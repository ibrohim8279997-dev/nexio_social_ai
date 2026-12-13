import Foundation

/// Records are plain Codable values. The data module adds GRDB persistence; column names match the Android Room schema.

public struct UserProfile: Codable, Sendable, Equatable {
    public var id: Int64 = 1
    public var displayName: String = ""
    public var createdAt: Int64 = 0
    public init() {}
}

public struct BrandProfile: Codable, Sendable, Equatable {
    public var id: Int64 = 1
    public var businessName = ""
    public var category = ""
    public var description = ""
    public var products = ""
    public var services = ""
    public var targetAudience = ""
    public var demographics = ""
    public var brandIdentity = ""
    public var brandColors = ""
    public var fonts = ""
    public var logoMediaId: Int64?
    public var brandVoice = ""
    public var languages = ""
    public var marketingGoals = ""
    public var competitors = ""
    public var platforms = ""
    public var contentFrequency = ""
    public var contentFormats = ""
    public var monthlyMarketingBudget = ""
    public var voiceoverPreferences = ""
    public var visualPreferences = ""
    public var interviewCompletedAt: Int64?
    /// Last month (yyyy-MM) the "what changed?" check-in was answered.
    public var lastMonthlyReview: String?
    public var updatedAt: Int64 = 0
    public init() {}
}

public struct AIProvider: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var type: ProviderType
    public var name: String
    public var baseUrl: String
    public var enabled = true
    public var isDefault = false
    /// Order tried when another provider fails; lower runs first.
    public var fallbackOrder = 0
    public var lastTestAt: Int64?
    public var lastTestOk: Bool?
    public var lastError: String?

    public init(id: Int64 = 0, type: ProviderType, name: String, baseUrl: String) {
        self.id = id; self.type = type; self.name = name; self.baseUrl = baseUrl
    }
}

/// Identifiers, capabilities and prices all come from configuration; none are assumed.
public struct AIModel: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var providerId: Int64
    public var modelId: String
    public var displayName: String
    /// Discovered models stay out of routing until the user selects them.
    public var selected = true
    public var supportsText = true
    public var supportsVision = false
    public var supportsImage = false
    public var supportsVideo = false
    public var supportsSpeech = false
    public var inputPricePerMTok: Double?
    public var outputPricePerMTok: Double?
    public var pricePerImage: Double?
    public var pricePerVideoSecond: Double?
    public var pricePerMChar: Double?
    public var currency = "USD"
    public var priceUpdatedAt: Int64?

    public init(id: Int64 = 0, providerId: Int64, modelId: String, displayName: String? = nil) {
        self.id = id; self.providerId = providerId; self.modelId = modelId; self.displayName = displayName ?? modelId
    }
}

public struct Agent: Codable, Sendable, Equatable {
    public var role: AgentRole
    public var enabled = true
    public var modelId: Int64?
    public var fallbackModelId: Int64?
    public var temperature: Double?
    public var maxTokens: Int?
    public var extraInstructions = ""
    public init(role: AgentRole) { self.role = role }
}

public struct AgentTask: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var parentId: Int64?
    public var role: AgentRole
    public var title: String
    public var input: String
    public var output = ""
    public var status: TaskStatus = .queued
    public var attempts = 0
    public var reviewNotes = ""
    public var modelUsed = ""
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: Int64 = 0, parentId: Int64? = nil, role: AgentRole, title: String, input: String, status: TaskStatus = .queued, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.parentId = parentId; self.role = role; self.title = title; self.input = input
        self.status = status; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public struct ContentPlan: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    /// yyyy-MM
    public var yearMonth: String
    public var title: String
    public var strategy = ""
    public var createdAt: Int64
    public init(id: Int64 = 0, yearMonth: String, title: String, strategy: String = "", createdAt: Int64) {
        self.id = id; self.yearMonth = yearMonth; self.title = title; self.strategy = strategy; self.createdAt = createdAt
    }
}

public struct ContentItem: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var planId: Int64?
    public var title: String
    public var description = ""
    public var caption = ""
    public var hashtags = ""
    public var type: ContentType = .imagePost
    /// Publication date and time, epoch millis.
    public var scheduledAt: Int64?
    public var status: ContentStatus = .draft
    public var mediaId: Int64?
    public var agentRole: AgentRole = .content
    public var qualityNotes = ""
    public var approvedAt: Int64?
    public var errorMessage: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: Int64 = 0, title: String, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.title = title; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

/// One image of a carousel, in the owner's order. Other post types keep using `ContentItem.mediaId`.
public struct ContentItemMedia: Codable, Sendable, Equatable {
    public var contentItemId: Int64
    public var mediaId: Int64
    public var position: Int
    public init(contentItemId: Int64, mediaId: Int64, position: Int) { self.contentItemId = contentItemId; self.mediaId = mediaId; self.position = position }
}

public struct MediaFile: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var kind: MediaKind
    /// Path under the app's media root. Files stay on disk; only this reference lives in the database.
    public var relativePath: String
    public var displayName: String
    public var mimeType: String
    public var sizeBytes: Int64
    public var sha256: String
    public var width: Int?
    public var height: Int?
    public var durationMs: Int64?
    public var source: MediaSource = .uploaded
    public var createdAt: Int64

    public init(id: Int64 = 0, kind: MediaKind, relativePath: String, displayName: String, mimeType: String, sizeBytes: Int64, sha256: String, source: MediaSource = .uploaded, createdAt: Int64) {
        self.id = id; self.kind = kind; self.relativePath = relativePath; self.displayName = displayName
        self.mimeType = mimeType; self.sizeBytes = sizeBytes; self.sha256 = sha256; self.source = source; self.createdAt = createdAt
    }
}

public struct VideoProject: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var title: String
    public var mode: VideoMode
    public var objective = ""
    public var script = ""
    public var visualDirection = ""
    public var storyboard = ""
    public var aspectWidth = 9
    public var aspectHeight = 16
    public var durationSeconds = 15
    public var shortSidePx = 720
    public var frameRate = 30
    public var transition: VideoTransition = .fade
    public var captionText = ""
    public var voiceoverText = ""
    public var musicMediaId: Int64?
    public var voiceoverMediaId: Int64?
    public var outputMediaId: Int64?
    public var providerJobId: String?
    public var status: VideoStatus = .draft
    public var qualityNotes = ""
    public var errorMessage: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: Int64 = 0, title: String, mode: VideoMode, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.title = title; self.mode = mode; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public struct VideoProjectPhoto: Codable, Sendable, Equatable {
    public var projectId: Int64
    public var mediaId: Int64
    public var position: Int
    public init(projectId: Int64, mediaId: Int64, position: Int) { self.projectId = projectId; self.mediaId = mediaId; self.position = position }
}

public struct InstagramAccount: Codable, Sendable, Equatable {
    public var igUserId: String
    public var username: String
    public var accountType = ""
    public var tokenExpiresAt: Int64?
    public var connectedAt: Int64
    public var needsReconnect = false
    public init(igUserId: String, username: String, connectedAt: Int64) { self.igUserId = igUserId; self.username = username; self.connectedAt = connectedAt }
}

public struct InstagramPost: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var contentItemId: Int64
    public var igUserId: String
    /// One key per publish intent; the unique index makes a second attempt collide, not repost.
    public var idempotencyKey: String
    public var state: PublishState = .pending
    public var hostedMediaUrl: String?
    public var containerId: String?
    /// Carousel posts only: per-image progress as JSON, so a restart never redoes a finished image.
    public var carouselProgress: String?
    public var publishedMediaId: String?
    public var permalink: String?
    public var attempts = 0
    public var lastError: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var publishedAt: Int64?

    public init(id: Int64 = 0, contentItemId: Int64, igUserId: String, idempotencyKey: String, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.contentItemId = contentItemId; self.igUserId = igUserId; self.idempotencyKey = idempotencyKey
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public struct AnalyticsRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var mediaId: String?
    public var metric: String
    public var value: Double
    public var capturedAt: Int64
    public init(id: Int64 = 0, mediaId: String? = nil, metric: String, value: Double, capturedAt: Int64) {
        self.id = id; self.mediaId = mediaId; self.metric = metric; self.value = value; self.capturedAt = capturedAt
    }
}

/// Prices are snapshotted on the row so later price edits never rewrite history.
public struct ExpenseRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var providerId: Int64?
    public var providerName: String
    public var modelId: String
    public var agentRole: AgentRole?
    public var requestType: RequestType
    public var inputTokens: Int64 = 0
    public var outputTokens: Int64 = 0
    public var imageCount = 0
    public var videoCount = 0
    public var videoSeconds = 0.0
    public var characters: Int64 = 0
    public var actualCost: Double?
    public var estimatedCost: Double?
    public var confidence: CostConfidence
    public var inputPricePerMTok: Double?
    public var outputPricePerMTok: Double?
    public var unitPrice: Double?
    public var succeeded = true
    public var errorCode: String?
    public var currency = "USD"
    public var createdAt: Int64

    public var amount: Double { actualCost ?? estimatedCost ?? 0 }

    public init(providerId: Int64?, providerName: String, modelId: String, agentRole: AgentRole?, requestType: RequestType, confidence: CostConfidence, createdAt: Int64) {
        self.providerId = providerId; self.providerName = providerName; self.modelId = modelId
        self.agentRole = agentRole; self.requestType = requestType; self.confidence = confidence; self.createdAt = createdAt
    }
}

public struct MonthlyBudget: Codable, Sendable, Equatable {
    /// yyyy-MM; the row with `defaultKey` applies to months without their own row.
    public var yearMonth: String
    public var budget: Double
    public var warningPercent = 80
    /// Hard stop: new paid requests are refused at this amount.
    public var maxSpending: Double?
    public var currency = "USD"
    public static let defaultKey = "default"
    public init(yearMonth: String, budget: Double) { self.yearMonth = yearMonth; self.budget = budget }
}

public struct ProviderBudget: Codable, Sendable, Equatable {
    public var providerId: Int64
    public var monthlyLimit: Double
    public init(providerId: Int64, monthlyLimit: Double) { self.providerId = providerId; self.monthlyLimit = monthlyLimit }
}

public struct AppSetting: Codable, Sendable, Equatable {
    public var key: String
    public var value: String
    public init(key: String, value: String) { self.key = key; self.value = value }
}

public struct ActivityEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var title: String
    public var detail = ""
    public var createdAt: Int64
    public init(id: Int64 = 0, title: String, detail: String = "", createdAt: Int64) { self.id = id; self.title = title; self.detail = detail; self.createdAt = createdAt }
}

public struct AppNotice: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 = 0
    public var dedupeKey: String
    public var severity: NoticeSeverity
    public var title: String
    public var body: String
    public var createdAt: Int64
    public var readAt: Int64?
    public init(id: Int64 = 0, dedupeKey: String, severity: NoticeSeverity, title: String, body: String, createdAt: Int64) {
        self.id = id; self.dedupeKey = dedupeKey; self.severity = severity; self.title = title; self.body = body; self.createdAt = createdAt
    }
}

public enum SettingKeys {
    public static let theme = "theme"
    public static let contentLanguage = "content_language"
    public static let notifications = "notifications_enabled"
    public static let displayName = "display_name"
    public static let autoPublish = "auto_publish_approved"
    public static let metaAppId = "meta_app_id"
    public static let hostingEndpoint = "hosting_endpoint"
    public static let hostingRegion = "hosting_region"
    public static let hostingBucket = "hosting_bucket"
    public static let hostingAccessKey = "hosting_access_key"
    public static let hostingPublicBase = "hosting_public_base"
    public static let voice = "tts_voice"
    /// The person who presents every AI video: a photo picked from the Photos library, kept in the Media Library.
    public static let presenterMediaId = "presenter_media_id"
    /// The owner's cloned voice: the provider's id, and the name it was given. Cloned only from the owner's own recording.
    public static let clonedVoiceId = "cloned_voice_id"
    public static let clonedVoiceName = "cloned_voice_name"
    /// Per project: "0" turns the cloned voice off for this video.
    public static func videoUseClonedVoice(_ projectId: Int64) -> String { "video_\(projectId)_use_cloned_voice" }
    /// Per project: "1" reads the voiceover with the free voice built into this phone instead of an AI provider.
    /// "1" asks Claude to write or improve the scenes for this video; otherwise Claude is used only when the idea needs it.
    public static func videoUseClaude(_ projectId: Int64) -> String { "video_\(projectId)_use_claude" }
    public static func videoUseFreeVoice(_ projectId: Int64) -> String { "video_\(projectId)_use_free_voice" }
    /// Per-project editor levels for the voiceover and the music, as "0.0"..."1.0".
    public static func videoVoiceVolume(_ projectId: Int64) -> String { "video_\(projectId)_voice_volume" }
    public static func videoMusicVolume(_ projectId: Int64) -> String { "video_\(projectId)_music_volume" }
    public static func videoSlideSeconds(_ projectId: Int64) -> String { "video_\(projectId)_slide_seconds" }
    public static func videoOverlays(_ projectId: Int64) -> String { "video_\(projectId)_overlays" }
    /// Per project: the photo of the product, a media id. It starts the closing scene.
    public static func videoProductMedia(_ projectId: Int64) -> String { "video_\(projectId)_product_media" }
    /// Per project: the UUID of the warehouse product the video is about. Its photos are the product's references.
    public static func videoProductId(_ projectId: Int64) -> String { "video_\(projectId)_product_id" }
    /// Per project: "draft" or "final", the quality the clips are being made at.
    /// Per project: the raw value of the chosen `VideoStyle`.
    public static func videoStyle(_ projectId: Int64) -> String { "video_\(projectId)_style" }
    public static func videoRenderQuality(_ projectId: Int64) -> String { "video_\(projectId)_render_quality" }
    /// Kling Element made from a set of photos, by a hash of the photos: the Element is reused while the photos stay the same.
    public static func klingElement(_ role: String, _ hash: String) -> String { "kling_element_\(role)_\(hash)" }
    /// "<product media id>|<description>": the product's exact look, written from that photo.
    public static func videoProductLook(_ projectId: Int64) -> String { "video_\(projectId)_product_look" }
}
