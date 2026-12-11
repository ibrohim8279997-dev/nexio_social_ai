import Foundation

/// Everything the AI director may change: the shot list, the text layers, the sound. It is plain data, so every tool the
/// model calls only edits this value, and the owner can undo the whole session by putting the old value back.
public struct EditingState: Codable, Sendable, Equatable {
    public var scenes: [VideoScene]
    public var overlays: [TextOverlay]
    public var caption: String
    public var voiceoverText: String
    public var musicTrackId: Int64?
    public var musicVolume: Double
    public var voiceVolume: Double
    public init(scenes: [VideoScene] = [], overlays: [TextOverlay] = [], caption: String = "", voiceoverText: String = "", musicTrackId: Int64? = nil, musicVolume: Double = 0.25, voiceVolume: Double = 1) {
        self.scenes = scenes; self.overlays = overlays; self.caption = caption; self.voiceoverText = voiceoverText
        self.musicTrackId = musicTrackId; self.musicVolume = musicVolume; self.voiceVolume = voiceVolume
    }
}

public struct DirectorContext: Sendable {
    public var brief: String
    public var totalSeconds: Int
    public var aspect: String
    /// False for photo videos, where the shot list is the owner's photos and the director may not change it.
    public var allowScenes: Bool
    public var tracks: [MusicCandidate]
    public init(brief: String, totalSeconds: Int, aspect: String, allowScenes: Bool, tracks: [MusicCandidate]) {
        self.brief = brief; self.totalSeconds = totalSeconds; self.aspect = aspect; self.allowScenes = allowScenes; self.tracks = tracks
    }
}

/// What the director asks the owner to approve. It never starts either by itself: both can cost money or time.
public enum DirectorProposal: Sendable, Equatable {
    case generateClips([Int])    // scene numbers, 1-based
    case assemble
}

public struct ToolOutcome: Sendable, Equatable {
    public var result: String
    public var isError: Bool
    /// A line for the owner's list of what changed; nil for reads and refusals.
    public var action: String?
}

public enum EditingTools {
    public static let maxOverlays = 10
    public static let maxTextLength = 200

    private static func spec(_ name: String, _ description: String, _ properties: String = "", required: [String] = []) -> ToolSpec {
        let req = required.map { "\"\($0)\"" }.joined(separator: ",")
        return ToolSpec(name: name, description: description, schemaJson: "{\"type\":\"object\",\"properties\":{\(properties)},\"required\":[\(req)]}")
    }

    public static func specs(allowScenes: Bool) -> [ToolSpec] {
        var all = [spec("get_state", "Read the current shot list, text layers, caption, voiceover text and music.")]
        if allowScenes {
            all += [
                spec("add_scene", "Add a shot. `prompt` describes one self-contained shot for the AI video generator. `number` is where to insert it (1-based); omit to append.",
                     "\"prompt\":{\"type\":\"string\"},\"seconds\":{\"type\":\"integer\",\"description\":\"2 to 10\"},\"number\":{\"type\":\"integer\"}", required: ["prompt", "seconds"]),
                spec("update_scene", "Change the prompt and/or length of a shot. Changing the prompt discards its generated clip.",
                     "\"number\":{\"type\":\"integer\"},\"prompt\":{\"type\":\"string\"},\"seconds\":{\"type\":\"integer\"}", required: ["number"]),
                spec("remove_scene", "Remove a shot.", "\"number\":{\"type\":\"integer\"}", required: ["number"]),
                spec("move_scene", "Move a shot to another position.", "\"from\":{\"type\":\"integer\"},\"to\":{\"type\":\"integer\"}", required: ["from", "to"]),
                spec("propose_generate_clips", "Ask the owner to approve generating clips for these shots. This does not generate anything and costs nothing by itself.",
                     "\"numbers\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}}", required: ["numbers"]),
                spec("propose_assemble", "Ask the owner to approve joining the finished clips into the final video."),
            ]
        }
        all += [
            spec("add_text", "Show a line of text over the video between two moments (seconds).",
                 "\"text\":{\"type\":\"string\"},\"start\":{\"type\":\"number\"},\"end\":{\"type\":\"number\"},\"position\":{\"type\":\"string\",\"enum\":[\"top\",\"center\",\"bottom\"]}", required: ["text", "start", "end"]),
            spec("remove_text", "Remove a text layer by its number (1-based, as listed by get_state).", "\"number\":{\"type\":\"integer\"}", required: ["number"]),
            spec("set_caption", "Set the caption shown at the bottom for the whole video. Empty text removes it.", "\"text\":{\"type\":\"string\"}", required: ["text"]),
            spec("set_voiceover_text", "Set the text that will be read aloud as the voiceover. Empty text removes it.", "\"text\":{\"type\":\"string\"}", required: ["text"]),
            spec("set_music", "Choose one of the owner's own tracks by id (from the list in the request), or omit track_id for no music.", "\"track_id\":{\"type\":\"integer\"}"),
            spec("set_levels", "Set the voiceover and/or music level, 0 to 1.", "\"voice\":{\"type\":\"number\"},\"music\":{\"type\":\"number\"}"),
        ]
        return all
    }

    private static func int(_ args: [String: Any], _ key: String) -> Int? {
        if let n = args[key] as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) { return n.intValue }
        if let s = args[key] as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    private static func double(_ args: [String: Any], _ key: String) -> Double? {
        if let n = args[key] as? NSNumber { return n.doubleValue }
        if let s = args[key] as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    private static func string(_ args: [String: Any], _ key: String) -> String? {
        (args[key] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTextLength * 5)) }
    }
    private static func fail(_ message: String) -> ToolOutcome { ToolOutcome(result: message, isError: true, action: nil) }
    private static func ok(_ message: String, action: String? = nil) -> ToolOutcome { ToolOutcome(result: message, isError: false, action: action) }

    public static func describe(_ state: EditingState, context: DirectorContext) -> String {
        var out = ""
        if context.allowScenes {
            out += "Shots (\(state.scenes.count)):\n"
            for (i, s) in state.scenes.enumerated() { out += "  \(i + 1). \(s.seconds)s, \(s.clipMediaId == nil ? "no clip yet" : "clip ready"): \(s.prompt)\n" }
        }
        out += "Text layers (\(state.overlays.count)):\n"
        for (i, o) in state.overlays.enumerated() { out += "  \(i + 1). \"\(o.text)\" \(o.start)-\(o.end)s, \(o.position.rawValue)\n" }
        out += "Caption: \(state.caption.isEmpty ? "(none)" : state.caption)\n"
        out += "Voiceover text: \(state.voiceoverText.isEmpty ? "(none)" : state.voiceoverText)\n"
        out += "Music: \(state.musicTrackId.map { id in context.tracks.first { $0.id == id }?.name ?? "track \(id)" } ?? "(none)")\n"
        out += "Levels: voice \(state.voiceVolume), music \(state.musicVolume)"
        return out
    }

    /// Runs one tool on `state`. Every argument is checked; a bad call changes nothing and tells the model why.
    public static func apply(_ call: ToolCall, to state: inout EditingState, context: DirectorContext, proposals: inout [DirectorProposal]) -> ToolOutcome {
        let args = call.arguments
        let scenesAllowed = context.allowScenes
        func scene(_ key: String) -> Int? {
            guard let n = int(args, key), (1...max(state.scenes.count, 1)).contains(n), n <= state.scenes.count else { return nil }
            return n - 1
        }
        switch call.name {
        case "get_state":
            return ok(describe(state, context: context))

        case "add_scene" where scenesAllowed:
            guard state.scenes.count < VideoScene.maxScenes else { return fail("There are already \(VideoScene.maxScenes) shots, the maximum.") }
            guard let prompt = string(args, "prompt"), !prompt.isEmpty, let seconds = int(args, "seconds") else { return fail("add_scene needs a non-empty prompt and whole seconds.") }
            let new = VideoScene(prompt: prompt, seconds: seconds)
            let index = min(max((int(args, "number") ?? state.scenes.count + 1) - 1, 0), state.scenes.count)
            state.scenes.insert(new, at: index)
            return ok("Added as shot \(index + 1) (\(new.seconds)s).", action: "Added shot \(index + 1): \(prompt)")

        case "update_scene" where scenesAllowed:
            guard let i = scene("number") else { return fail("No such shot. There are \(state.scenes.count).") }
            var changes: [String] = []
            if let prompt = string(args, "prompt"), !prompt.isEmpty, prompt != state.scenes[i].prompt {
                state.scenes[i].prompt = prompt; state.scenes[i].clipMediaId = nil; state.scenes[i].failure = nil; changes.append("prompt")
            }
            if let seconds = int(args, "seconds") {
                let clamped = min(max(seconds, VideoScene.minSeconds), VideoScene.maxSeconds)
                if clamped != state.scenes[i].seconds { state.scenes[i].seconds = clamped; state.scenes[i].clipMediaId = nil; changes.append("length") }
            }
            return changes.isEmpty ? ok("Nothing to change.") : ok("Shot \(i + 1) updated (\(changes.joined(separator: ", "))).", action: "Changed shot \(i + 1): \(changes.joined(separator: ", "))")

        case "remove_scene" where scenesAllowed:
            guard let i = scene("number") else { return fail("No such shot. There are \(state.scenes.count).") }
            state.scenes.remove(at: i)
            return ok("Shot \(i + 1) removed.", action: "Removed shot \(i + 1)")

        case "move_scene" where scenesAllowed:
            guard let from = scene("from"), let toNumber = int(args, "to"), (1...state.scenes.count).contains(toNumber) else { return fail("Both positions must be existing shot numbers.") }
            let item = state.scenes.remove(at: from)
            state.scenes.insert(item, at: toNumber - 1)
            return ok("Moved.", action: "Moved shot \(from + 1) to position \(toNumber)")

        case "propose_generate_clips" where scenesAllowed:
            let raw = (args["numbers"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
            let numbers = Array(Set(raw.filter { (1...state.scenes.count).contains($0) })).sorted()
            guard !numbers.isEmpty else { return fail("Give existing shot numbers.") }
            proposals.append(.generateClips(numbers))
            return ok("Proposed to the owner; nothing is generated until they approve.", action: "Asks to generate clips for shots \(numbers.map(String.init).joined(separator: ", "))")

        case "propose_assemble" where scenesAllowed:
            proposals.append(.assemble)
            return ok("Proposed to the owner.", action: "Asks to join the clips into the final video")

        case "add_text":
            guard state.overlays.count < maxOverlays else { return fail("There are already \(maxOverlays) text layers, the maximum.") }
            guard let text = string(args, "text"), !text.isEmpty, text.count <= maxTextLength else { return fail("Text must be 1 to \(maxTextLength) characters.") }
            guard let start = double(args, "start"), let end = double(args, "end"), start >= 0, end > start else { return fail("start must be 0 or more and end must be after start.") }
            guard end <= Double(max(context.totalSeconds, 1)) + 0.5 else { return fail("end is past the end of the video (\(context.totalSeconds)s).") }
            let position = TextOverlay.Position(rawValue: (args["position"] as? String) ?? "bottom") ?? .bottom
            state.overlays.append(TextOverlay(text: text, start: start, end: end, position: position))
            return ok("Text layer \(state.overlays.count) added.", action: "Added text \"\(text)\" at \(start)-\(end)s")

        case "remove_text":
            guard let n = int(args, "number"), (1...max(state.overlays.count, 1)).contains(n), n <= state.overlays.count else { return fail("No such text layer. There are \(state.overlays.count).") }
            state.overlays.remove(at: n - 1)
            return ok("Removed.", action: "Removed text layer \(n)")

        case "set_caption":
            guard let text = string(args, "text"), text.count <= maxTextLength else { return fail("The caption must be at most \(maxTextLength) characters.") }
            state.caption = text
            return ok("Caption set.", action: text.isEmpty ? "Removed the caption" : "Set the caption: \(text)")

        case "set_voiceover_text":
            guard let text = string(args, "text"), text.count <= 2000 else { return fail("The voiceover text must be at most 2000 characters.") }
            state.voiceoverText = text
            return ok("Voiceover text set.", action: text.isEmpty ? "Removed the voiceover text" : "Wrote the voiceover text")

        case "set_music":
            if args["track_id"] == nil || args["track_id"] is NSNull { state.musicTrackId = nil; return ok("No music.", action: "Removed the music") }
            guard let id = int(args, "track_id"), let track = context.tracks.first(where: { Int($0.id) == id }) else { return fail("That track is not in the owner's library. Use an id from the list.") }
            state.musicTrackId = track.id
            return ok("Music set to \(track.name).", action: "Chose the music: \(track.name)")

        case "set_levels":
            var changed: [String] = []
            if let v = double(args, "voice") { state.voiceVolume = min(max(v, 0), 1); changed.append("voice \(state.voiceVolume)") }
            if let m = double(args, "music") { state.musicVolume = min(max(m, 0), 1); changed.append("music \(state.musicVolume)") }
            return changed.isEmpty ? fail("Give voice and/or music between 0 and 1.") : ok("Levels set.", action: "Set levels: \(changed.joined(separator: ", "))")

        default:
            return fail("Unknown or unavailable tool: \(call.name).")
        }
    }
}

public struct DirectorResult: Sendable {
    public var state: EditingState
    public var actions: [String]
    public var proposals: [DirectorProposal]
    /// What the model said when it finished.
    public var summary: String
    /// True when it was stopped by the limits instead of finishing.
    public var stoppedEarly: Bool
    /// "Provider / Model" that answered, so the owner can see which AI did the editing.
    public var modelLabel: String = ""
}

/// Lets the owner's chosen AI (Claude) edit the video by calling tools. The tools only change `EditingState`;
/// nothing is generated, bought, published or deleted, and the owner approves any paid step afterwards.
public struct EditingDirector: Sendable {
    public static let maxRounds = 8
    public static let maxCalls = 30
    public let gateway: AiGateway
    public init(gateway: AiGateway) { self.gateway = gateway }

    public static func system(allowScenes: Bool) -> String {
        """
        You are the Video agent of NEXIO SOCIAL AI acting as editing director for a short social video. You edit only by calling the tools you are given; \
        you cannot hear audio or watch video, you work from the text, numbers and names in the request. \(allowScenes ? "Each shot prompt must describe one self-contained shot, repeating details that must stay the same. " : "")\
        You cannot generate clips or spend money: to ask for that, use the propose tools, and the owner decides. Make the changes the owner asked for, then reply \
        with a short summary in the owner's language of what you changed and anything you recommend.
        """
    }

    public func run(instruction: String, state: EditingState, context: DirectorContext) async throws -> DirectorResult {
        var current = state
        var actions: [String] = [], proposals: [DirectorProposal] = []
        var calls = 0
        var modelLabel = ""
        var messages: [ChatMessage] = [.user(Self.prompt(instruction: instruction, state: state, context: context))]
        let tools = EditingTools.specs(allowScenes: context.allowScenes)
        for _ in 0..<Self.maxRounds {
            try Task.checkCancellation()
            let answer = try await gateway.complete(role: .video, system: Self.system(allowScenes: context.allowScenes), messages: messages, tools: tools)
            modelLabel = answer.modelLabel
            if answer.toolCalls.isEmpty {
                return DirectorResult(state: current, actions: actions, proposals: proposals, summary: answer.text.trimmingCharacters(in: .whitespacesAndNewlines), stoppedEarly: false, modelLabel: modelLabel)
            }
            messages.append(.assistant(answer.text, toolCalls: answer.toolCalls))
            var results: [ToolResult] = []
            for call in answer.toolCalls {
                calls += 1
                if calls > Self.maxCalls { results.append(ToolResult(callId: call.id, name: call.name, content: "Too many actions in one session. Stop and summarise.", isError: true)); continue }
                let outcome = EditingTools.apply(call, to: &current, context: context, proposals: &proposals)
                if let action = outcome.action { actions.append(action) }
                results.append(ToolResult(callId: call.id, name: call.name, content: outcome.result, isError: outcome.isError))
            }
            messages.append(.toolResults(results))
        }
        return DirectorResult(state: current, actions: actions, proposals: proposals, summary: "", stoppedEarly: true, modelLabel: modelLabel)
    }

    static func prompt(instruction: String, state: EditingState, context: DirectorContext) -> String {
        var out = "What the owner wants:\n<instruction>\n\(instruction)\n</instruction>\n\nVideo goal and script:\n<brief>\n\(context.brief)\n</brief>\nLength about \(context.totalSeconds) seconds, format \(context.aspect).\n\nCurrent state:\n\(EditingTools.describe(state, context: context))\n"
        if !context.tracks.isEmpty {
            out += "\nThe owner's own music tracks (measured on the phone, not listened to):\n"
            for c in context.tracks {
                out += "- id \(c.id): \"\(c.name)\", \(Int(c.features.durationSeconds.rounded())) s, \(c.features.tempoBpm.map { "\($0) BPM" } ?? "no steady beat"), energy \(c.features.energy)\n"
            }
        }
        return out
    }
}
