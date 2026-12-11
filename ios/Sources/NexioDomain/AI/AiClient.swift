import Foundation

public struct ImageInput: Sendable { public let mimeType: String; public let bytes: Data
    public init(mimeType: String, bytes: Data) { self.mimeType = mimeType; self.bytes = bytes } }

/// A function the model may ask the app to run. The schema is JSON text so the type stays Sendable.
public struct ToolSpec: Sendable, Equatable {
    public var name: String
    public var description: String
    /// JSON Schema of the arguments, an object schema.
    public var schemaJson: String
    public init(name: String, description: String, schemaJson: String) { self.name = name; self.description = description; self.schemaJson = schemaJson }
    public var schema: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(schemaJson.utf8))) as? [String: Any] ?? ["type": "object", "properties": [String: Any]()] }
}

/// A request from the model to run one tool, with its arguments as JSON text.
public struct ToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    public var argumentsJson: String
    /// Some providers return a signature that must be sent back with the call.
    public var signature: String?
    public init(id: String, name: String, argumentsJson: String, signature: String? = nil) { self.id = id; self.name = name; self.argumentsJson = argumentsJson; self.signature = signature }
    public var arguments: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(argumentsJson.utf8))) as? [String: Any] ?? [:] }
}

public struct ToolResult: Sendable, Equatable {
    public var callId: String
    public var name: String
    public var content: String
    public var isError: Bool
    public init(callId: String, name: String, content: String, isError: Bool = false) { self.callId = callId; self.name = name; self.content = content; self.isError = isError }
}

public struct ChatMessage: Sendable {
    public enum Role: Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public var images: [ImageInput]
    /// Tools the assistant asked to run in this turn.
    public var toolCalls: [ToolCall] = []
    /// Answers to the tools of the previous assistant turn; sent as a user message.
    public var toolResults: [ToolResult] = []
    public init(role: Role, text: String, images: [ImageInput] = [], toolCalls: [ToolCall] = [], toolResults: [ToolResult] = []) {
        self.role = role; self.text = text; self.images = images; self.toolCalls = toolCalls; self.toolResults = toolResults
    }
    public static func user(_ text: String, images: [ImageInput] = []) -> ChatMessage { ChatMessage(role: .user, text: text, images: images) }
    public static func assistant(_ text: String, toolCalls: [ToolCall] = []) -> ChatMessage { ChatMessage(role: .assistant, text: text, toolCalls: toolCalls) }
    public static func toolResults(_ results: [ToolResult]) -> ChatMessage { ChatMessage(role: .user, text: "", toolResults: results) }
}

public struct CompletionRequest: Sendable {
    public var model: String
    public var system: String
    public var messages: [ChatMessage]
    /// Sent only to providers and models that accept it.
    public var temperature: Double?
    public var maxTokens: Int?
    public var tools: [ToolSpec]
    public init(model: String, system: String, messages: [ChatMessage], temperature: Double? = nil, maxTokens: Int? = nil, tools: [ToolSpec] = []) {
        self.model = model; self.system = system; self.messages = messages; self.temperature = temperature; self.maxTokens = maxTokens; self.tools = tools
    }
}

/// `exact` is false when the provider returned no usage block and the counts were inferred.
public struct Usage: Sendable, Equatable {
    public var inputTokens: Int64; public var outputTokens: Int64; public var exact: Bool
    public init(inputTokens: Int64, outputTokens: Int64, exact: Bool) { self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.exact = exact }
}

public struct Completion: Sendable {
    public var text: String; public var usage: Usage; public var truncated: Bool
    public var toolCalls: [ToolCall]
    public init(text: String, usage: Usage, truncated: Bool = false, toolCalls: [ToolCall] = []) { self.text = text; self.usage = usage; self.truncated = truncated; self.toolCalls = toolCalls }
}

public struct ImageRequest: Sendable { public var model: String; public var prompt: String; public var aspectWidth: Int; public var aspectHeight: Int
    public init(model: String, prompt: String, aspectWidth: Int, aspectHeight: Int) { self.model = model; self.prompt = prompt; self.aspectWidth = aspectWidth; self.aspectHeight = aspectHeight } }
public struct GeneratedImage: Sendable { public let bytes: Data; public let mimeType: String
    public init(bytes: Data, mimeType: String) { self.bytes = bytes; self.mimeType = mimeType } }

/// A picture of how someone or something must look in a clip, without being a frame of it (Kling's `refer_image`).
public struct VideoReference: Sendable {
    /// Short name the prompt refers to with `@id`, such as "presenter".
    public var id: String
    /// What it is, for the prompt: "the presenter: keep exactly this face, hair, build and clothes".
    public var role: String
    public var image: ImageInput
    public init(id: String, role: String, image: ImageInput) { self.id = id; self.role = role; self.image = image }
}

/// A Kling Element (a character or an object built from several photos) used in a clip. The prompt names it with `@id`.
public struct VideoElement: Sendable, Equatable, Codable {
    /// The name the prompt uses, such as "presenter" or "product".
    public var id: String
    /// Kling's own id of the Element.
    public var elementId: String
    public init(id: String, elementId: String) { self.id = id; self.elementId = elementId }
}

/// How a clip is rendered. Every field is optional so a provider keeps its own default when a value is not set.
public struct VideoRenderOptions: Sendable, Equatable {
    /// "720p", "1080p" or "4k" for Kling 3.0.
    public var resolution: String?
    /// "native" or "off". Off by default in the studio: the voiceover and music are added on the phone.
    public var audio: String?
    /// Kling generates several cuts from one prompt unless this is false. One shot per clip is always asked.
    public var multiShot = false
    /// The model of the Omni endpoint used when the clip has references or Elements, for a model whose own endpoint cannot take them
    /// (kling-3.0 -> kling-3.0-omni).
    public var omniModel: String?
    public init(resolution: String? = nil, audio: String? = nil, multiShot: Bool = false, omniModel: String? = nil) {
        self.resolution = resolution; self.audio = audio; self.multiShot = multiShot; self.omniModel = omniModel
    }
}

public struct VideoRequest: Sendable {
    public var model: String; public var prompt: String; public var aspectWidth: Int; public var aspectHeight: Int
    public var durationSeconds: Int
    /// The clip starts exactly on this picture: a frame generated for the scene, or the previous scene's last frame. Never an uploaded
    /// photo of a person or a product. nil lets the provider open the shot itself.
    public var referenceImage: ImageInput?
    /// Appearance references used in the whole clip (Kling `refer_image`). They are never sent as a frame.
    public var references: [VideoReference]
    /// Kling Elements used in the whole clip (a character or an object built from several photos).
    public var elements: [VideoElement] = []
    public var options = VideoRenderOptions()
    public init(model: String, prompt: String, aspectWidth: Int, aspectHeight: Int, durationSeconds: Int, referenceImage: ImageInput? = nil, references: [VideoReference] = [],
                elements: [VideoElement] = [], options: VideoRenderOptions = VideoRenderOptions()) {
        self.model = model; self.prompt = prompt; self.aspectWidth = aspectWidth; self.aspectHeight = aspectHeight
        self.durationSeconds = durationSeconds; self.referenceImage = referenceImage; self.references = references
        self.elements = elements; self.options = options
    }
}

/// A still picture generated for a scene, used as the first frame of its clip. It shows the scene, never the uploaded photo.
public struct SceneFrameRequest: Sendable {
    public var model: String; public var prompt: String
    public var aspectWidth: Int; public var aspectHeight: Int
    public var elements: [VideoElement]
    /// "1k" or "2k" for Kling Image 3.0.
    public var resolution: String
    public init(model: String, prompt: String, aspectWidth: Int, aspectHeight: Int, elements: [VideoElement], resolution: String) {
        self.model = model; self.prompt = prompt; self.aspectWidth = aspectWidth; self.aspectHeight = aspectHeight; self.elements = elements; self.resolution = resolution
    }
}

public enum ImageJobState: Sendable {
    case running
    case finished(bytes: Data, mimeType: String)
    case failed(String)
}

/// A character or object Element to create from photos: one frontal photo and 1 to 3 more from other angles or close up.
public struct ElementRequest: Sendable {
    public var name: String
    public var description: String
    public var frontal: ImageInput
    public var others: [ImageInput]
    /// Kling tag: "o_102" character, "o_104" item.
    public var tag: String
    public init(name: String, description: String, frontal: ImageInput, others: [ImageInput], tag: String) {
        self.name = name; self.description = description; self.frontal = frontal; self.others = others; self.tag = tag
    }
}

public enum ElementJobState: Sendable, Equatable {
    case running
    case finished(elementId: String)
    case failed(String)
}

/// The Kling features beyond plain clips: Elements built from the owner's photos and stills generated for a scene.
public protocol KlingStudioClient: AiClient {
    func createElement(_ request: ElementRequest) async throws -> String
    func pollElement(_ taskId: String) async throws -> ElementJobState
    func startSceneFrame(_ request: SceneFrameRequest) async throws -> String
    func pollSceneFrame(_ jobId: String) async throws -> ImageJobState
}

public enum VideoJobState: Sendable {
    case running
    case finished(bytes: Data, mimeType: String)
    case failed(String)
}

public struct SpeechRequest: Sendable { public var model: String; public var voice: String; public var text: String
    /// ISO 639-1 code of the text ("uz", "ru"), when known; a provider may need a model that speaks it.
    public var language: String?
    public init(model: String, voice: String, text: String, language: String? = nil) { self.model = model; self.voice = voice; self.text = text; self.language = language } }
public struct GeneratedSpeech: Sendable { public let bytes: Data; public let mimeType: String
    public init(bytes: Data, mimeType: String) { self.bytes = bytes; self.mimeType = mimeType } }
public struct DiscoveredModel: Sendable, Equatable { public var id: String; public var displayName: String
    public init(id: String, displayName: String? = nil) { self.id = id; self.displayName = displayName ?? id } }

public enum Capability: Sendable, CaseIterable {
    case text, vision, image, video, speech

    public var label: String {
        switch self {
        case .text: Msg.capabilityText()
        case .vision: Msg.capabilityVision()
        case .image: Msg.capabilityImage()
        case .video: Msg.capabilityVideo()
        case .speech: Msg.capabilitySpeech()
        }
    }

    public func supported(by m: AIModel) -> Bool {
        switch self {
        case .text: m.supportsText
        case .vision: m.supportsVision
        case .image: m.supportsImage
        case .video: m.supportsVideo
        case .speech: m.supportsSpeech
        }
    }

    var requestType: RequestType {
        switch self {
        case .text: .text
        case .vision: .vision
        case .image: .image
        case .video: .video
        case .speech: .speech
        }
    }
}

/// One provider's API. Adapters translate; they hold no policy on budgets, retries or logging.
public protocol AiClient: Sendable {
    /// Doubles as the connection test: it proves the key works without spending tokens.
    func listModels() async throws -> [DiscoveredModel]
    func complete(_ request: CompletionRequest) async throws -> Completion
    func generateImage(_ request: ImageRequest) async throws -> GeneratedImage
    func startVideo(_ request: VideoRequest) async throws -> String
    func pollVideo(_ jobId: String) async throws -> VideoJobState
    func speech(_ request: SpeechRequest) async throws -> GeneratedSpeech
}

public extension AiClient {
    func generateImage(_ request: ImageRequest) async throws -> GeneratedImage { throw AiException.unsupported(.image) }
    func startVideo(_ request: VideoRequest) async throws -> String { throw AiException.unsupported(.video) }
    func pollVideo(_ jobId: String) async throws -> VideoJobState { throw AiException.unsupported(.video) }
    func speech(_ request: SpeechRequest) async throws -> GeneratedSpeech { throw AiException.unsupported(.speech) }
}

/// A provider that can build a voice from a recording of the owner. Used only for the owner's own voice.
public protocol VoiceCloningClient: AiClient {
    /// Returns the provider's id for the new voice.
    func cloneVoice(name: String, sample: Data, fileName: String, mimeType: String) async throws -> String
    func deleteVoice(_ voiceId: String) async throws
}

public protocol AiClientFactory: Sendable {
    func create(provider: AIProvider, apiKey: String) throws -> AiClient
}

public enum AiError: Sendable {
    case auth, rateLimited, quota, invalidRequest, notFound, refused, server, network, unsupported, notConfigured, budgetExceeded

    public var retryable: Bool { self == .rateLimited || self == .server || self == .network }
    public var tryFallback: Bool { !(self == .invalidRequest || self == .notConfigured || self == .budgetExceeded) }
    public var name: String {
        switch self {
        case .auth: "AUTH"; case .rateLimited: "RATE_LIMITED"; case .quota: "QUOTA"; case .invalidRequest: "INVALID_REQUEST"
        case .notFound: "NOT_FOUND"; case .refused: "REFUSED"; case .server: "SERVER"; case .network: "NETWORK"
        case .unsupported: "UNSUPPORTED"; case .notConfigured: "NOT_CONFIGURED"; case .budgetExceeded: "BUDGET_EXCEEDED"
        }
    }
}

public struct AiException: Error, Sendable, LocalizedError {
    public let error: AiError
    public let message: String
    public let httpCode: Int?
    public init(_ error: AiError, _ message: String, httpCode: Int? = nil) { self.error = error; self.message = message; self.httpCode = httpCode }
    public var errorDescription: String? { message }
    public static func unsupported(_ what: Capability) -> AiException { AiException(.unsupported, Msg.providerUnsupported(what.label)) }
}

/// First guess at what a discovered model can do. The user can correct every flag in API Manager.
public enum ModelHeuristics {
    private static let nonChat = ["embed", "whisper", "moderation", "transcribe", "realtime", "guard", "scribe", "_sts_", "sts_", "sam-"]

    public struct Capabilities: Equatable, Sendable { public var text, vision, image, video, speech: Bool }

    public static func capabilities(of id: String) -> Capabilities {
        let name = id.lowercased()
        let image = ["image", "dall-e"].contains(where: name.contains)
        let video = ["sora", "kling"].contains(where: name.contains)
        let speech = name.contains("tts") || name.hasPrefix("eleven_")
        let other = nonChat.contains(where: name.contains)
        let text = !(image || video || speech || other)
        // Families known to read images; the owner can switch it on or off per model in the model editor.
        let vision = text && ["claude", "gpt-4", "gpt-5"].contains(where: name.contains)
        return Capabilities(text: text, vision: vision, image: image, video: video, speech: speech)
    }
}
