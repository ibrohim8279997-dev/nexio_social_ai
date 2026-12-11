import SwiftUI
import UserNotifications
import NexioDomain

// MARK: - Expenses

enum ExpenseRange: String, CaseIterable, Identifiable {
    case day, week, month, year
    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: t("Day", "День", "Kun")
        case .week: t("Week", "Неделя", "Hafta")
        case .month: t("Month", "Месяц", "Oy")
        case .year: t("Year", "Год", "Yil")
        }
    }

    /// Start of the current day, week, month or year in the phone's calendar, as epoch millis.
    func startMillis(_ clock: NexioClock = .system) -> Int64 {
        let component: Calendar.Component = switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        let now = Date(timeIntervalSince1970: Double(clock.now()) / 1000)
        let start = clock.calendar.dateInterval(of: component, for: now)?.start ?? now
        return Int64(start.timeIntervalSince1970 * 1000)
    }
}

struct ExpensesView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var range = ExpenseRange.month

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("shell_section_expenses"), selection: $range) {
                ForEach(ExpenseRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).padding(16).readableWidth()
            ExpensesContent(range: range).id(range)
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_section_expenses"))
    }
}

private struct ExpensesContent: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    let range: ExpenseRange
    @State private var budget: MonthlyBudget?

    var body: some View {
        Live(initial: [ExpenseRecord](), stream: { app.expenses.observeSince(range.startMillis()) }) { rows in
            let s = ExpenseSummary.of(rows)
            ScrollView {
                VStack(spacing: 12) {
                    totalCard(s)
                    if range == .month { budgetCard(s) }
                    usageCard(s)
                    breakdown(t("Provider", "Провайдер", "Provayder"), s.byProvider)
                    breakdown(t("Model", "Модель", "Model"), s.byModel)
                    breakdown(t("Agent", "Агент", "Agent"), s.byAgent)
                    recent(rows)
                }.padding(16).readableWidth()
            }
        }
        .task { await loadBudget() }
    }

    private func m(_ usd: Double) -> String { app.displayCurrency.format(usd) }

    private func loadBudget() async {
        let key = NexioClock.system.currentYearMonth().description
        if let own = try? await app.expenses.budgetFor(key) { budget = own; return }
        budget = try? await app.expenses.budgetFor(MonthlyBudget.defaultKey)
    }

    private func totalCard(_ s: ExpenseSummary) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(range.title).foregroundStyle(.secondary)
                Text(m(s.total)).font(.largeTitle.bold())
                // Provider-reported charges and our own estimates are never merged into one "verified" number.
                Text(t("Reported by provider \(m(s.measured)) · Estimated \(m(s.estimated))",
                       "По данным провайдера \(m(s.measured)) · Оценка \(m(s.estimated))",
                       "Provayder xabar bergan \(m(s.measured)) · Taxminiy \(m(s.estimated))")).font(.footnote).foregroundStyle(.secondary)
                if let note = app.displayCurrency.rateNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
                Text(t("\(s.requests) requests, \(s.failedRequests) failed", "\(s.requests) запросов, \(s.failedRequests) с ошибкой", "\(s.requests) ta so'rov, \(s.failedRequests) tasi xato")).font(.footnote).foregroundStyle(.secondary)
                if s.unpricedRequests > 0 { Text(tr("shell_unpriced_requests", s.unpricedRequests)).font(.footnote).foregroundStyle(Nexio.warning) }
            }
        }
    }

    private func budgetCard(_ s: ExpenseSummary) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                if let budget, budget.budget > 0 {
                    let fraction = s.total / budget.budget
                    Text(tr("shell_of_budget", app.displayCurrency.format(budget.budget, recordedIn: budget.currency) as NSString)).font(.subheadline)
                    ProgressView(value: min(fraction, 1)).tint(fraction >= 1 ? Nexio.danger : fraction * 100 >= Double(budget.warningPercent) ? Nexio.warning : Nexio.primary)
                        .accessibilityLabel(t("Budget used", "Бюджет использован", "Byudjet sarflandi")).accessibilityValue("\(Int(fraction * 100))%")
                    if fraction >= 1 { Text(t("Over budget", "Бюджет превышен", "Byudjetdan oshgan")).font(.footnote).foregroundStyle(Nexio.danger) }
                    else if fraction * 100 >= Double(budget.warningPercent) { Text(t("Alert threshold \(budget.warningPercent)% reached", "Порог оповещения \(budget.warningPercent)% достигнут", "Ogohlantirish chegarasi \(budget.warningPercent)% ga yetdi")).font(.footnote).foregroundStyle(Nexio.warning) }
                } else {
                    Text(t("No monthly budget set.", "Месячный бюджет не задан.", "Oylik byudjet belgilanmagan.")).foregroundStyle(.secondary)
                }
                NavigationLink { BudgetEditor(onSaved: { Task { await loadBudget() } }) } label: {
                    Text(t("Budget and alerts", "Бюджет и оповещения", "Byudjet va ogohlantirishlar")).font(.subheadline.weight(.medium))
                }
                NavigationLink { CurrencyEditor() } label: {
                    Text(t("Display currency", "Валюта отображения", "Ko'rsatish valyutasi")).font(.subheadline.weight(.medium))
                }
            }
        }
    }

    private func usageCard(_ s: ExpenseSummary) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                row(t("Input tokens", "Входные токены", "Kirish tokenlari"), "\(s.inputTokens)")
                row(t("Output tokens", "Выходные токены", "Chiqish tokenlari"), "\(s.outputTokens)")
                row(t("Images generated", "Изображений создано", "Yaratilgan rasmlar"), "\(s.images)")
                row(t("Videos generated", "Видео создано", "Yaratilgan videolar"), "\(s.videos)")
                row(t("Average cost per image", "Средняя цена изображения", "Rasm o'rtacha narxi"), s.costPerImage.map { m($0) } ?? "—")
                row(t("Average cost per video", "Средняя цена видео", "Video o'rtacha narxi"), s.costPerVideo.map { m($0) } ?? "—")
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label).font(.subheadline); Spacer(); Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
            .accessibilityElement(children: .combine)
    }

    private func breakdown(_ title: String, _ rows: [(key: String, value: Double)]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if rows.isEmpty { Text("—").foregroundStyle(.secondary) }
                ForEach(rows, id: \.key) { row in HStack { Text(row.key).lineLimit(1); Spacer(); Text(m(row.value)) }.accessibilityElement(children: .combine) }
            }
        }
    }

    /// Latest requests with the price snapshot stored on each row, so a later price edit never rewrites history.
    private func recent(_ rows: [ExpenseRecord]) -> some View {
        let latest = Array(rows.sorted { $0.createdAt > $1.createdAt }.prefix(15))
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                Text(t("Recent requests", "Последние запросы", "So'nggi so'rovlar")).font(.headline)
                if latest.isEmpty { Text("—").foregroundStyle(.secondary) }
                ForEach(latest) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(r.modelId).font(.subheadline.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text(m(r.amount)).font(.subheadline.monospacedDigit())
                        }
                        HStack {
                            Chip(text: confidenceLabel(r.confidence), color: r.confidence == .measured ? Nexio.success : r.confidence == .estimated ? Nexio.warning : Color.secondary)
                            if !r.succeeded { Chip(text: t("Failed", "Ошибка", "Xato"), color: Nexio.danger) }
                        }
                        if let snapshot = snapshot(r) { Text(snapshot).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func confidenceLabel(_ c: CostConfidence) -> String {
        switch c {
        case .measured: t("Reported", "От провайдера", "Provayderdan")
        case .estimated: t("Estimated", "Оценка", "Taxminiy")
        case .unpriced: t("No price", "Нет цены", "Narxsiz")
        }
    }

    private func snapshot(_ r: ExpenseRecord) -> String? {
        if let i = r.inputPricePerMTok, let o = r.outputPricePerMTok {
            return t("Rate used: in \(i) / out \(o) per 1M tokens (\(r.currency))", "Тариф: вход \(i) / выход \(o) за 1 млн токенов (\(r.currency))", "Ishlatilgan narx: kirish \(i) / chiqish \(o), 1M token uchun (\(r.currency))")
        }
        if let u = r.unitPrice { return t("Unit price used: \(u) \(r.currency)", "Цена за единицу: \(u) \(r.currency)", "Birlik narxi: \(u) \(r.currency)") }
        return nil
    }
}

/// The default monthly budget, the alert threshold and an optional hard stop for paid requests.
private struct BudgetEditor: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let onSaved: () -> Void
    @State private var budget: Double?
    @State private var warning = 80
    @State private var hardStop: Double?
    @State private var loaded = false

    var body: some View {
        NexioForm {
            Section {
                HStack {
                    Text(t("Monthly budget (USD)", "Месячный бюджет (USD)", "Oylik byudjet (USD)"))
                    Spacer()
                    TextField("—", value: $budget, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(minWidth: 100, maxWidth: 180)
                }
                Stepper(t("Alert at \(warning)% of budget", "Оповестить при \(warning)% бюджета", "Byudjetning \(warning)% da ogohlantirish"), value: $warning, in: 10...100, step: 5)
                HStack {
                    Text(tr("insights_stop_paid_requests")).font(.subheadline)
                    Spacer()
                    TextField("—", value: $hardStop, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(minWidth: 100, maxWidth: 180)
                }
            } footer: {
                Text(t("Amounts are in USD. Currency conversion is not done, so no exchange rate is applied.",
                       "Суммы в USD. Конвертация валют не выполняется, курс не применяется.",
                       "Summalar USD'da. Valyuta konvertatsiyasi qilinmaydi, kurs qo'llanmaydi."))
            }
            Section { Button(tr("connect_save")) { save() }.buttonStyle(.nexioProminent) }
        }
        .navigationTitle(t("Budget and alerts", "Бюджет и оповещения", "Byudjet va ogohlantirishlar"))
        .task {
            guard !loaded else { return }
            if let b = try? await app.expenses.budgetFor(MonthlyBudget.defaultKey) { budget = b.budget; warning = b.warningPercent; hardStop = b.maxSpending }
            loaded = true
        }
    }

    private func save() {
        guard let amount = budget, amount >= 0 else { return }
        var b = MonthlyBudget(yearMonth: MonthlyBudget.defaultKey, budget: amount)
        b.warningPercent = warning
        b.maxSpending = hardStop
        Task { try? await app.expenses.saveBudget(b); onSaved(); dismiss() }
    }
}

/// Choose the display currency and type the rate by hand. No rate is fetched; the entry date is stored with it.
private struct CurrencyEditor: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @State private var code = "USD"
    @State private var rate: Double?
    @State private var loaded = false

    private var canSave: Bool { code == "USD" || (rate ?? 0) > 0 }

    var body: some View {
        NexioForm {
            Section {
                Picker(t("Currency", "Валюта", "Valyuta"), selection: $code) {
                    ForEach(DisplayCurrency.presets, id: \.self) { Text($0).tag($0) }
                }
                if code != "USD" {
                    HStack {
                        Text("1 USD =").font(.subheadline)
                        TextField("—", value: $rate, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text(code).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text(t("The app does not look up exchange rates: you type the rate and its date is saved with it. Expenses are always recorded in USD; this only changes how they are shown, and budgets entered in USD are shown converted the same way.",
                       "Приложение не запрашивает курсы валют: вы вводите курс сами, и дата сохраняется вместе с ним. Расходы всегда записываются в USD; это меняет только отображение, бюджеты в USD показываются так же пересчитанными.",
                       "Ilova valyuta kurslarini o'zi qidirmaydi: kursni o'zingiz kiritasiz, sanasi u bilan birga saqlanadi. Xarajatlar doim USD'da yoziladi; bu faqat ko'rinishni o'zgartiradi, USD'dagi byudjetlar ham shu tarzda hisoblab ko'rsatiladi."))
            }
            Section { Button(tr("connect_save")) { save() }.buttonStyle(.nexioProminent).disabled(!canSave) }
        }
        .navigationTitle(t("Display currency", "Валюта отображения", "Ko'rsatish valyutasi"))
        .task {
            guard !loaded else { return }
            code = app.displayCurrency.code
            rate = app.displayCurrency.isConverted ? app.displayCurrency.rate : nil
            loaded = true
        }
    }

    private func save() {
        var c = DisplayCurrency()
        if code != "USD", let rate, rate > 0 { c.code = code; c.rate = rate; c.rateDate = NexioClock.system.now() }
        let chosen = c
        Task {
            try? await chosen.save(to: app.settings)
            app.displayCurrency = chosen
            dismiss()
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Binding var theme: String
    @State private var ownerName = ""
    @State private var notifications = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var storage: StorageUsage?
    @State private var confirmPaidRuns = true

    var body: some View {
        Form {
          Group {
            Section(t("Owner", "Владелец", "Egasi")) {
                TextField(t("Your name", "Ваше имя", "Ismingiz"), text: $ownerName)
                    .onSubmit { Task { try? await app.settings.set(SettingKeys.displayName, ownerName) } }
            }
            Section {
                NavigationLink { BrandProfileView() } label: { Label(tr("shell_section_brand"), systemImage: "person.text.rectangle") }
                NavigationLink { ApiManagerView() } label: { Label(tr("shell_section_api"), systemImage: "key") }
                NavigationLink { ExpensesView() } label: { Label(tr("shell_section_expenses"), systemImage: "creditcard") }
                NavigationLink { MediaLibraryView() } label: { Label(tr("shell_section_media"), systemImage: "photo.on.rectangle") }
                NavigationLink { InstagramManagerView() } label: { Label(tr("shell_section_instagram"), systemImage: "camera") }
                NavigationLink { BackupRestoreView() } label: { Label(tr("shell_section_migration"), systemImage: "arrow.left.arrow.right") }
                NavigationLink { SecurityCenterView() } label: { Label(tr("shell_section_security"), systemImage: "lock.shield") }
            }
            Section {
                Toggle(t("Ask before paid agent runs", "Спрашивать перед платными запусками агентов", "Pullik agent ishlaridan oldin so'rash"), isOn: Binding(get: { confirmPaidRuns }, set: { on in
                    confirmPaidRuns = on
                    Task { try? await app.settings.set(SettingKeys.confirmPaidRuns, on ? "1" : "0") }
                }))
            } header: { Text(t("Approvals", "Подтверждения", "Tasdiqlar")) } footer: {
                Text(t("Agents send requests to your AI provider, which charges for them. With this on, you confirm each run and see what has been spent this month. Nothing is published to Instagram without your approval either way.",
                       "Агенты отправляют запросы вашему ИИ-провайдеру, который берёт за них плату. Когда включено, вы подтверждаете каждый запуск и видите, сколько потрачено за месяц. В Instagram ничего не публикуется без вашего одобрения в любом случае.",
                       "Agentlar so'rovlarni AI provayderingizga yuboradi va u buning uchun haq oladi. Yoqilganda har bir ishni tasdiqlaysiz va shu oyda qancha sarflanganini ko'rasiz. Har qanday holatda ham Instagram'ga sizning tasdig'ingizsiz hech narsa joylanmaydi."))
            }
            notificationsSection
            Section(t("Appearance and language", "Оформление и язык", "Ko'rinish va til")) {
                Picker(t("Theme", "Тема", "Mavzu"), selection: $theme) {
                    Text(t("System", "Системная", "Tizim")).tag("system")
                    Text(t("Light", "Светлая", "Yorug'")).tag("light")
                    Text(t("Dark", "Тёмная", "Qorong'i")).tag("dark")
                }
                Picker(t("Language", "Язык", "Til"), selection: Binding(get: { app.language ?? "" }, set: { app.language = $0.isEmpty ? nil : $0 })) {
                    Text(t("System", "Системный", "Tizim")).tag("")
                    Text("English").tag("en"); Text("Русский").tag("ru"); Text("O'zbekcha").tag("uz")
                }
            }
            storageSection
            Section(t("About", "О приложении", "Ilova haqida")) {
                row(t("Version", "Версия", "Versiya"), appVersion)
                NavigationLink { PrivacyInfoView() } label: { Text(t("Privacy information", "Конфиденциальность", "Maxfiylik")) }
                NavigationLink { LicensesView() } label: { Text(t("Open-source licenses", "Лицензии открытого ПО", "Ochiq kodli litsenziyalar")) }
                Text("\(Brand.product) · \(Brand.company)\n\(Brand.slogan)").font(.footnote).foregroundStyle(.secondary)
            }
          }.listRowBackground(Nexio.card(scheme))
        }
        .scrollContentBackground(.hidden)
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_settings_title"))
        .task { await loadState() }
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).foregroundStyle(.secondary) }.accessibilityElement(children: .combine)
    }

    // Notifications: the iOS permission prompt appears only when the owner turns this on, with the reason shown first.
    @ViewBuilder private var notificationsSection: some View {
        Section {
            Toggle(t("Reminders and alerts", "Напоминания и оповещения", "Eslatmalar va ogohlantirishlar"), isOn: Binding(get: { notifications }, set: setNotifications))
            if notificationStatus == .denied {
                Text(t("Notifications are turned off for this app in iOS Settings.", "Уведомления для этого приложения выключены в настройках iOS.", "Bu ilova uchun bildirishnomalar iOS sozlamalarida o'chirilgan.")).font(.footnote).foregroundStyle(Nexio.warning)
                if let url = URL(string: UIApplication.openSettingsURLString) { Link(t("Open iOS Settings", "Открыть настройки iOS", "iOS sozlamalarini ochish"), destination: url) }
            }
        } header: { Text(t("Notifications", "Уведомления", "Bildirishnomalar")) } footer: {
            Text(t("Used for budget alerts and post reminders on this phone. A reminder is not a post scheduled on Instagram.",
                   "Для оповещений о бюджете и напоминаний о публикациях на этом телефоне. Напоминание — это не публикация, запланированная в Instagram.",
                   "Shu telefonda byudjet ogohlantirishlari va nashr eslatmalari uchun. Eslatma Instagram'da rejalashtirilgan post emas."))
        }
    }

    private func setNotifications(_ on: Bool) {
        guard on else {
            notifications = false
            Task { try? await app.settings.set(SettingKeys.notifications, "0"); await app.refreshReminders() }
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            notifications = granted
            try? await app.settings.set(SettingKeys.notifications, granted ? "1" : "0")
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            await app.refreshReminders()
        }
    }

    @ViewBuilder private var storageSection: some View {
        Section {
            if let storage {
                row(t("Database", "База данных", "Ma'lumotlar bazasi"), storage.database.formattedBytes)
                row(t("Media files", "Медиафайлы", "Media fayllar"), storage.media.formattedBytes)
                if let free = storage.free { row(t("Free on this phone", "Свободно на телефоне", "Telefonda bo'sh joy"), free.formattedBytes) }
            } else { ProgressView() }
        } header: { Text(t("Storage", "Память", "Xotira")) } footer: {
            Text(t("Everything is stored on this phone. Remove files in the Media Library.",
                   "Всё хранится на этом телефоне. Файлы можно удалять в Медиатеке.",
                   "Hammasi shu telefonda saqlanadi. Fayllarni Media kutubxonasida o'chirish mumkin."))
        }
    }

    private func loadState() async {
        ownerName = (try? await app.settings.get(SettingKeys.displayName)) ?? ""
        confirmPaidRuns = ((try? await app.settings.get(SettingKeys.confirmPaidRuns)) ?? "1") != "0"
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationStatus = status
        let enabled = ((try? await app.settings.get(SettingKeys.notifications)) ?? "0") == "1"
        // The stored choice only counts while iOS still allows notifications.
        notifications = enabled && (status == .authorized || status == .provisional || status == .ephemeral)
        let dir = app.storageDirectory
        storage = await Task.detached { StorageUsage.measure(dir) }.value
    }
}

struct StorageUsage: Sendable {
    var database: Int64
    var media: Int64
    var free: Int64?

    /// The media folder is counted on its own; everything else in the folder is the database and its journal files.
    static func measure(_ directory: URL) -> StorageUsage {
        let fm = FileManager.default
        let mediaDir = directory.appendingPathComponent("media")
        func size(of url: URL) -> Int64 {
            var total: Int64 = 0
            guard let e = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
            for case let file as URL in e {
                let v = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
            }
            return total
        }
        let media = size(of: mediaDir)
        let all = size(of: directory)
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        return StorageUsage(database: max(all - media, 0), media: media, free: free)
    }
}

private extension Int64 {
    var formattedBytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

struct PrivacyInfoView: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(t("Your data stays on this phone.", "Ваши данные остаются на этом телефоне.", "Ma'lumotlaringiz shu telefonda qoladi.")).font(.headline)
                Text(t("Business details, content, media and expenses are stored locally. API keys are kept in the iOS Keychain, for this device only, and are never written to the database or logs.",
                       "Данные бизнеса, контент, медиа и расходы хранятся локально. API-ключи лежат в Keychain iOS только для этого устройства и не попадают ни в базу данных, ни в журналы.",
                       "Biznes ma'lumotlari, kontent, media va xarajatlar lokal saqlanadi. API kalitlari iOS Keychain'da, faqat shu qurilma uchun saqlanadi va bazaga yoki jurnallarga yozilmaydi."))
                Text(t("When an agent works, the text of your task and your business details are sent to the AI provider you configured, over HTTPS. Each provider's own terms apply to what it receives.",
                       "Когда агент работает, текст задачи и данные бизнеса отправляются выбранному вам ИИ-провайдеру по HTTPS. К полученным данным применяются условия самого провайдера.",
                       "Agent ishlaganda topshiriq matni va biznes ma'lumotlari siz sozlagan AI provayderga HTTPS orqali yuboriladi. Qabul qilingan ma'lumotlarga provayderning o'z shartlari amal qiladi."))
                Text(t("Keys stored on a phone can be exposed if the phone is compromised or jailbroken.",
                       "Ключи на телефоне могут быть раскрыты, если телефон взломан или на нём сделан джейлбрейк.",
                       "Telefon buzilgan yoki jailbreak qilingan bo'lsa, undagi kalitlar oshkor bo'lishi mumkin.")).font(.footnote).foregroundStyle(.secondary)
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(t("Privacy information", "Конфиденциальность", "Maxfiylik"))
    }
}

struct LicensesView: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 4) {
                Text("GRDB.swift").font(.headline)
                Text("MIT License · Gwendal Roué").font(.footnote).foregroundStyle(.secondary)
                Text("github.com/groue/GRDB.swift").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .listRowBackground(Nexio.card(scheme))
        }
        .scrollContentBackground(.hidden)
        .background(Nexio.background(scheme))
        .navigationTitle(t("Open-source licenses", "Лицензии открытого ПО", "Ochiq kodli litsenziyalar"))
    }
}
