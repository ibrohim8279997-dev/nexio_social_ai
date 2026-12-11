import SwiftUI
import NexioDomain

struct DashboardView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @AppStorage("theme") private var theme = "dark"

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                GreetingHeader()
                NoticesSection()
                SetupSection()
                AgentStatusCard()
                MonthlyContentCard()
                SpendCard()
                CreatedMediaCard()
                UpcomingCard()
                QuickActionsCard()
                ActivityCard()
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_dashboard_title"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsView(theme: $theme) } label: {
                    Image(systemName: "gearshape").accessibilityLabel(tr("shell_tab_settings_title"))
                }
            }
        }
    }
}

/// Greeting and the workspace's business name. Nothing is shown for a brand that has not been described yet.
private struct GreetingHeader: View {
    @EnvironmentObject private var app: AppContainer

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: t("Good morning", "Доброе утро", "Xayrli tong")
        case 12..<18: t("Good afternoon", "Добрый день", "Xayrli kun")
        default: t("Good evening", "Добрый вечер", "Xayrli kech")
        }
    }

    var body: some View {
        Live(initial: BrandProfile?.none, stream: { app.brand.observe() }) { brand in
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting).font(.title2.bold())
                if let name = brand?.businessName, !name.isEmpty {
                    Text(name).font(.subheadline).foregroundStyle(Nexio.accent)
                } else {
                    Text(Brand.slogan).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct NoticesSection: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: [AppNotice](), stream: { app.activity.observeNotices() }) { notices in
            ForEach(notices) { n in
                Card {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(n.title).font(.headline)
                            Text(n.body).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(tr("shell_dismiss")) { Task { try? await app.activity.dismiss(n.id) } }.font(.footnote)
                    }
                }
            }
        }
    }
}

/// What the owner still has to do before the agents can work: business details and a provider.
private struct SetupSection: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: (BrandProfile?.none, [AIProvider]()), stream: { combined() }) { state in
            let (brand, providers) = state
            if brand?.interviewCompletedAt == nil {
                NavigationLink { BrandProfileView(interview: true) } label: {
                    setupCard(tr("shell_setup_interview_title"), tr("shell_setup_interview_text"), "person.text.rectangle")
                }.buttonStyle(.plain)
            } else if brand?.lastMonthlyReview != NexioClock.system.currentYearMonth().description {
                NavigationLink { BrandProfileView(monthly: true) } label: {
                    setupCard(tr("shell_setup_monthly_title"), tr("shell_setup_monthly_text"), "calendar.badge.clock")
                }.buttonStyle(.plain)
            }
            if providers.isEmpty {
                NavigationLink { ApiManagerView() } label: {
                    setupCard(tr("shell_setup_provider_title"), tr("shell_setup_provider_text"), "key")
                }.buttonStyle(.plain)
            }
        }
    }

    private func combined() -> AsyncStream<(BrandProfile?, [AIProvider])> {
        let brandStream = app.brand.observe()
        let providerStream = app.providers.observeProviders()
        return AsyncStream { continuation in
            // Both child tasks run on the main actor, so the shared state needs no locking.
            let task = Task { @MainActor in
                var brand: BrandProfile?; var providers: [AIProvider] = []
                let t1 = Task { @MainActor in for await b in brandStream { brand = b; continuation.yield((brand, providers)) } }
                let t2 = Task { @MainActor in for await p in providerStream { providers = p; continuation.yield((brand, providers)) } }
                await withTaskCancellationHandler { _ = await (t1.value, t2.value) } onCancel: { t1.cancel(); t2.cancel() }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func setupCard(_ title: String, _ text: String, _ icon: String) -> some View {
        Card {
            AdaptiveStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(Nexio.primary).accessibilityHidden(true)
                VStack(alignment: .leading) { Text(title).font(.headline); Text(text).font(.subheadline).foregroundStyle(.secondary) }
                Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }.foregroundStyle(.primary)
    }
}

/// Main Agent: working, waiting for the owner, or idle. Tapping opens the Agents tab.
private struct AgentStatusCard: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: [AgentTask](), stream: { app.agents.observeActive() }) { active in
            let running = active.first { $0.status == .running }
            let waiting = active.filter { $0.status == .waitingApproval }.count
            Button { app.selectedTab = 1 } label: {
                Card {
                    HStack(alignment: .top, spacing: 12) {
                        Circle().fill(running != nil ? Nexio.primary : waiting > 0 ? Nexio.warning : Color.gray).frame(width: 10, height: 10).padding(.top, 6)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            if let running {
                                Text(tr("shell_agent_working", AgentRole.main.title as NSString)).font(.headline)
                                Text(running.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            } else if waiting > 0 {
                                Text(tr("shell_agent_needs_review")).font(.headline)
                                Text(tr("shell_agent_waiting", waiting)).font(.subheadline).foregroundStyle(.secondary)
                            } else {
                                Text(tr("shell_agent_idle", AgentRole.main.title as NSString)).font(.headline)
                                Text(tr("shell_agent_no_task")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                }
            }.buttonStyle(.plain).accessibilityElement(children: .combine)
        }
    }
}

/// This month's content by status. Counts come from the database; an empty month shows an empty state, not zeros dressed up as progress.
private struct MonthlyContentCard: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dynamicTypeSize) private var typeSize
    private let clock = NexioClock.system

    private func inMonth(_ item: ContentItem) -> Bool {
        let start = clock.monthStartMillis()
        let next = clock.calendar.date(byAdding: .month, value: 1, to: Date(timeIntervalSince1970: Double(start) / 1000))!
        let end = Int64(next.timeIntervalSince1970 * 1000)
        let at = item.scheduledAt ?? item.createdAt
        return at >= start && at < end
    }

    var body: some View {
        Live(initial: [ContentItem](), stream: { app.content.observeAll() }) { all in
            let items = all.filter(inMonth)
            let count = { (s: ContentStatus) in items.filter { $0.status == s }.count }
            let published = count(.published)
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("shell_monthly_content")).font(.headline)
                    if items.isEmpty {
                        Text(tr("shell_nothing_scheduled")).font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ProgressView(value: Double(published), total: Double(items.count)).tint(Nexio.success)
                            .accessibilityLabel(tr("shell_monthly_content"))
                            .accessibilityValue(tr("shell_monthly_published", published, items.count))
                        Text(tr("shell_monthly_published", published, items.count)).font(.footnote).foregroundStyle(.secondary)
                        // At accessibility text sizes four columns no longer fit, so the counts stack.
                        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))) {
                            stat(.scheduled, count(.scheduled), Nexio.primaryText)
                            stat(.published, published, Nexio.success)
                            stat(.draft, count(.draft), .secondary)
                            stat(.failed, count(.failed), Nexio.danger)
                        }
                    }
                }
            }
        }
    }

    private func stat(_ status: ContentStatus, _ n: Int, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title3.bold()).foregroundStyle(color)
            Text(status.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Month-to-date AI spend against the budget. Estimated spend is labelled as estimated.
private struct SpendCard: View {
    @EnvironmentObject private var app: AppContainer
    @State private var budget: MonthlyBudget?
    private let clock = NexioClock.system

    var body: some View {
        Live(initial: [ExpenseRecord](), stream: { app.expenses.observeSince(clock.monthStartMillis()) }) { rows in
            let summary = ExpenseSummary.of(rows)
            NavigationLink { ExpensesView() } label: {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("shell_expenses_month")).font(.subheadline).foregroundStyle(.secondary)
                        Text(app.displayCurrency.format(summary.total)).font(.largeTitle.bold())
                        if summary.estimated > 0 {
                            Text(t("Includes \(app.displayCurrency.format(summary.estimated)) estimated, not a verified charge",
                                   "Включая \(app.displayCurrency.format(summary.estimated)) оценки, не подтверждённый счёт",
                                   "Shundan \(app.displayCurrency.format(summary.estimated)) taxminiy, tasdiqlangan to'lov emas"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let budget, budget.budget > 0 {
                            let fraction = summary.total / budget.budget
                            ProgressView(value: min(fraction, 1)).tint(fraction >= 1 ? Nexio.danger : fraction * 100 >= Double(budget.warningPercent) ? Nexio.warning : Nexio.primary)
                                .accessibilityLabel(tr("shell_expenses_month"))
                                .accessibilityValue("\(Int(fraction * 100))%")
                            Text(tr("shell_of_budget", app.displayCurrency.format(budget.budget, recordedIn: budget.currency) as NSString)).font(.footnote).foregroundStyle(.secondary)
                        }
                        if summary.unpricedRequests > 0 {
                            Text(tr("shell_unpriced_requests", summary.unpricedRequests)).font(.footnote).foregroundStyle(Nexio.warning)
                        }
                    }
                }
            }.foregroundStyle(.primary)
        }
        .task {
            let key = clock.currentYearMonth().description
            if let own = try? await app.expenses.budgetFor(key) { budget = own; return }
            budget = try? await app.expenses.budgetFor(MonthlyBudget.defaultKey)
        }
    }
}

/// Images and videos the app created (AI generated or rendered here), not the owner's uploads.
private struct CreatedMediaCard: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Live(initial: [MediaFile](), stream: { app.media.observeAll() }) { files in
            let images = files.filter { $0.kind == .image && $0.source == .aiGenerated }.count
            let videos = files.filter { $0.kind == .video && $0.source != .uploaded }.count
            Card {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())) {
                    counter(images, tr("shell_stat_images"), "photo")
                    if !typeSize.isAccessibilitySize { Divider() }
                    counter(videos, tr("shell_stat_videos"), "film")
                }
            }
        }
    }

    private func counter(_ n: Int, _ label: String, _ icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).foregroundStyle(Nexio.accent).accessibilityHidden(true)
            Text("\(n)").font(.title2.bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct UpcomingCard: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: [ContentItem](), stream: { app.content.observeUpcoming(now: NexioClock.system.now(), limit: 3) }) { items in
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("shell_upcoming_posts")).font(.headline)
                    if items.isEmpty { Text(tr("shell_nothing_scheduled")).foregroundStyle(.secondary) }
                    ForEach(items) { item in
                        HStack {
                            Text(item.title).lineLimit(1)
                            Spacer()
                            if let at = item.scheduledAt {
                                Text(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct QuickActionsCard: View {
    @EnvironmentObject private var app: AppContainer
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("shell_quick_actions")).font(.headline)
            LazyVGrid(columns: columns, spacing: 10) {
                Button { app.selectedTab = 1 } label: { tile(tr("shell_action_create_content"), "square.and.pencil") }
                Button { app.selectedTab = 3 } label: { tile(tr("shell_action_generate_video"), "film") }
                Button { app.selectedTab = 2 } label: { tile(tr("shell_action_open_calendar"), "calendar") }
                NavigationLink { InstagramManagerView() } label: {
                    tile(t("Connect Instagram", "Подключить Instagram", "Instagram'ni ulash"), "camera")
                }
                NavigationLink { ExpensesView() } label: { tile(tr("shell_action_view_expenses"), "creditcard") }
            }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ title: String, _ icon: String) -> some View {
        Card {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Nexio.primary).accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.primary)
    }
}

private struct ActivityCard: View {
    @EnvironmentObject private var app: AppContainer
    var body: some View {
        Live(initial: [ActivityEntry](), stream: { app.activity.observeActivity(limit: 8) }) { entries in
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(tr("shell_recent_activity")).font(.headline)
                        Spacer()
                        NavigationLink(tr("shell_see_all")) { ActivityLogView() }.font(.footnote)
                    }
                    if entries.isEmpty { Text(t("No activity yet.", "Пока нет активности.", "Hozircha faollik yo'q.")).foregroundStyle(.secondary) }
                    ForEach(entries) { e in
                        VStack(alignment: .leading) {
                            Text(e.title).font(.subheadline.weight(.medium))
                            if !e.detail.isEmpty { Text(e.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                }
            }
        }
    }
}
