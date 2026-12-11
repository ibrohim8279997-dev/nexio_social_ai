import SwiftUI
import Charts
import NexioDomain

private enum InsightsRange: Int, CaseIterable, Identifiable {
    case week = 7, month = 30, quarter = 90
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .week: t("7 days", "7 дней", "7 kun")
        case .month: t("30 days", "30 дней", "30 kun")
        case .quarter: t("90 days", "90 дней", "90 kun")
        }
    }
    var since: Int64 { NexioClock.system.now() - Int64(rawValue) * 86_400_000 }
}

/// Figures Instagram returned for posts published through this app. Where Instagram returned nothing, the screen says so:
/// no number is estimated, and follower change is not shown because the app does not read account-level data.
struct InsightsView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var range = InsightsRange.month
    @State private var account: InstagramAccount?
    @State private var accountLoaded = false
    @State private var posts: [InstagramPost] = []
    @State private var titles: [Int64: String] = [:]
    @State private var records: [AnalyticsRecord] = []
    @State private var metric: String?
    @State private var syncing = false
    @State private var syncMessage: String?
    @State private var advice: String?
    @State private var adviceNotice: String?
    @State private var advising = false
    @State private var adviceError: String?

    private var latest: [AnalyticsRecord] { InsightsSummary.latest(records, since: range.since) }
    private var totals: [(metric: String, total: Double)] { InsightsSummary.totals(latest) }
    private var activeMetric: String? { metric ?? totals.first?.metric }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker(t("Period", "Период", "Davr"), selection: $range) { ForEach(InsightsRange.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                if !accountLoaded { ProgressView() }
                else if account == nil {
                    unavailable(t("Instagram is not connected", "Instagram не подключён", "Instagram ulanmagan"),
                                t("Insights come from your own Instagram account. Connect it first.", "Показатели берутся из вашего аккаунта Instagram. Сначала подключите его.", "Ko'rsatkichlar o'z Instagram akkauntingizdan olinadi. Avval uni ulang."))
                    NavigationLink { InstagramManagerView() } label: { Text(tr("shell_section_instagram")) }.buttonStyle(.bordered)
                }
                else if account?.needsReconnect == true { unavailable(t("Instagram needs to be reconnected", "Instagram нужно подключить заново", "Instagram qayta ulanishi kerak"),
                                                                    t("Instagram no longer accepts the saved access, so no new figures can be read.", "Instagram больше не принимает сохранённый доступ, новые показатели получить нельзя.", "Instagram saqlangan ruxsatni qabul qilmayapti, yangi ko'rsatkichlarni o'qib bo'lmaydi.")) }
                else { content }
            }
            .padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_analytics_title"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refresh() } } label: { if syncing { ProgressView() } else { Image(systemName: "arrow.clockwise") } }
                    .disabled(syncing || account == nil).accessibilityLabel(t("Refresh figures", "Обновить показатели", "Ko'rsatkichlarni yangilash"))
            }
        }
        .task { for await a in app.instagram.observeAccount() { account = a; accountLoaded = true } }
        .task { for await p in app.instagram.observePosts() { posts = p.filter { $0.state == .published } } }
        .task { for await items in app.content.observeAll() { titles = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.title) }) } }
        .task(id: range) { for await r in app.instagram.observeAnalytics(since: range.since) { records = r } }
        .confirmationDialog(t("Ask the Analytics Agent?", "Спросить агента аналитики?", "Tahlil agentidan so'raymi?"), isPresented: Binding(get: { adviceNotice != nil }, set: { if !$0 { adviceNotice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { adviceNotice = nil; Task { await askAgent() } }
            Button(tr("connect_cancel"), role: .cancel) { adviceNotice = nil }
        } message: { Text(adviceNotice ?? "") }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let syncMessage { Text(syncMessage).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        if posts.isEmpty {
            unavailable(t("Nothing published yet", "Пока ничего не опубликовано", "Hozircha hech narsa e'lon qilinmagan"),
                        t("Instagram returns figures for published posts only.", "Instagram возвращает показатели только для опубликованных постов.", "Instagram faqat e'lon qilingan postlar uchun ko'rsatkich qaytaradi."))
        } else if totals.isEmpty {
            unavailable(t("No figures yet", "Показателей пока нет", "Hozircha ko'rsatkichlar yo'q"),
                        t("Tap refresh to read them from Instagram. Some post types return no figures, and those are left out instead of guessed.", "Нажмите «обновить», чтобы получить их из Instagram. Для некоторых типов постов показателей нет, они пропускаются, а не угадываются.", "Instagram'dan o'qish uchun yangilashni bosing. Ba'zi post turlari uchun ko'rsatkich bo'lmaydi, ular taxmin qilinmasdan tashlab ketiladi."))
        } else {
            totalsCard
            chartCard
            postsCard
            adviceCard
        }
        Card { Text(t("Follower change is not shown: this app reads figures for individual posts, not account-level data.", "Изменение числа подписчиков не показано: приложение читает показатели отдельных постов, а не данные аккаунта.", "Obunachilar o'zgarishi ko'rsatilmaydi: ilova alohida postlar ko'rsatkichini o'qiydi, akkaunt darajasidagi ma'lumotni emas.")).font(.footnote).foregroundStyle(.secondary) }
    }

    private func unavailable(_ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).foregroundStyle(Nexio.primary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.vertical, 32)
    }

    private var totalsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("Totals for the period", "Итоги периода", "Davr jami")).font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                    ForEach(totals, id: \.metric) { row in
                        Button { metric = row.metric } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.total.formatted(.number.notation(.compactName))).font(.title3.bold())
                                Text(InsightsSummary.label(row.metric)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(activeMetric == row.metric ? Nexio.primary.opacity(0.25) : Nexio.backgroundSecondary(scheme), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    @ViewBuilder private var chartCard: some View {
        if let m = activeMetric {
            let series = InsightsSummary.daily(records, metric: m)
            let perPost = Array(InsightsSummary.perPost(latest, metric: m).prefix(8))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(InsightsSummary.label(m)).font(.headline)
                    if series.count >= 2 {
                        Chart(series, id: \.day) { LineMark(x: .value("Day", $0.day), y: .value("Total", $0.total)).foregroundStyle(Nexio.primary); PointMark(x: .value("Day", $0.day), y: .value("Total", $0.total)).foregroundStyle(Nexio.primary) }
                            .frame(height: 160)
                    } else {
                        Text(t("A trend line needs readings from at least two different days. Refresh again on another day.", "Для линии тренда нужны показания минимум за два разных дня. Обновите в другой день.", "Trend chizig'i uchun kamida ikki xil kundagi o'qishlar kerak. Boshqa kuni yana yangilang.")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !perPost.isEmpty {
                        Chart(perPost, id: \.mediaId) { BarMark(x: .value("Value", $0.value), y: .value("Post", label(for: $0.mediaId))).foregroundStyle(Nexio.accent) }
                            .frame(height: CGFloat(perPost.count) * 30 + 20)
                    }
                }
            }
        }
    }

    private var postsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("Post performance", "Результаты постов", "Postlar natijasi")).font(.headline)
                ForEach(posts.prefix(30)) { post in
                    NavigationLink { PostInsightsDetail(post: post, title: titles[post.contentItemId] ?? "—", records: records) } label: {
                        HStack {
                            Text(titles[post.contentItemId] ?? "—").lineLimit(1)
                            Spacer()
                            if let m = activeMetric, let v = latest.first(where: { $0.mediaId == post.publishedMediaId && $0.metric == m })?.value {
                                Text(v.formatted(.number.notation(.compactName))).foregroundStyle(.secondary).monospacedDigit()
                            } else { Text("—").foregroundStyle(.secondary) }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                        }.accessibilityElement(children: .combine)
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var adviceCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("Recommendations", "Рекомендации", "Tavsiyalar")).font(.headline)
                if let advice {
                    Text(advice).font(.subheadline).textSelection(.enabled)
                    Text(t("Based on exactly these figures:", "Основано именно на этих показателях:", "Aynan shu ko'rsatkichlarga asoslangan:")).font(.caption.weight(.semibold))
                    Text(evidence).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if let adviceError { Text(adviceError).font(.footnote).foregroundStyle(Nexio.danger) }
                Button { Task { adviceNotice = await PaidRun.notice(app) ?? ""; if adviceNotice == "" { adviceNotice = nil; await askAgent() } } } label: {
                    if advising { ProgressView() } else { Label(t("Ask the Analytics Agent", "Спросить агента аналитики", "Tahlil agentidan so'rash"), systemImage: "sparkles") }
                }.disabled(advising)
                Text(t("The agent sees only the figures above, and its answer is labelled as advice, not fact.", "Агент видит только показатели выше, его ответ — совет, а не факт.", "Agent faqat yuqoridagi ko'rsatkichlarni ko'radi, uning javobi maslahat, fakt emas.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Actions

    private var evidence: String {
        var lines = totals.map { "\(InsightsSummary.label($0.metric)): \(Int($0.total))" }
        lines.insert("Period: last \(range.rawValue) days, \(posts.count) published posts", at: 0)
        return lines.joined(separator: "\n")
    }

    private func label(for mediaId: String) -> String {
        guard let post = posts.first(where: { $0.publishedMediaId == mediaId }) else { return mediaId }
        return String((titles[post.contentItemId] ?? mediaId).prefix(18))
    }

    private func refresh() async {
        syncing = true; syncMessage = nil
        do {
            let n = try await app.instagramAnalytics.sync()
            syncMessage = n > 0 ? t("\(n) readings saved.", "Сохранено показаний: \(n).", "\(n) ta o'qish saqlandi.") : t("Instagram returned no figures.", "Instagram не вернул показателей.", "Instagram ko'rsatkich qaytarmadi.")
        } catch { syncMessage = error.localizedDescription }
        syncing = false
    }

    private func askAgent() async {
        advising = true; adviceError = nil
        let brief = "These are real Instagram figures for the owner's published posts. Give three short, concrete recommendations and say which figure supports each. Do not invent numbers.\n" + evidence
        do { advice = try await app.engine.runSpecialist(.analytics, title: t("Analytics review", "Анализ показателей", "Ko'rsatkichlar tahlili"), brief: brief).output }
        catch is CancellationError {}
        catch { adviceError = error.localizedDescription }
        advising = false
    }
}

struct PostInsightsDetail: View {
    @Environment(\.colorScheme) private var scheme
    let post: InstagramPost
    let title: String
    let records: [AnalyticsRecord]

    var body: some View {
        let mine = InsightsSummary.latest(records.filter { $0.mediaId == post.publishedMediaId }, since: 0).sorted { $0.metric < $1.metric }
        List {
            Section {
                if mine.isEmpty { Text(t("Instagram returned no figures for this post.", "Instagram не вернул показателей для этого поста.", "Instagram bu post uchun ko'rsatkich qaytarmadi.")).foregroundStyle(.secondary) }
                ForEach(mine, id: \.metric) { r in
                    HStack {
                        Text(InsightsSummary.label(r.metric))
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(r.value.formatted()).monospacedDigit()
                            Text(Date(timeIntervalSince1970: Double(r.capturedAt) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }.accessibilityElement(children: .combine)
                }
            } footer: { Text(t("Each figure shows when it was read from Instagram.", "У каждого показателя указано, когда он получен из Instagram.", "Har bir ko'rsatkichda uning Instagram'dan qachon o'qilgani ko'rsatilgan.")) }
            if let link = post.permalink, let url = URL(string: link) { Section { Link(t("Open on Instagram", "Открыть в Instagram", "Instagram'da ochish"), destination: url) } }
        }
        .listRowBackground(Nexio.card(scheme))
        .scrollContentBackground(.hidden)
        .background(Nexio.background(scheme))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
