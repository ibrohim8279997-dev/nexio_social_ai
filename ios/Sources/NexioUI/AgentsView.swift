import SwiftUI
import NexioDomain

struct AgentsView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var instruction = ""
    @State private var running = false
    @State private var error: String?
    /// The instruction currently being run, kept so the owner can cancel it.
    @State private var work: Task<Void, Never>?
    /// Set while the "this costs money" confirmation is on screen.
    @State private var costNotice: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(AgentRole.main.title).font(.headline)
                        Text(AgentRole.main.summary).font(.footnote).foregroundStyle(.secondary)
                        TextField(t("Give the Main Agent a task", "Поставьте задачу главному агенту", "Bosh agentga topshiriq bering"), text: $instruction, axis: .vertical)
                            .lineLimit(2...6).nexioField().disabled(running)
                        ErrorBanner(message: error)
                        HStack {
                            Button { Task { await requestRun() } } label: {
                                if running { ProgressView() } else { Text(t("Run", "Запустить", "Ishga tushirish")) }
                            }
                            .buttonStyle(.nexioProminent).disabled(running || instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                            if running {
                                Button(role: .cancel) { work?.cancel() } label: { Text(tr("connect_cancel")) }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
                ApprovalsSection()
                ForEach(AgentRole.specialists, id: \.self) { role in
                    NavigationLink { AgentTasksView(role: role) } label: {
                        Card {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) { Text(role.title).font(.headline); Text(role.summary).font(.footnote).foregroundStyle(.secondary) }
                                Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                        }
                    }.foregroundStyle(.primary)
                }
                HStack {
                    Text(tr("shell_recent_activity")).font(.headline)
                    Spacer()
                    NavigationLink(tr("shell_see_all")) { ActivityLogView() }.font(.footnote)
                }
                RecentTasks(role: nil)
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_agents_title"))
        .confirmationDialog(t("Run this task?", "Запустить задачу?", "Vazifa ishga tushirilsinmi?"), isPresented: Binding(get: { costNotice != nil }, set: { if !$0 { costNotice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { run() }
            Button(tr("connect_cancel"), role: .cancel) {}
        } message: { Text(costNotice ?? "") }
    }

    /// Paid work starts only after the owner agrees, unless they turned the question off in Settings.
    private func requestRun() async {
        if let notice = await PaidRun.notice(app) { costNotice = notice } else { run() }
    }

    private func run() {
        let text = instruction
        running = true; error = nil
        // The engine writes every step to the database, so the list below fills in as the work goes on.
        work = Task {
            do { _ = try await app.engine.runInstruction(text); instruction = "" }
            catch is CancellationError { instruction = text }
            catch { self.error = error.localizedDescription }
            running = false; work = nil
        }
    }
}

/// Results the Quality Control agent could not clear. Nothing leaves this list without the owner's decision.
private struct ApprovalsSection: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: [AgentTask](), stream: { app.agents.observeActive() }) { active in
            let waiting = active.filter { $0.status == .waitingApproval }
            if !waiting.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("shell_agent_needs_review")).font(.headline)
                    ForEach(waiting) { task in
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                NavigationLink { TaskDetailView(task: task) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(task.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        if !task.reviewNotes.isEmpty { Text(task.reviewNotes).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                                    }
                                }.foregroundStyle(.primary)
                                ApprovalButtons(task: task)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ApprovalButtons: View {
    @EnvironmentObject private var app: AppContainer
    let task: AgentTask
    var body: some View {
        HStack {
            Button(tr("plan_post_approve")) { decide(.completed, log: t("Result approved", "Результат одобрен", "Natija tasdiqlandi")) }.buttonStyle(.nexioProminent)
            Button(t("Reject", "Отклонить", "Rad etish"), role: .destructive) { decide(.cancelled, log: t("Result rejected", "Результат отклонён", "Natija rad etildi")) }.buttonStyle(.bordered)
        }
    }

    private func decide(_ status: TaskStatus, log: String) {
        let id = task.id, title = task.title
        Task {
            try? await app.agents.setStatus(id, status, output: nil, notes: nil)
            try? await app.activity.log(log, detail: title)
        }
    }
}

struct RecentTasks: View {
    @EnvironmentObject private var app: AppContainer
    let role: AgentRole?
    var body: some View {
        Live(initial: [AgentTask](), stream: { role.map { app.agents.observeTasks(role: $0, limit: 50) } ?? app.agents.observeTasks(limit: 30) }) { tasks in
            if tasks.isEmpty { Text(t("No tasks yet.", "Задач пока нет.", "Hozircha vazifalar yo'q.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            ForEach(tasks) { t in
                NavigationLink { TaskDetailView(task: t) } label: {
                    Card {
                        AdaptiveStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(t.role.title).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Chip(text: t.status.label, color: t.status.color)
                        }
                    }
                }.foregroundStyle(.primary)
            }
        }
    }
}

struct AgentTasksView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    let role: AgentRole
    @State private var agent = Agent(role: .main)
    @State private var models: [AIModel] = []
    @State private var spend: ExpenseSummary?

    private var selectedModel: AIModel? { models.first { $0.id == agent.modelId } }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(t("Purpose", "Назначение", "Vazifasi")).font(.footnote).foregroundStyle(.secondary)
                        Text(role.summary)
                        HStack {
                            Chip(text: agent.enabled ? t("Enabled", "Включён", "Yoqilgan") : t("Disabled", "Выключен", "O'chirilgan"), color: agent.enabled ? Nexio.success : Color.secondary)
                            if let m = selectedModel { Chip(text: m.displayName) }
                        }
                        if let m = selectedModel { capabilities(m) }
                        else { Text(t("No model selected. The default provider's model is used.", "Модель не выбрана. Используется модель провайдера по умолчанию.", "Model tanlanmagan. Asosiy provayderning modeli ishlatiladi.")).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                usageCard
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(role.title, isOn: Binding(get: { agent.enabled }, set: { agent.enabled = $0; save() }))
                        modelPicker(t("Model", "Модель", "Model"), selection: Binding(get: { agent.modelId }, set: { agent.modelId = $0; save() }))
                        modelPicker(t("Fallback", "Запасная модель", "Zaxira model"), selection: Binding(get: { agent.fallbackModelId }, set: { agent.fallbackModelId = $0; save() }))
                        Text(t("Standing instructions", "Постоянные инструкции", "Doimiy ko'rsatmalar")).font(.footnote).foregroundStyle(.secondary)
                        TextField("…", text: Binding(get: { agent.extraInstructions }, set: { agent.extraInstructions = $0 }), axis: .vertical)
                            .lineLimit(2...6).nexioField().onSubmit(save)
                        Button(tr("connect_save")) { save() }.buttonStyle(.bordered)
                    }
                }
                RecentTasks(role: role)
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(role.title)
        .task { agent = (try? await app.agents.agent(role)) ?? Agent(role: role) }
        .task { for await m in app.providers.observeModels() { models = m.filter(\.selected) } }
        .task {
            for await rows in app.expenses.observeSince(NexioClock.system.monthStartMillis()) {
                spend = ExpenseSummary.of(rows.filter { $0.agentRole == role })
            }
        }
    }

    /// This month's usage by this agent, from the expense ledger. Estimated amounts stay marked as estimates.
    private var usageCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Usage this month", "Использование в этом месяце", "Shu oydagi sarf")).font(.footnote).foregroundStyle(.secondary)
                if let spend, spend.requests > 0 {
                    Text(app.displayCurrency.format(spend.total)).font(.title2.bold())
                    Text(t("\(spend.requests) requests · \(spend.inputTokens + spend.outputTokens) tokens",
                           "\(spend.requests) запросов · \(spend.inputTokens + spend.outputTokens) токенов",
                           "\(spend.requests) ta so'rov · \(spend.inputTokens + spend.outputTokens) token")).font(.footnote).foregroundStyle(.secondary)
                    if spend.estimated > 0 {
                        Text(t("\(app.displayCurrency.format(spend.estimated)) of this is estimated", "\(app.displayCurrency.format(spend.estimated)) из этого — оценка", "Shundan \(app.displayCurrency.format(spend.estimated)) taxminiy")).font(.footnote).foregroundStyle(Nexio.warning)
                    }
                } else {
                    Text(t("No usage recorded yet.", "Использование пока не записано.", "Hozircha sarf yozilmagan.")).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func capabilities(_ m: AIModel) -> some View {
        HStack(spacing: 6) {
            if m.supportsText { Chip(text: tr("connect_cap_text"), color: Nexio.accent) }
            if m.supportsVision { Chip(text: tr("connect_cap_image_analysis"), color: Nexio.accent) }
            if m.supportsImage { Chip(text: tr("connect_cap_image_generation"), color: Nexio.accent) }
            if m.supportsVideo { Chip(text: tr("connect_cap_video_generation"), color: Nexio.accent) }
            if m.supportsSpeech { Chip(text: tr("connect_cap_speech"), color: Nexio.accent) }
        }
    }

    private func modelPicker(_ title: String, selection: Binding<Int64?>) -> some View {
        Picker(title, selection: selection) {
            Text("—").tag(Int64?.none)
            ForEach(models) { Text($0.displayName).tag(Int64?.some($0.id)) }
        }
    }

    private func save() { let a = agent; Task { try? await app.agents.saveAgent(a) } }
}

struct TaskDetailView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    let task: AgentTask
    @State private var current: AgentTask?

    private var shown: AgentTask { current ?? task }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Chip(text: shown.role.title); Chip(text: shown.status.label, color: shown.status.color) }
                if !shown.reviewNotes.isEmpty { Card { Text(shown.reviewNotes).font(.footnote) } }
                Card { Text(shown.output.isEmpty ? "…" : shown.output).textSelection(.enabled) }
                if !shown.modelUsed.isEmpty { Text(shown.modelUsed).font(.caption).foregroundStyle(.secondary) }
                if shown.status == .waitingApproval { ApprovalButtons(task: shown) }
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(shown.title)
        .task {
            // Re-read so the status chip follows an approval or a task that is still running.
            while !Task.isCancelled {
                current = try? await app.agents.task(task.id)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Every step the agents took, newest first.
struct ActivityLogView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Live(initial: [ActivityEntry](), stream: { app.activity.observeActivity(limit: 200) }) { entries in
            List {
                if entries.isEmpty { Text(t("No activity yet.", "Пока нет активности.", "Hozircha faollik yo'q.")).foregroundStyle(.secondary) }
                ForEach(entries) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.subheadline.weight(.medium))
                        if !e.detail.isEmpty { Text(e.detail).font(.footnote).foregroundStyle(.secondary) }
                        Text(Date(timeIntervalSince1970: Double(e.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Nexio.card(scheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Nexio.background(scheme))
        }
        .navigationTitle(tr("shell_recent_activity"))
    }
}

extension SettingKeys {
    /// "1" (default) asks before each Main Agent run; "0" runs straight away.
    static let confirmPaidRuns = "confirm_paid_runs"
}
