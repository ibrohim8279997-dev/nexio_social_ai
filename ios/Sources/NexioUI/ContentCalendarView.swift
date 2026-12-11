import SwiftUI
import NexioDomain

extension ContentStatus {
    var color: Color {
        switch self {
        case .draft: .secondary
        case .review: Nexio.warning
        case .approved: Nexio.accent
        case .scheduled, .publishing: Nexio.primaryText
        case .published: Nexio.success
        case .failed: Nexio.danger
        }
    }
}

private enum CalendarMode: String, CaseIterable, Identifiable {
    case month, week, agenda
    var id: String { rawValue }
    var title: String {
        switch self {
        case .month: t("Month", "Месяц", "Oy")
        case .week: t("Week", "Неделя", "Hafta")
        case .agenda: t("Agenda", "Повестка", "Rejalar")
        }
    }
}

/// Posts by month, week or agenda. A post shows "scheduled" only for what this app will publish itself; nothing here means
/// Instagram has accepted it, which only the publishing screen can say.
struct ContentCalendarView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var items: [ContentItem] = []
    @State private var media: [Int64: MediaFile] = [:]
    @State private var mode = CalendarMode.month
    @State private var anchor = Date()
    @State private var selectedDay: Date?
    @State private var statusFilter: ContentStatus?
    @State private var newPost = false
    @State private var aiDraft = false
    @State private var rescheduling: ContentItem?
    @State private var planNotice: String?
    @State private var planning = false
    @State private var planMessage: String?
    @State private var planTask: Task<Void, Never>?

    private let cal = Calendar.current

    private var filtered: [ContentItem] { items.filter { statusFilter == nil || $0.status == statusFilter } }
    private var dated: [ContentItem] { filtered.filter { $0.scheduledAt != nil }.sorted { ($0.scheduledAt ?? 0) < ($1.scheduledAt ?? 0) } }
    private var undated: [ContentItem] { filtered.filter { $0.scheduledAt == nil } }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker(t("View", "Вид", "Ko'rinish"), selection: $mode) { ForEach(CalendarMode.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                if mode != .agenda { navigator }
                if let planMessage { Text(planMessage).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                if planning {
                    HStack { ProgressView(); Text(t("Planning with the agents…", "Планирование с агентами…", "Agentlar bilan rejalashtirilmoqda…")).font(.footnote)
                        Spacer(); Button(tr("connect_cancel")) { planTask?.cancel() }.font(.footnote) }
                }
                switch mode {
                case .month: monthView
                case .week: weekView
                case .agenda: agendaView
                }
                if !undated.isEmpty { section(t("No date yet", "Без даты", "Sanasiz"), undated) }
                if items.isEmpty { empty }
            }
            .padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_calendar_title"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button(t("All statuses", "Все статусы", "Barcha holatlar")) { statusFilter = nil }
                    ForEach(ContentStatus.allCases, id: \.self) { s in Button(s.label) { statusFilter = s } }
                } label: {
                    Label(statusFilter?.label ?? t("Filter", "Фильтр", "Filtr"), systemImage: statusFilter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { newPost = true } label: { Label(t("New post", "Новый пост", "Yangi post"), systemImage: "square.and.pencil") }
                    Button { aiDraft = true } label: { Label(t("Draft one with AI", "Черновик от ИИ", "AI bilan qoralama"), systemImage: "sparkles") }
                    Button { Task { planNotice = await PaidRun.notice(app) ?? "" } } label: { Label(t("Plan this month with AI", "Спланировать месяц с ИИ", "Oyni AI bilan rejalash"), systemImage: "calendar.badge.plus") }
                } label: { Image(systemName: "plus") }.accessibilityLabel(t("Add", "Добавить", "Qo'shish"))
            }
        }
        .sheet(isPresented: $newPost) { NavigationStack { ContentDetailView(itemId: nil, startDate: selectedDay) } }
        .sheet(isPresented: $aiDraft) { NavigationStack { AIDraftSheet(date: selectedDay) } }
        .sheet(item: $rescheduling) { item in NavigationStack { RescheduleSheet(item: item) } }
        .confirmationDialog(t("Plan this month?", "Спланировать месяц?", "Oy rejalashtirilsinmi?"), isPresented: Binding(get: { planNotice != nil }, set: { if !$0 { planNotice = nil } }), titleVisibility: .visible) {
            Button(t("Plan", "Спланировать", "Rejalash")) { planMonth() }
            Button(tr("connect_cancel"), role: .cancel) {}
        } message: { Text((planNotice ?? "").isEmpty ? t("The Marketing and Content agents will draft posts for review.", "Агенты маркетинга и контента подготовят посты на проверку.", "Marketing va Kontent agentlari postlarni tekshiruv uchun tayyorlaydi.") : planNotice ?? "") }
        .task { for await all in app.content.observeAll() { items = all } }
        .task { for await all in app.media.observeAll() { media = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }) } }
    }

    // MARK: Navigation header

    private var navigator: some View {
        HStack {
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel(t("Previous", "Назад", "Oldingi"))
            Spacer()
            Text(headerTitle).font(.headline)
            Spacer()
            Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel(t("Next", "Вперёд", "Keyingi"))
        }
    }

    private var headerTitle: String {
        if mode == .week, let w = cal.dateInterval(of: .weekOfYear, for: anchor) {
            return "\(w.start.formatted(.dateTime.day().month(.abbreviated))) – \(w.end.addingTimeInterval(-1).formatted(.dateTime.day().month(.abbreviated)))"
        }
        return anchor.formatted(.dateTime.month(.wide).year())
    }

    private func shift(_ n: Int) {
        anchor = cal.date(byAdding: mode == .week ? .weekOfYear : .month, value: n, to: anchor) ?? anchor
        selectedDay = nil
    }

    // MARK: Month

    private var monthView: some View {
        let days = monthDays()
        let symbols = cal.shortStandaloneWeekdaySymbols
        let order = (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
        return VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(order, id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                ForEach(days.indices, id: \.self) { i in
                    if let day = days[i] { dayCell(day) } else { Color.clear.frame(height: 44) }
                }
            }
            if let selectedDay { section(selectedDay.formatted(date: .complete, time: .omitted), itemsOn(selectedDay)) }
            else { section(t("This month", "В этом месяце", "Shu oyda"), dated.filter { cal.isDate(date($0), equalTo: anchor, toGranularity: .month) }) }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let todays = itemsOn(day)
        let isSelected = selectedDay.map { cal.isDate($0, inSameDayAs: day) } ?? false
        let isToday = cal.isDateInToday(day)
        return Button { selectedDay = isSelected ? nil : day } label: {
            VStack(spacing: 3) {
                Text("\(cal.component(.day, from: day))").font(.callout.weight(isToday ? .bold : .regular))
                HStack(spacing: 2) {
                    ForEach(Array(todays.prefix(3).enumerated()), id: \.offset) { _, item in Circle().fill(item.status.color).frame(width: 5, height: 5) }
                }.frame(height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? Nexio.primary.opacity(0.25) : isToday ? Nexio.card(scheme) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), \(t("\(todays.count) posts", "постов: \(todays.count)", "\(todays.count) ta post"))")
    }

    private func monthDays() -> [Date?] {
        guard let interval = cal.dateInterval(of: .month, for: anchor), let count = cal.range(of: .day, in: .month, for: anchor)?.count else { return [] }
        let first = cal.component(.weekday, from: interval.start)
        let lead = (first - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<count).compactMap { cal.date(byAdding: .day, value: $0, to: interval.start) }
    }

    // MARK: Week and agenda

    private var weekView: some View {
        let start = cal.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
        return VStack(spacing: 12) {
            ForEach(0..<7, id: \.self) { offset in
                if let day = cal.date(byAdding: .day, value: offset, to: start) {
                    section(day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)), itemsOn(day), emptyText: "—")
                }
            }
        }
    }

    private var agendaView: some View {
        let now = Date()
        let upcoming = dated.filter { date($0) >= cal.startOfDay(for: now) }
        let past = dated.filter { date($0) < cal.startOfDay(for: now) }.reversed()
        return VStack(spacing: 12) {
            section(t("Upcoming", "Предстоящие", "Kelgusi"), upcoming)
            if !past.isEmpty { section(t("Earlier", "Ранее", "Avvalgi"), Array(past)) }
        }
    }

    // MARK: Pieces

    private func section(_ title: String, _ list: [ContentItem], emptyText: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            if list.isEmpty { Text(emptyText ?? t("Nothing here.", "Здесь пусто.", "Bu yerda hech narsa yo'q.")).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            ForEach(list) { item in
                NavigationLink { ContentDetailView(itemId: item.id, startDate: nil) } label: { ContentCard(item: item, thumbnail: item.mediaId.flatMap { media[$0] }) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { rescheduling = item } label: { Label(t("Reschedule", "Перенести", "Ko'chirish"), systemImage: "calendar") }
                    }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.plus").font(.largeTitle).foregroundStyle(Nexio.primary).accessibilityHidden(true)
            Text(t("No posts yet", "Постов пока нет", "Hozircha postlar yo'q")).font(.headline)
            Text(t("Add a post with +, or let the agents plan the month.", "Добавьте пост кнопкой + или попросите агентов спланировать месяц.", "+ bilan post qo'shing yoki agentlardan oyni rejalashtirishni so'rang."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.vertical, 24)
    }

    private func date(_ item: ContentItem) -> Date { Date(timeIntervalSince1970: Double(item.scheduledAt ?? 0) / 1000) }
    private func itemsOn(_ day: Date) -> [ContentItem] { dated.filter { cal.isDate(date($0), inSameDayAs: day) } }

    private func planMonth() {
        planning = true; planMessage = nil
        let month = NexioClock.system.calendar.dateComponents([.year, .month], from: anchor)
        let target = YearMonth(year: month.year ?? 2026, month: month.month ?? 1)
        planTask = Task {
            do {
                let r = try await app.planner.generateMonth(target)
                planMessage = t("\(r.items) posts drafted for review.", "Черновиков на проверку: \(r.items).", "\(r.items) ta qoralama tekshiruvga tayyor.")
            } catch is CancellationError { planMessage = nil
            } catch { planMessage = error.localizedDescription }
            planning = false; planTask = nil
        }
    }
}

struct ContentCard: View {
    @Environment(\.colorScheme) private var scheme
    let item: ContentItem
    let thumbnail: MediaFile?

    var body: some View {
        Card {
            AdaptiveStack(spacing: 12) {
                Group {
                    if let thumbnail { MediaThumbnail(file: thumbnail) } else {
                        ZStack { Nexio.backgroundSecondary(scheme); Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                }
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title.isEmpty ? t("Untitled", "Без названия", "Nomsiz") : item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    Chip(text: item.status.label, color: item.status.color)
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [item.type.label]
        if let at = item.scheduledAt { parts.append(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened)) }
        parts.append(item.agentRole.title)
        return parts.joined(separator: " · ")
    }
}

/// Moves a post to another date and time. A post this app schedules must keep a time in the future.
struct RescheduleSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let item: ContentItem
    @State private var date: Date
    @State private var error: String?

    init(item: ContentItem) {
        self.item = item
        _date = State(initialValue: item.scheduledAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date().addingTimeInterval(3600))
    }

    var body: some View {
        NexioForm {
            DatePicker(t("Date and time", "Дата и время", "Sana va vaqt"), selection: $date)
            if let error { Text(error).foregroundStyle(Nexio.danger) }
        }
        .navigationTitle(item.title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button(tr("connect_save")) { save() } }
        }
    }

    private func save() {
        let millis = Int64(date.timeIntervalSince1970 * 1000)
        if item.status == .scheduled, millis <= NexioClock.system.now() { error = Msg.chooseFutureTime(); return }
        var moved = item; moved.scheduledAt = millis
        Task {
            _ = try? await app.content.save(moved)
            try? await app.activity.log(t("Post moved", "Пост перенесён", "Post ko'chirildi"), detail: "#\(item.id) \(item.title)")
            dismiss()
        }
    }
}

/// One post from an idea, drafted by the Content agent and saved for review. Asks first because it is paid work.
struct AIDraftSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let date: Date?
    @State private var idea = ""
    @State private var type = ContentType.imagePost
    @State private var working = false
    @State private var error: String?
    @State private var notice: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NexioForm {
            Section(t("Idea", "Идея", "G'oya")) {
                TextField(t("What should the post be about?", "О чём должен быть пост?", "Post nima haqida bo'lsin?"), text: $idea, axis: .vertical).lineLimit(2...6)
                Picker(t("Format", "Формат", "Format"), selection: $type) { ForEach(ContentType.allCases, id: \.self) { Text($0.label).tag($0) } }
            }
            if let error { Text(error).foregroundStyle(Nexio.danger) }
            Section {
                Button { Task { notice = await PaidRun.notice(app) ?? ""; if notice == "" { notice = nil; start() } } } label: {
                    if working { ProgressView() } else { Text(t("Draft with AI", "Черновик от ИИ", "AI bilan qoralama")) }
                }.disabled(working || idea.trimmingCharacters(in: .whitespaces).isEmpty)
                if working { Button(tr("connect_cancel"), role: .cancel) { task?.cancel() } }
            } footer: { Text(t("The draft is saved for your review. Nothing is published.", "Черновик сохранится на проверку. Ничего не публикуется.", "Qoralama tekshiruv uchun saqlanadi. Hech narsa e'lon qilinmaydi.")) }
        }
        .navigationTitle(t("Draft with AI", "Черновик от ИИ", "AI bilan qoralama"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
        .confirmationDialog(t("Run this draft?", "Запустить?", "Qoralama ishga tushirilsinmi?"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { notice = nil; start() }
            Button(tr("connect_cancel"), role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private func start() {
        working = true; error = nil
        let when = date.map { Int64($0.timeIntervalSince1970 * 1000) }
        task = Task {
            do { _ = try await app.planner.draftPost(idea: idea, type: type, scheduledAt: when); dismiss() }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
            working = false; task = nil
        }
    }
}
