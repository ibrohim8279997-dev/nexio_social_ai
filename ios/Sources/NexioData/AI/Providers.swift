import CryptoKit
import Foundation
import NexioDomain

private func b64(_ d: Data) -> String { d.base64EncodedString() }
private func unb64(_ s: String?) throws -> Data {
    guard let s, let d = Data(base64Encoded: s) else { throw AiException(.server, Msg.providerNoImage()) }
    return d
}

/// Anthropic Messages API. Text and vision only; the API has no image, video or speech generation.
/// Sampling parameters are never sent: this API version rejects them on every model.
struct AnthropicClient: AiClient {
    private let http: HttpJson
    private static let apiVersion = "2026-10-21"
    private static let defaultMaxTokens = 16_000

    init(session: URLSession, baseUrl: String, apiKey: String) {
        http = HttpJson(session: session, baseUrl: baseUrl, headers: ["x-api-key": apiKey, "anthropic-version": Self.apiVersion])
    }

    func listModels() async throws -> [DiscoveredModel] {
        var models: [DiscoveredModel] = []
        var after: String?
        repeat {
            let page = try await http.get("/v1/models?limit=100" + (after.map { "&after_id=\($0)" } ?? ""))
            for m in page.array("data") { if let id = m.string("id") { models.append(DiscoveredModel(id: id, displayName: m.string("display_name"))) } }
            after = page.string("has_more") == "1" || page.string("has_more") == "true" ? page.string("last_id") : nil
        } while after != nil
        return models
    }

    func complete(_ request: CompletionRequest) async throws -> Completion {
        var body: JSON = ["model": request.model, "max_tokens": request.maxTokens ?? Self.defaultMaxTokens]
        if !request.system.trimmingCharacters(in: .whitespaces).isEmpty { body["system"] = request.system }
        if !request.tools.isEmpty { body["tools"] = request.tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] as JSON } }
        body["messages"] = request.messages.map { m -> JSON in
            // Answers to tools come first in the user turn that follows the tool calls.
            var content: [JSON] = m.toolResults.map {
                var block: JSON = ["type": "tool_result", "tool_use_id": $0.callId, "content": $0.content]
                if $0.isError { block["is_error"] = true }
                return block
            }
            content += m.images.map { ["type": "image", "source": ["type": "base64", "media_type": $0.mimeType, "data": b64($0.bytes)] as JSON] }
            if !m.text.isEmpty || (content.isEmpty && m.toolCalls.isEmpty) { content.append(["type": "text", "text": m.text]) }
            content += m.toolCalls.map { ["type": "tool_use", "id": $0.id, "name": $0.name, "input": $0.arguments] as JSON }
            return ["role": m.role == .user ? "user" : "assistant", "content": content]
        }
        let response = try await http.post("/v1/messages", body)
        let stop = response.string("stop_reason")
        if stop == "refusal" { throw AiException(.refused, response.obj("stop_details")?.string("explanation") ?? Msg.modelDeclined()) }
        let text = response.array("content").filter { $0.string("type") == "text" }.map { $0.string("text") ?? "" }.joined()
        let calls: [ToolCall] = response.array("content").filter { $0.string("type") == "tool_use" }.compactMap { block in
            guard let id = block.string("id"), let name = block.string("name") else { return nil }
            let args = (try? JSONSerialization.data(withJSONObject: block.obj("input") ?? [:])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return ToolCall(id: id, name: name, argumentsJson: args)
        }
        let usage = response.obj("usage")
        let input = usage?.int64("input_tokens"), output = usage?.int64("output_tokens")
        return Completion(text: text, usage: Usage(inputTokens: input ?? 0, outputTokens: output ?? 0, exact: input != nil && output != nil), truncated: stop == "max_tokens", toolCalls: calls)
    }
}

/// OpenAI, and any service that follows its REST shape (Groq, self-chosen compatible endpoints).
struct OpenAiClient: AiClient {
    private let http: HttpJson
    /// Meta's image endpoint documents the model and the output but not the size values, so for Meta only the model, prompt and
    /// count are sent, and the wanted shape is written into the prompt instead of being sent as a size that could be refused.
    private let sendsImageSize: Bool

    init(session: URLSession, baseUrl: String, apiKey: String, sendsImageSize: Bool = true) {
        http = HttpJson(session: session, baseUrl: baseUrl, headers: ["Authorization": "Bearer \(apiKey)"])
        self.sendsImageSize = sendsImageSize
    }

    func listModels() async throws -> [DiscoveredModel] {
        try await http.get("/v1/models").array("data").compactMap { $0.string("id") }.sorted().map { DiscoveredModel(id: $0) }
    }

    func complete(_ request: CompletionRequest) async throws -> Completion {
        let response: JSON
        do { response = try await http.post("/v1/chat/completions", body(request, request.temperature)) }
        catch let e as AiException {
            // Some models accept only the default temperature; the error names the parameter.
            guard request.temperature != nil, e.error == .invalidRequest, e.message.contains("temperature") else { throw e }
            response = try await http.post("/v1/chat/completions", body(request, nil))
        }
        guard let choice = response.array("choices").first else { throw AiException(.server, Msg.providerNoAnswer()) }
        let finish = choice.string("finish_reason")
        if finish == "content_filter" { throw AiException(.refused, Msg.providerFilterStopped()) }
        let usage = response.obj("usage")
        let input = usage?.int64("prompt_tokens"), output = usage?.int64("completion_tokens")
        return Completion(text: choice.obj("message")?.string("content") ?? "",
                          usage: Usage(inputTokens: input ?? 0, outputTokens: output ?? 0, exact: input != nil && output != nil),
                          truncated: finish == "length")
    }

    private func body(_ r: CompletionRequest, _ temperature: Double?) -> JSON {
        var body: JSON = ["model": r.model]
        if let temperature { body["temperature"] = temperature }
        if let m = r.maxTokens { body["max_completion_tokens"] = m }
        var messages: [JSON] = []
        if !r.system.trimmingCharacters(in: .whitespaces).isEmpty { messages.append(["role": "system", "content": r.system]) }
        for m in r.messages {
            let role = m.role == .user ? "user" : "assistant"
            if m.images.isEmpty { messages.append(["role": role, "content": m.text]) }
            else {
                var parts: [JSON] = m.images.map { ["type": "image_url", "image_url": ["url": "data:\($0.mimeType);base64,\(b64($0.bytes))"]] }
                parts.append(["type": "text", "text": m.text])
                messages.append(["role": role, "content": parts])
            }
        }
        body["messages"] = messages
        return body
    }

    func generateImage(_ r: ImageRequest) async throws -> GeneratedImage {
        var body: JSON = ["model": r.model, "n": 1]
        if sendsImageSize {
            body["prompt"] = r.prompt
            body["size"] = r.aspectWidth > r.aspectHeight ? "1536x1024" : r.aspectWidth < r.aspectHeight ? "1024x1536" : "1024x1024"
        } else {
            body["prompt"] = "\(r.prompt)\n\nAspect ratio \(r.aspectWidth):\(r.aspectHeight)."
        }
        let response = try await http.post("/v1/images/generations", body)
        guard let item = response.array("data").first else { throw AiException(.server, Msg.providerNoImage()) }
        if let b = item.string("b64_json"), let d = Data(base64Encoded: b) { return GeneratedImage(bytes: d, mimeType: "image/png") }
        if let url = item.string("url") { return GeneratedImage(bytes: try await http.getBytes(url), mimeType: "image/png") }
        throw AiException(.server, Msg.providerNoImage())
    }

    func speech(_ r: SpeechRequest) async throws -> GeneratedSpeech {
        let (bytes, _) = try await http.postForBytes("/v1/audio/speech", ["model": r.model, "voice": r.voice, "input": r.text, "response_format": "mp3"])
        return GeneratedSpeech(bytes: bytes, mimeType: "audio/mpeg")
    }
}

/// ElevenLabs: speech, and a voice built from the owner's own recording. No text models.
struct ElevenLabsClient: VoiceCloningClient {
    private let http: HttpJson

    init(session: URLSession, baseUrl: String, apiKey: String) {
        http = HttpJson(session: session, baseUrl: baseUrl, headers: ["xi-api-key": apiKey])
    }

    /// Only models that can speak are listed.
    func listModels() async throws -> [DiscoveredModel] {
        let response = try await http.getArray("/v1/models")
        return response.compactMap { m in
            guard let id = m.string("model_id"), m["can_do_text_to_speech"] as? Bool ?? true else { return nil }
            return DiscoveredModel(id: id, displayName: m.string("name"))
        }
    }

    func complete(_ request: CompletionRequest) async throws -> Completion { throw AiException.unsupported(.text) }

    func speech(_ r: SpeechRequest) async throws -> GeneratedSpeech {
        guard !r.voice.trimmingCharacters(in: .whitespaces).isEmpty, r.voice.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
            throw AiException(.invalidRequest, localized("No valid voice is set for ElevenLabs.", "Для ElevenLabs не задан корректный голос.", uz: "ElevenLabs uchun to'g'ri ovoz belgilanmagan."))
        }
        // Multilingual v2 and Flash do not speak Uzbek; Eleven v3 does, so Uzbek text goes to it whatever model is selected.
        let modern = r.model.hasPrefix("eleven_v3") || r.model.hasPrefix("eleven_v4")
        let model = r.language == "uz" && !modern ? "eleven_v3" : r.model
        // Natural rather than flat: mid stability lets the voice move with the text (v3 takes only 0, 0.5 or 1), high similarity keeps it the same voice.
        var body: JSON = ["text": r.text, "model_id": model, "voice_settings": ["stability": 0.5, "similarity_boost": 0.8] as JSON]
        if let language = r.language, model.hasPrefix("eleven_v3") || model.hasPrefix("eleven_v4") { body["language_code"] = language }
        let (bytes, _) = try await http.postForBytes("/v1/text-to-speech/\(r.voice)?output_format=mp3_44100_128", body)
        return GeneratedSpeech(bytes: bytes, mimeType: "audio/mpeg")
    }

    func cloneVoice(name: String, sample: Data, fileName: String, mimeType: String) async throws -> String {
        let response = try await http.postMultipart("/v1/voices/add", fields: ["name": name], fileField: "files", fileName: fileName, mimeType: mimeType, file: sample)
        guard let id = response.string("voice_id") else { throw AiException(.server, Msg.providerUnreadable()) }
        if response["requires_verification"] as? Bool == true {
            throw AiException(.refused, localized("ElevenLabs wants this voice verified before it can be used. Verify it in your ElevenLabs account, then try again.", "ElevenLabs требует подтвердить этот голос перед использованием. Подтвердите его в аккаунте ElevenLabs и повторите.", uz: "ElevenLabs bu ovozni ishlatishdan oldin tasdiqlashni talab qiladi. Uni ElevenLabs hisobingizda tasdiqlang va qayta urining."))
        }
        return id
    }

    func deleteVoice(_ voiceId: String) async throws {
        guard voiceId.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }), !voiceId.isEmpty else { return }
        try await http.delete("/v1/voices/\(voiceId)")
    }
}

/// Kling video API. It has no text, image or speech models. Two kinds of key are accepted:
/// - a single key (Kling 4.0 API): sent as a Bearer token to the `/text-to-video/<model>` style endpoints;
/// - an "accessKey:secretKey" pair (older v1 API): every request carries a short-lived JWT signed from the pair.
struct KlingClient: AiClient {
    private enum Auth { case bearer(String), signed(accessKey: String, secretKey: String) }

    private let session: URLSession
    private let baseUrl: String
    private let auth: Auth

    /// Kling publishes no model list, so these are the video models of each API; the owner can edit them in API Manager.
    private static let signedModels = ["kling-v3", "kling-v2-6", "kling-v2-1"]
    private static let bearerModels = ["kling-4.0", "kling-4.0-flash", "kling-3.0"]
    /// Marks a Kling 4.0 job id; v1 ids start with the endpoint name instead.
    private static let bearerJobPrefix = "v4:"

    init(session: URLSession, baseUrl: String, apiKey: String) {
        self.session = session; self.baseUrl = baseUrl
        // A pasted pair may be split by a colon, a comma, a space or a line break.
        let parts = apiKey.split(whereSeparator: { $0 == ":" || $0 == "," || $0.isWhitespace }).map(String.init)
        auth = parts.count >= 2 ? .signed(accessKey: parts[0], secretKey: parts[1]) : .bearer(parts.first ?? "")
    }

    /// A fresh token per call for the v1 pair, so a long session never sends an expired one.
    private func http() throws -> HttpJson {
        switch auth {
        case .bearer(let key):
            guard !key.isEmpty else { throw AiException(.auth, Msg.providerNoApiKey("Kling")) }
            return HttpJson(session: session, baseUrl: baseUrl, headers: ["Authorization": "Bearer \(key)"])
        case .signed(let accessKey, let secretKey):
            return HttpJson(session: session, baseUrl: baseUrl, headers: ["Authorization": "Bearer \(Self.token(accessKey: accessKey, secretKey: secretKey))"])
        }
    }

    static func token(accessKey: String, secretKey: String, now: Date = Date()) -> String {
        func encode(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        let now = Int(now.timeIntervalSince1970)
        let header = encode(Data(#"{"alg":"HS256","typ":"JWT"}"#.utf8))
        let payload = encode(Data(#"{"iss":"\#(accessKey)","exp":\#(now + 1800),"nbf":\#(now - 5)}"#.utf8))
        let signature = HMAC<SHA256>.authenticationCode(for: Data("\(header).\(payload)".utf8), using: SymmetricKey(data: Data(secretKey.utf8)))
        return "\(header).\(payload).\(encode(Data(signature)))"
    }

    /// Probes the account with a free read. Only a rejected key stops the list: Kling has no model endpoint, so any other
    /// answer from the probe (an unknown path, a busy server) must not hide the models.
    func listModels() async throws -> [DiscoveredModel] {
        let http = try http()
        do {
            switch auth {
            case .bearer: _ = try await http.get("/tasks?task_ids=0")
            case .signed: try Self.check(try await http.get("/v1/videos/text2video?pageNum=1&pageSize=1"))
            }
        } catch let e as AiException where e.error == .auth || e.error == .network || e.error == .quota { throw e }
        catch is CancellationError { throw CancellationError() }
        catch {}
        switch auth {
        case .bearer: return Self.bearerModels.map { DiscoveredModel(id: $0) }
        case .signed: return Self.signedModels.map { DiscoveredModel(id: $0) }
        }
    }

    func complete(_ request: CompletionRequest) async throws -> Completion { throw AiException.unsupported(.text) }

    func startVideo(_ r: VideoRequest) async throws -> String {
        switch auth {
        case .bearer: return try await startV4(r)
        case .signed: return try await startV1(r)
        }
    }

    func pollVideo(_ jobId: String) async throws -> VideoJobState {
        if jobId.hasPrefix(Self.bearerJobPrefix) { return try await pollV4(String(jobId.dropFirst(Self.bearerJobPrefix.count))) }
        return try await pollV1(jobId)
    }

    // MARK: Kling 4.0 (single key)

    /// Only characters a model name can have, because the model is part of the path.
    private static func safeModel(_ m: String) -> Bool { !m.isEmpty && m.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" } }

    /// Kling takes a picture as a URL or as plain Base64 ("fill in the relevant information directly"), without a `data:` prefix.
    static func imageField(_ img: ImageInput) -> String { b64(img.bytes) }

    /// The endpoint model for a clip with references or Elements. Kling 3.0's own endpoints take only frames; its Omni model takes
    /// `refer_image` and `element`, so the clip goes there. Kling 4.0 takes them on its own Omni endpoint.
    static func omniModel(for r: VideoRequest) -> String? {
        if r.model.hasPrefix("kling-4") || r.model.hasSuffix("-omni") { return r.model }
        if let m = r.options.omniModel?.trimmingCharacters(in: .whitespaces), !m.isEmpty { return m }
        if r.model.hasPrefix("kling-3") { return "kling-3.0-omni" }
        return nil
    }

    /// The JSON body and endpoint path of a clip (Kling 3.0 / 4.0 API with a single key). Kept apart from the network call so it can be
    /// checked in tests: the person's and the product's photos go only as `refer_image` or `element`, never as `first_frame`.
    static func v4Body(_ r: VideoRequest) throws -> (path: String, body: JSON) {
        guard safeModel(r.model) else { throw AiException(.invalidRequest, Msg.providerNoJobId()) }
        let isV3 = r.model.hasPrefix("kling-3")
        // Kling 3.0 makes 3 to 15 seconds, Kling 4.0 3 to 30.
        let longest = isV3 ? 15 : 30
        var settings: JSON = ["resolution": r.options.resolution ?? "720p", "duration": min(max(r.durationSeconds, 3), longest)]
        if isV3 {
            // One shot per clip: Kling 3.0 cuts a prompt into several shots by default.
            settings["multi_shot"] = r.options.multiShot
            // Silent by default: the voiceover and music are added on the phone, and a clip's own sound would break at every cut.
            settings["audio"] = r.options.audio ?? "off"
        } else if let audio = r.options.audio {
            settings["audio"] = audio
        }
        let ratio = r.aspectWidth == r.aspectHeight ? "1:1" : r.aspectWidth > r.aspectHeight ? "16:9" : "9:16"
        var body: JSON = [:]
        let path: String
        if !r.references.isEmpty || !r.elements.isEmpty {
            guard let omni = omniModel(for: r), safeModel(omni) else { throw AiException(.invalidRequest, Self.needsKling4) }
            path = "/omni-video/\(omni)"
            // A reference the prompt does not name yet is named once at the end, in positive words.
            let unnamed = r.references.filter { !r.prompt.contains("@\($0.id)") }.map { "@\($0.id) is \($0.role)" }
            let text = unnamed.isEmpty ? r.prompt : r.prompt + "\n\n" + unnamed.joined(separator: "; ") + "."
            var contents: [JSON] = [["type": "prompt", "text": text] as JSON]
            // The first frame is a still generated for this scene or the previous scene's cut, never an uploaded photo.
            if let img = r.referenceImage { contents.append(["type": "first_frame", "url": imageField(img)] as JSON) }
            for e in r.elements { contents.append(["type": "element", "element_id": e.elementId, "id": e.id] as JSON) }
            for ref in r.references { contents.append(["type": "refer_image", "url": imageField(ref.image), "id": ref.id] as JSON) }
            body["contents"] = contents
            // The shape comes from the first frame when there is one.
            if r.referenceImage == nil { settings["aspect_ratio"] = ratio }
        } else if let img = r.referenceImage {
            path = "/image-to-video/\(r.model)"
            body["contents"] = [["type": "prompt", "text": r.prompt] as JSON, ["type": "first_frame", "url": imageField(img)] as JSON]
        } else if r.model.hasSuffix("-omni") {
            path = "/omni-video/\(r.model)"
            body["contents"] = [["type": "prompt", "text": r.prompt] as JSON]
            settings["aspect_ratio"] = ratio
        } else {
            path = "/text-to-video/\(r.model)"
            body["prompt"] = r.prompt
            settings["aspect_ratio"] = ratio
        }
        body["settings"] = settings
        return (path, body)
    }

    private func startV4(_ r: VideoRequest) async throws -> String {
        let (path, body) = try Self.v4Body(r)
        let response = try await post(path, body)
        try Self.check(response)
        guard let id = response.obj("data")?.string("id") ?? response.string("id") else { throw AiException(.server, Msg.providerNoJobId()) }
        return Self.bearerJobPrefix + id
    }

    private func pollV4(_ id: String) async throws -> VideoJobState {
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return .failed(Msg.providerNoJobId()) }
        let http = try http()
        let response = try await http.get("/tasks?task_ids=\(id)")
        // `data` is a list of tasks; a single object is accepted too.
        guard let task = response.array("data").first ?? response.obj("data") else { return .running }
        switch task.string("status") {
        case "succeeded", "succeed", "success":
            guard let url = task.array("outputs").first?.string("url") else { return .failed(Msg.providerNoVideo()) }
            return .finished(bytes: try await http.getBytes(url), mimeType: "video/mp4")
        case "failed", "canceled", "cancelled":
            return .failed(Self.friendly(task.obj("error")?.string("message") ?? task.string("error") ?? task.string("message") ?? Msg.providerVideoFailed()))
        default: return .running
        }
    }

    // MARK: Kling v1 (accessKey:secretKey)

    private func startV1(_ r: VideoRequest) async throws -> String {
        // The v1 API makes 5 or 10 second clips: the shorter one that covers the scene, which is then cut to it.
        var body: JSON = ["model_name": r.model, "prompt": r.prompt, "duration": r.durationSeconds <= 5 ? "5" : "10"]
        let kind: String
        // The v1 API has no appearance references, and opening the clip on the photo would put the photo into the video.
        if r.references.contains(where: { $0.id == "presenter" }) || !r.elements.isEmpty { throw AiException(.invalidRequest, Self.needsKling4) }
        if let img = r.referenceImage {
            kind = "image2video"; body["image"] = b64(img.bytes)
        } else {
            kind = "text2video"
            body["aspect_ratio"] = r.aspectWidth == r.aspectHeight ? "1:1" : r.aspectWidth > r.aspectHeight ? "16:9" : "9:16"
        }
        let response = try await post("/v1/videos/\(kind)", body)
        try Self.check(response)
        guard let id = response.obj("data")?.string("task_id") else { throw AiException(.server, Msg.providerNoJobId()) }
        return "\(kind):\(id)"
    }

    private func pollV1(_ jobId: String) async throws -> VideoJobState {
        let parts = jobId.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, ["text2video", "image2video"].contains(parts[0]), parts[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return .failed(Msg.providerNoJobId())
        }
        let http = try http()
        let response = try await http.get("/v1/videos/\(parts[0])/\(parts[1])")
        try Self.check(response)
        let data = response.obj("data")
        switch data?.string("task_status") {
        case "succeed":
            guard let url = data?.obj("task_result")?.array("videos").first?.string("url") else { return .failed(Msg.providerNoVideo()) }
            return .finished(bytes: try await http.getBytes(url), mimeType: "video/mp4")
        case "failed": return .failed(Self.friendly(data?.string("task_status_msg") ?? Msg.providerVideoFailed()))
        default: return .running
        }
    }

    /// The v1 API answers 200 with a non-zero `code` for some refusals.
    private static func check(_ response: JSON) throws {
        guard let code = response.int64("code"), code != 0 else { return }
        let message = Self.friendly(response.string("message") ?? Msg.providerHttp(Int(code)))
        // 1301: content policy; 1302 and 1303: too many requests or too many tasks running at once.
        let kind: AiError = (1000...1004).contains(code) ? .auth : code == 1102 ? .quota : [1302, 1303].contains(code) ? .rateLimited : .invalidRequest
        throw AiException(kind, code == 1301 ? Self.moderationRefused : code == 1302 || code == 1303 ? Self.limitReached : String(message.prefix(300)))
    }

    static var needsKling4: String {
        localized("The presenter's face and the product photos need Kling 3.0 Omni or Kling 4.0 with a single API key. Choose kling-3.0 (or kling-4.0) in the provider settings: older models would have to show the uploaded photo at the start of the video.",
                  "Для лица ведущего и фото товара нужна модель Kling 3.0 Omni или Kling 4.0 с единым API-ключом. Выберите kling-3.0 (или kling-4.0) в настройках провайдера: старые модели показали бы загруженное фото в начале видео.",
                  uz: "Boshlovchi yuzi va tovar rasmlari uchun yagona API kalitli Kling 3.0 Omni yoki Kling 4.0 kerak. Provayder sozlamalarida kling-3.0 (yoki kling-4.0) ni tanlang: eski modellar yuklangan rasmni videoning boshida ko'rsatib qo'yadi.")
    }
    static var moderationRefused: String {
        localized("Kling refused this scene (content rules). Rewrite the scene without anything sensitive and try again.",
                  "Kling отклонил сцену (правила контента). Перепишите сцену без чувствительных деталей и повторите.",
                  uz: "Kling bu sahnani rad etdi (kontent qoidalari). Sahnani nozik tafsilotlarsiz qayta yozib, qayta urinib ko'ring.")
    }
    static var limitReached: String {
        localized("Kling is busy or your limit is reached. Wait a few minutes and tap Generate again: finished scenes are kept.",
                  "Kling занят или достигнут ваш лимит. Подождите несколько минут и нажмите «Создать» снова: готовые сцены сохраняются.",
                  uz: "Kling band yoki limitingiz tugagan. Bir necha daqiqa kutib, «Yaratish»ni qayta bosing: tayyor sahnalar saqlanadi.")
    }

    /// Kling reports refusals and limits in its own words; the owner gets a clear sentence instead.
    static func friendly(_ message: String) -> String {
        let l = message.lowercased()
        if ["sensitive", "moderation", "content polic", "content security", "violat", "违规", "审核"].contains(where: l.contains) { return moderationRefused }
        if ["rate limit", "too many", "concurren", "parallel", "overload"].contains(where: l.contains) { return limitReached }
        return message
    }

    /// A refusal that comes as an HTTP error gets the same clear sentence.
    private func post(_ path: String, _ body: JSON) async throws -> JSON {
        do { return try await http().post(path, body) }
        catch let e as AiException where e.error == .invalidRequest || e.error == .rateLimited {
            let nice = Self.friendly(e.message)
            if nice == e.message { throw e }
            throw AiException(e.error, nice, httpCode: e.httpCode)
        }
    }
}

/// Elements and scene stills, on the Kling API with a single key (the accessKey:secretKey pair is for the legacy API and has neither).
extension KlingClient: KlingStudioClient {
    private func bearerOnly() throws {
        if case .signed = auth { throw AiException(.invalidRequest, Self.needsKling4) }
    }

    /// A multi-image Element: the frontal photo and 1 to 3 others. Kling: name up to 20 characters, description up to 100.
    static func elementBody(_ r: ElementRequest) -> JSON {
        [
            "element_name": String(r.name.prefix(20)),
            "element_description": String(r.description.prefix(100)),
            "reference_type": "image_refer",
            "element_image_list": [
                "frontal_image": imageField(r.frontal),
                "refer_images": r.others.prefix(3).map { ["image_url": imageField($0)] as JSON },
            ] as JSON,
            "tag_list": [["tag_id": r.tag] as JSON],
        ]
    }

    func createElement(_ request: ElementRequest) async throws -> String {
        try bearerOnly()
        guard !request.others.isEmpty else {
            throw AiException(.invalidRequest, localized("A Kling Element needs at least two photos.", "Для Element в Kling нужно минимум два фото.", uz: "Kling Element uchun kamida ikkita rasm kerak."))
        }
        let response = try await post("/v1/general/advanced-custom-elements", Self.elementBody(request))
        try Self.check(response)
        guard let id = response.obj("data")?.string("task_id"), id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw AiException(.server, Msg.providerNoJobId())
        }
        return id
    }

    func pollElement(_ taskId: String) async throws -> ElementJobState {
        try bearerOnly()
        guard !taskId.isEmpty, taskId.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return .failed(Msg.providerNoJobId()) }
        let response = try await http().get("/v1/general/advanced-custom-elements/\(taskId)")
        try Self.check(response)
        let data = response.obj("data")
        switch data?.string("task_status") {
        case "succeed", "succeeded", "success":
            guard let element = data?.obj("task_result")?.array("elements").first?.string("element_id"), !element.isEmpty else { return .failed(Msg.providerNoJobId()) }
            return .finished(elementId: element)
        case "failed": return .failed(Self.friendly(data?.string("task_status_msg") ?? Msg.providerVideoFailed()))
        default: return .running
        }
    }

    /// Kling Image 3.0: one still of the scene with the Elements in it, never the uploaded photo itself.
    static func sceneFrameBody(_ r: SceneFrameRequest) throws -> (path: String, body: JSON) {
        guard safeModel(r.model) else { throw AiException(.invalidRequest, Msg.providerNoJobId()) }
        let ratio = r.aspectWidth == r.aspectHeight ? "1:1" : r.aspectWidth > r.aspectHeight ? "16:9" : "9:16"
        var contents: [JSON] = [["type": "prompt", "text": String(r.prompt.prefix(2500))] as JSON]
        for e in r.elements { contents.append(["type": "element", "element_id": e.elementId, "id": e.id] as JSON) }
        return ("/image-generation/\(r.model)", ["contents": contents, "settings": ["result_type": "single", "n": 1, "resolution": r.resolution, "aspect_ratio": ratio] as JSON])
    }

    func startSceneFrame(_ request: SceneFrameRequest) async throws -> String {
        try bearerOnly()
        let (path, body) = try Self.sceneFrameBody(request)
        let response = try await post(path, body)
        try Self.check(response)
        guard let id = response.obj("data")?.string("id") ?? response.string("id") else { throw AiException(.server, Msg.providerNoJobId()) }
        return id
    }

    func pollSceneFrame(_ jobId: String) async throws -> ImageJobState {
        try bearerOnly()
        guard !jobId.isEmpty, jobId.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return .failed(Msg.providerNoJobId()) }
        let http = try http()
        let response = try await http.get("/tasks?task_ids=\(jobId)")
        guard let task = response.array("data").first ?? response.obj("data") else { return .running }
        switch task.string("status") {
        case "succeeded", "succeed", "success":
            guard let url = task.array("outputs").first(where: { $0.string("type") == "image" || $0.string("type") == nil })?.string("url") else { return .failed(Msg.providerNoImage()) }
            return .finished(bytes: try await http.getBytes(url), mimeType: "image/png")
        case "failed", "canceled", "cancelled":
            return .failed(Self.friendly(task.string("message") ?? task.obj("error")?.string("message") ?? Msg.providerVideoFailed()))
        default: return .running
        }
    }
}

/// A new provider means one adapter struct and one line here.
public struct DefaultAiClientFactory: AiClientFactory {
    private let session: URLSession
    public init(session: URLSession = SharedHttp.session) { self.session = session }

    /// Every adapter adds its own `/v1` or `/v1beta` path. An address pasted with that part already on it ("https://api.openai.com/v1")
    /// would become ".../v1/v1/models" and answer "not found", so the version suffix, a pasted endpoint name and trailing slashes are dropped.
    public static func normalizedBase(_ address: String) -> String {
        var base = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            if base.hasSuffix("/") { base.removeLast(); continue }
            if base.hasSuffix("/v1") { base.removeLast(3); continue }
            if base.hasSuffix("/v1beta") { base.removeLast(7); continue }
            // A full endpoint pasted from the docs ("https://api.anthropic.com/v1/messages") is cut back to its host.
            if let tail = ["/chat/completions", "/messages", "/models", "/videos", "/images/generations", "/audio/speech"].first(where: base.hasSuffix) { base.removeLast(tail.count); continue }
            return base
        }
    }

    public func create(provider: AIProvider, apiKey: String) throws -> AiClient {
        let base = Self.normalizedBase(provider.baseUrl.trimmingCharacters(in: .whitespaces).isEmpty ? provider.type.defaultBaseUrl : provider.baseUrl)
        guard base.hasPrefix("https://") else { throw AiException(.notConfigured, Msg.providerNeedsHttps(provider.name)) }
        switch provider.type {
        case .anthropic: return AnthropicClient(session: session, baseUrl: base, apiKey: apiKey)
        case .openai, .groq, .openaiCompatible: return OpenAiClient(session: session, baseUrl: base, apiKey: apiKey)
        case .elevenlabs: return ElevenLabsClient(session: session, baseUrl: base, apiKey: apiKey)
        case .kling: return KlingClient(session: session, baseUrl: base, apiKey: apiKey)
        case .metaAi: return OpenAiClient(session: session, baseUrl: base, apiKey: apiKey, sendsImageSize: false)
        }
    }
}
