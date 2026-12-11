import Foundation

private struct PlanStep: Decodable { var agent: String; var title: String; var brief: String }
private struct AgentPlan: Decodable {
    var summary = ""
    var steps: [PlanStep] = []
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        steps = try c.decodeIfPresent([PlanStep].self, forKey: .steps) ?? []
    }
    enum K: String, CodingKey { case summary, steps }
}

public struct Review: Sendable, Equatable { public var passed: Bool; public var notes: String }

/// Runs the agents. Specialists never reach the owner directly: their work goes through Quality
/// Control, which can send it back. Work still rejected after the retries is parked for the owner
/// as `waitingApproval` rather than silently accepted.
public final class AgentEngine: Sendable {
    public static let maxAttempts = 3
    private static let maxSteps = 6
    private static let titleLength = 80
    private static let memoryItems = 5

    private let gateway: AiGateway
    private let agents: AgentRepository
    private let brand: BrandRepository
    private let settings: SettingsRepository
    private let activity: ActivityRepository
    private let clock: NexioClock

    public init(gateway: AiGateway, agents: AgentRepository, brand: BrandRepository, settings: SettingsRepository, activity: ActivityRepository, clock: NexioClock = .system) {
        self.gateway = gateway; self.agents = agents; self.brand = brand; self.settings = settings; self.activity = activity; self.clock = clock
    }

    private func systemFor(_ role: AgentRole) async throws -> String {
        let profile = try await brand.get()
        let config = try await agents.agent(role)
        let memory = try await agents.recent(role, limit: Self.memoryItems).map { "- \($0.title)" }.joined(separator: "\n")
        var extra = config.extraInstructions
        if !memory.isEmpty { extra += "\nYour recent finished tasks, for continuity:\n" + memory }
        let language = try await settings.get(SettingKeys.contentLanguage) ?? profile?.languages ?? ""
        return AgentPrompts.system(role, brandContext: profile.map(BrandFields.context) ?? "", language: language, extra: extra)
    }

    private func ask(_ role: AgentRole, _ prompt: String, images: [ImageInput] = []) async throws -> GatewayCompletion {
        try await gateway.complete(role: role, system: try await systemFor(role), messages: [.user(prompt, images: images)],
                                   capability: images.isEmpty ? .text : .vision)
    }

    private func newTask(_ role: AgentRole, _ title: String, _ input: String, parentId: Int64?) async throws -> AgentTask {
        let now = clock.now()
        var task = AgentTask(parentId: parentId, role: role, title: title, input: input, status: .running, createdAt: now, updatedAt: now)
        task.id = try await agents.createTask(task)
        return task
    }

    /// One specialist task with its Quality Control loop. Returns the final task row.
    public func runSpecialist(_ role: AgentRole, title: String, brief: String, parentId: Int64? = nil,
                              images: [ImageInput] = [], check: (@Sendable (String) -> String?)? = nil) async throws -> AgentTask {
        guard try await agents.agent(role).enabled else { throw AiException(.notConfigured, Msg.agentTurnedOff(role.title)) }
        var task = try await newTask(role, title, brief, parentId: parentId)
        do {
            var result = try await ask(role, brief, images: images)
            var attempts = 1
            while true {
                let truncated: String? = result.truncated ? "The output was cut off before it finished." : nil
                let problem = truncated ?? check?(result.text) ?? ""
                let review = problem.isEmpty ? try await self.review(parentId: task.id, brief: brief, work: result.text, author: role)
                                             : Review(passed: false, notes: problem)
                task.output = result.text; task.attempts = attempts; task.modelUsed = result.modelLabel; task.reviewNotes = review.notes
                if review.passed { task.status = .completed; break }
                if attempts >= Self.maxAttempts { task.status = .waitingApproval; break }
                var pending = task; pending.status = .needsCorrection
                try await agents.updateTask(pending)
                result = try await ask(role, AgentPrompts.correction(brief: brief, work: result.text, notes: review.notes), images: images)
                attempts += 1
            }
            try await agents.updateTask(task)
            return task
        } catch is CancellationError {
            try? await agents.setStatus(task.id, .cancelled, output: nil, notes: Msg.stoppedBeforeFinishing())
            throw CancellationError()
        } catch let e as AiException {
            try? await agents.setStatus(task.id, .failed, output: nil, notes: e.message)
            throw e
        }
    }

    /// Runs a task for the Quality Control agent; an unreadable verdict never counts as a pass.
    private func review(parentId: Int64, brief: String, work: String, author: AgentRole) async throws -> Review {
        if author == .qualityControl { return Review(passed: true, notes: "") }
        if try await !agents.agent(.qualityControl).enabled { return Review(passed: true, notes: Msg.qcTurnedOff()) }
        var task = try await newTask(.qualityControl, Msg.taskReview(), work, parentId: parentId)
        let answer: GatewayCompletion
        do { answer = try await ask(.qualityControl, AgentPrompts.review(brief: brief, work: work)) }
        catch let e as AiException {
            try? await agents.setStatus(task.id, .failed, output: nil, notes: e.message)
            throw e
        }
        let review = Self.parseReview(answer.text)
        task.output = answer.text; task.reviewNotes = review.notes; task.modelUsed = answer.modelLabel
        task.status = .completed; task.attempts = 1
        try await agents.updateTask(task)
        return review
    }

    /// The owner's instruction: plan, delegate, review, summarise. Returns the Main Agent's task.
    public func runInstruction(_ instruction: String) async throws -> AgentTask {
        try await resume(createInstructionTask(instruction))
    }

    public func createInstructionTask(_ instruction: String) async throws -> Int64 {
        let first = instruction.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var task = try await newTask(.main, String(first.prefix(Self.titleLength)), instruction, parentId: nil)
        task.status = .queued
        try await agents.updateTask(task)
        return task.id
    }

    public func resume(_ taskId: Int64) async throws -> AgentTask {
        guard var task = try await agents.task(taskId) else { throw AiException(.invalidRequest, Msg.taskGone()) }
        // Background work restarts what the system stopped; only a queued task may spend money.
        if task.status != .queued { return task }
        task.status = .running
        return try await continueInstruction(task)
    }

    private func continueInstruction(_ main: AgentTask) async throws -> AgentTask {
        var task = main
        try await agents.updateTask(task)
        do {
            try await activity.log(Msg.logMainStarted(), detail: task.title)
            let plan = try await planFor(task)
            var results: [AgentTask] = []
            for step in plan.steps {
                guard let role = specialistOrNil(step.agent) else { continue }
                let context = results.map { "Result from \($0.role.titleEn) (\($0.title)):\n\($0.output)" }.joined(separator: "\n\n")
                var brief = "The owner's instruction: \(task.input)\nYour part: \(step.brief)\n"
                if !context.isEmpty { brief += "\nWork already done by others:\n" + context }
                results.append(try await runSpecialist(role, title: step.title, brief: brief, parentId: task.id))
            }
            let unresolved = results.filter { $0.status == .waitingApproval }
            let summary = try await ask(.main, summaryPrompt(task.input, results)).text
            task.output = summary
            task.status = unresolved.isEmpty ? .completed : .waitingApproval
            task.reviewNotes = unresolved.map { "\($0.role.title): \($0.reviewNotes)" }.joined(separator: "\n")
            try await agents.updateTask(task)
            try await activity.log(unresolved.isEmpty ? Msg.logMainFinished() : Msg.logMainNeedsReview(), detail: task.title)
            return task
        } catch is CancellationError {
            try? await agents.setStatus(task.id, .cancelled, output: nil, notes: Msg.stoppedBeforeFinishing())
            throw CancellationError()
        } catch let e as AiException {
            try? await agents.setStatus(task.id, .failed, output: nil, notes: e.message)
            try? await activity.log(Msg.logMainFailed(), detail: e.message)
            throw e
        }
    }

    private func planFor(_ task: AgentTask) async throws -> (summary: String, steps: [(agent: String, title: String, brief: String)]) {
        let prompt = "The owner's instruction:\n<instruction>\n\(task.input)\n</instruction>\n\n\(AgentPrompts.planFormat)"
        let answer = try await ask(.main, prompt)
        guard let plan = LenientJson.decode(AgentPlan.self, from: answer.text) else { throw AiException(.server, Msg.planUnreadable()) }
        return (plan.summary, plan.steps.prefix(Self.maxSteps).map { ($0.agent, $0.title, $0.brief) })
    }

    private func specialistOrNil(_ name: String) -> AgentRole? {
        AgentRole(rawValue: name.trimmingCharacters(in: .whitespaces).uppercased()).flatMap { $0 == .main || $0 == .qualityControl ? nil : $0 }
    }

    private func summaryPrompt(_ instruction: String, _ results: [AgentTask]) -> String {
        var out = "The owner asked: \(instruction)\n\n"
        for r in results { out += "\(r.role.titleEn) (\(r.status.rawValue)):\n\(r.output)\n\n" }
        out += "Give the owner the combined result. Clearly list anything that still needs their decision."
        return out
    }

    public static func parseReview(_ text: String) -> Review {
        let json = LenientJson.parse(text) as? [String: Any]
        let verdict = (json?["verdict"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        let notes = json?["notes"] as? String ?? ""
        switch verdict {
        case "pass": return Review(passed: true, notes: notes)
        case "reject": return Review(passed: false, notes: notes.trimmingCharacters(in: .whitespaces).isEmpty ? "Rejected without notes." : notes)
        default: return Review(passed: false, notes: "Quality Control returned an unreadable verdict.")
        }
    }
}
