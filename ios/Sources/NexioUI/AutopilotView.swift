import SwiftUI
import PhotosUI
import UserNotifications
import NexioDomain

/// Local notifications of the autopilot: one when a planned video falls due, one when something was made or failed.
enum AutopilotNotifier {
    static let prefix = "auto-"

    static func notify(_ title: String, _ body: String) async {
        let center = UNUserNotificationCenter.current()
        guard [.authorized, .provisional, .ephemeral].contains(await center.notificationSettings().authorizationStatus) else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: "auto-note-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// One reminder for each video still to be made or posted; the nearest 40 (iOS keeps at most 64 per app).
    static func sync(_ plan: [PlannedVideo]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) && !$0.hasPrefix("auto-note-") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard [.authorized, .provisional, .ephemeral].contains(await center.notificationSettings().authorizationStatus) else { return }
        let now = Date()
        for item in plan.filter({ $0.state == .planned }).prefix(40) {
            let date = Date(timeIntervalSince1970: Double(item.at) / 1000)
            guard date > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = t("A video is due", "Пора делать видео", "Video vaqti keldi")
            content.body = t("Open the app: “\(item.idea.prefix(80))” is made and posted when you do.", "Откройте приложение: «\(item.idea.prefix(80))» будет создано и опубликовано.", "Ilovani oching: «\(item.idea.prefix(80))» yaratilib e'lon qilinadi.")
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            try? await center.add(UNNotificationRequest(identifier: prefix + item.id.uuidString, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// Whether the phone lets this app show notifications at all.
    static func allowed() async -> Bool { [.authorized, .provisional, .ephemeral].contains(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus) }

    static func requestPermission() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
}

/// Shows a notification as a banner (with sound) even while the app is open; without this iOS hides it in the foreground.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationPresenter()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}

/// The monthly video plan: how often, what about, the ideas themselves (the owner can edit, add and delete them) and what has been made.
struct AutopilotView: View {
    @EnvironmentObject private var app: AppContainer
    @State private var config = AutopilotConfig()
    @State private var plan: [PlannedVideo] = []
    @State private var products: [Product] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?
    @State private var isError = false
    @State private var confirmPost: PlannedVideo?

    var body: some View {
        NexioForm {
            Section {
                PresenterRow()
                Toggle(t("Autopilot", "Автопилот", "Avtopilot"), isOn: $config.enabled)
                Stepper(t("\(config.postsPerWeek) videos a week", "Видео в неделю: \(config.postsPerWeek)", "Haftasiga \(config.postsPerWeek) ta video"), value: $config.postsPerWeek, in: 1...7)
                Stepper(t("Due at \(config.hour):00", "Время: \(config.hour):00", "Vaqti: \(config.hour):00"), value: $config.hour, in: 0...23)
                Stepper(t("Length \(config.seconds) s", "Длительность \(config.seconds) с", "Davomiyligi \(config.seconds) s"), value: $config.seconds, in: 6...30, step: 3)
                Picker(t("Topics", "Темы", "Mavzular"), selection: $config.topics) {
                    Text(t("AI chooses", "Выбирает ИИ", "AI tanlaydi")).tag(AutopilotConfig.Topics.auto)
                    Text(t("Warehouse only", "Только склад", "Faqat ombor")).tag(AutopilotConfig.Topics.warehouse)
                    Text(t("Mixed", "Вперемешку", "Aralash")).tag(AutopilotConfig.Topics.mixed)
                }
                Toggle(t("Post finished videos by itself", "Публиковать готовые видео автоматически", "Tayyor videolarni o'zi e'lon qilsin"), isOn: $config.autoPublish)
                NavigationLink { WarehouseView() } label: { Label(t("Warehouse (\(products.count))", "Склад (\(products.count))", "Ombor (\(products.count))"), systemImage: "shippingbox") }
            } header: { Text(t("Settings", "Настройки", "Sozlamalar")) } footer: {
                Text(t("When it is on, videos that are due are made and, if you allow it, posted to Instagram while the app is open. iOS cannot run the app at an exact time, so a notification tells you when a video is due. Every video costs money at your video provider and every post is public: check the plan before you switch it on. Texts follow the app language; the voice is Russian where this phone has no voice for your language.",
                       "Когда включён, видео, которым пора, создаются и (если вы разрешили) публикуются в Instagram, пока приложение открыто. iOS не умеет запускать приложение в точное время, поэтому уведомление напомнит, что видео пора делать. Каждое видео стоит денег у видеопровайдера, а каждый пост публичен: проверьте план перед включением. Тексты на языке приложения; голос русский, если на телефоне нет голоса вашего языка.",
                       "Yoqilganda vaqti kelgan videolar ilova ochiq paytda yaratiladi va (ruxsat bergan bo'lsangiz) Instagram'ga e'lon qilinadi. iOS ilovani aniq vaqtda ishga tushira olmaydi, shuning uchun video vaqti kelganda bildirishnoma eslatadi. Har bir video video provayderda pul turadi, har bir post ommaviy: yoqishdan oldin rejani tekshiring. Matnlar ilova tilida; telefonda tilingiz uchun ovoz bo'lmasa, ovoz ruscha."))
            }
            if !config.enabled && !plan.isEmpty {
                Section { Label(t("Autopilot is OFF: nothing is made or posted until you switch it on above.", "Автопилот ВЫКЛЮЧЕН: ничего не создаётся и не публикуется, пока вы не включите его выше.", "Avtopilot O'CHIQ: yuqorida yoqmaguningizcha hech narsa yaratilmaydi va e'lon qilinmaydi."), systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Nexio.warning) }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) } }
            Section {
                Button { Task { await build() } } label: { if busy { ProgressView() } else { Label(plan.isEmpty ? t("Plan the next 4 weeks", "Спланировать 4 недели", "Keyingi 4 haftani rejalash") : t("Plan again", "Спланировать заново", "Qayta rejalash"), systemImage: "sparkles") } }.disabled(busy)
                Button { Task { await runDue() } } label: { Label(t("Make what is due now", "Сделать то, что пора", "Vaqti kelganini hozir yaratish"), systemImage: "play.fill") }.disabled(busy || !config.enabled)
            } footer: { Text(t("Planning uses the posts already made and your warehouse. Videos already made are kept; the rest of the plan is replaced.", "План учитывает уже опубликованные посты и ваш склад. Уже сделанные видео сохраняются, остальной план заменяется.", "Reja allaqachon e'lon qilingan postlar va ombor asosida tuziladi. Yaratilgan videolar saqlanadi, qolgan reja almashtiriladi.")) }
            Section(t("Plan", "План", "Reja")) {
                if plan.isEmpty { Text(t("No videos planned yet.", "Видео пока не запланированы.", "Hozircha video rejalashtirilmagan.")).font(.footnote).foregroundStyle(.secondary) }
                ForEach($plan) { $item in row($item) }
                    .onDelete { plan.remove(atOffsets: $0) }
                Button { plan.append(PlannedVideo(at: Int64(Date().addingTimeInterval(86_400).timeIntervalSince1970 * 1000), idea: "")) } label: { Label(t("Add my own idea", "Добавить свою идею", "O'z g'oyamni qo'shish"), systemImage: "plus") }
            }
        }
        .navigationTitle(t("Autopilot", "Автопилот", "Avtopilot")).navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .task { await load() }
        .onChange(of: config) { _, c in guard loaded else { return }; Task { try? await app.autopilot.saveConfig(c); if c.enabled { await AutopilotNotifier.requestPermission(); await AutopilotNotifier.sync(plan) } } }
        .onChange(of: plan) { _, p in guard loaded else { return }; Task { try? await app.autopilot.savePlan(p) } }
        .confirmationDialog(t("Post this video to Instagram now?", "Опубликовать это видео в Instagram сейчас?", "Bu videoni hozir Instagram'ga e'lon qilaymi?"), isPresented: Binding(get: { confirmPost != nil }, set: { if !$0 { confirmPost = nil } }), titleVisibility: .visible) {
            Button(t("Post now", "Опубликовать", "E'lon qilish")) { if let item = confirmPost { Task { await post(item) } } }
        } message: { Text(t("It becomes public on your account.", "Оно станет публичным в вашем аккаунте.", "U akkauntingizda ommaviy bo'ladi.")) }
    }

    @ViewBuilder private func row(_ item: Binding<PlannedVideo>) -> some View {
        let value = item.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DatePicker("", selection: Binding(get: { Date(timeIntervalSince1970: Double(value.at) / 1000) }, set: { item.wrappedValue.at = Int64($0.timeIntervalSince1970 * 1000) }), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().disabled(value.state != .planned && value.state != .failed)
                Spacer()
                Chip(text: stateName(value.state), color: stateColor(value.state))
            }
            TextField(t("Idea for this video", "Идея этого видео", "Bu video g'oyasi"), text: item.idea, axis: .vertical).lineLimit(2...6).disabled(value.state == .making || value.state == .posted)
            if let pid = value.productId, let product = products.first(where: { $0.id == pid }) { Label(product.name, systemImage: "shippingbox").font(.caption).foregroundStyle(.secondary) }
            if let error = value.error, value.state == .failed || value.state == .ready { Text(ErrorHints.explained(error)).font(.caption).foregroundStyle(Nexio.danger) }
            HStack {
                if value.state == .planned || value.state == .failed {
                    Button(t("Make now", "Сделать сейчас", "Hozir yaratish")) { Task { await app.autopilot.makeNow(value.id); await reload() } }.buttonStyle(.bordered).disabled(busy || value.idea.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if value.state == .ready || (value.state == .failed && value.projectId != nil) {
                    Button(t("Post now", "Опубликовать сейчас", "Hozir e'lon qilish")) { confirmPost = value }.buttonStyle(.bordered).disabled(busy)
                }
            }
        }
    }

    private func stateName(_ s: PlannedVideo.State) -> String {
        switch s {
        case .planned: t("Planned", "Запланировано", "Rejalashtirilgan")
        case .making: t("Making", "Создаётся", "Yaratilmoqda")
        case .ready: t("Ready", "Готово", "Tayyor")
        case .posted: t("Posted", "Опубликовано", "E'lon qilingan")
        case .failed: t("Failed", "Ошибка", "Xato")
        }
    }

    private func stateColor(_ s: PlannedVideo.State) -> Color {
        switch s { case .posted: Nexio.success; case .failed: Nexio.danger; case .ready: Nexio.warning; default: Color.secondary }
    }

    private func load() async {
        guard !loaded else { return }
        config = await app.autopilot.config(); plan = await app.autopilot.plan(); products = await app.autopilot.products()
        loaded = true
    }

    /// Takes in what the autopilot changed (states, projects) without writing the screen's copy back over it.
    private func reload() async {
        let fresh = await app.autopilot.plan()
        loaded = false; plan = fresh; loaded = true
    }

    private func build() async {
        busy = true; message = nil; defer { busy = false }
        // Permission comes first, so the reminders of the new plan can be set right away.
        await AutopilotNotifier.requestPermission()
        do { try await app.autopilot.saveConfig(config); _ = try await app.autopilot.planMonth(); await reload(); message = t("The plan is ready. Edit any idea you like.", "План готов. Любую идею можно изменить.", "Reja tayyor. Istalgan g'oyani o'zgartirishingiz mumkin."); isError = false }
        catch { message = ErrorHints.explained((error as? AiException)?.message ?? error.localizedDescription); isError = true }
    }

    private func runDue() async {
        busy = true; message = nil; defer { busy = false }
        await app.autopilot.runDue(); await reload()
    }

    private func post(_ item: PlannedVideo) async {
        busy = true; message = nil; defer { busy = false }
        do { try await app.autopilot.publishNow(item.id); await reload(); message = t("Sent to Instagram.", "Отправлено в Instagram.", "Instagram'ga yuborildi."); isError = false }
        catch { message = ErrorHints.explained((error as? InstagramException)?.message ?? (error as? AiException)?.message ?? error.localizedDescription); isError = true }
    }
}

/// What the owner sells. The screenwriter takes products from here and makes advertising videos of them, the one advertised longest ago first.
struct WarehouseView: View {
    @EnvironmentObject private var app: AppContainer
    @State private var products: [Product] = []
    @State private var loaded = false
    @State private var picked: [UUID: PhotosPickerItem] = [:]
    @State private var searchTarget: SearchTarget?

    private struct SearchTarget: Identifiable { let id: UUID; let query: String }

    var body: some View {
        NexioForm {
            if products.isEmpty { Section { Text(t("Add what you sell. Each video the autopilot makes can advertise one of these.", "Добавьте то, что вы продаёте. Каждое видео автопилота может рекламировать один из товаров.", "Sotadigan tovarlaringizni qo'shing. Avtopilot yaratadigan har bir video shulardan birini reklama qilishi mumkin.")).font(.footnote).foregroundStyle(.secondary) } }
            ForEach($products) { $p in
                Section {
                    TextField(t("Name", "Название", "Nomi"), text: $p.name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(p.allPhotoIds, id: \.self) { mid in
                                ProductPhoto(mediaId: mid)
                                    .overlay(alignment: .topTrailing) {
                                        Button { if let i = products.firstIndex(where: { $0.id == p.id }) { products[i].removePhoto(mid) } } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                        }.buttonStyle(.plain).accessibilityLabel(t("Remove photo", "Убрать фото", "Rasmni olib tashlash"))
                                    }
                            }
                            if p.allPhotoIds.count < 4 {
                                PhotosPicker(selection: Binding(get: { picked[p.id] }, set: { picked[p.id] = $0; if let item = $0 { Task { await setPhoto(item, for: p.id) } } }), matching: .images) {
                                    ProductPhoto(mediaId: nil)
                                }
                            }
                        }
                    }
                    Text(t("\(p.allPhotoIds.count) of 4 photos. A video needs 2 to 4 real photos of this product from different angles; they are sent to Kling as the product's reference. ID: \(p.id.uuidString.prefix(8))",
                           "Фото: \(p.allPhotoIds.count) из 4. Для видео нужно 2–4 реальных фото этого товара с разных сторон: они уходят в Kling как референс товара. ID: \(p.id.uuidString.prefix(8))",
                           "Rasmlar: \(p.allPhotoIds.count)/4. Video uchun bu tovarning turli tomondan 2–4 ta haqiqiy rasmi kerak: ular Kling'ga tovar referensi sifatida yuboriladi. ID: \(p.id.uuidString.prefix(8))"))
                        .font(.caption).foregroundStyle(p.allPhotoIds.count < 2 ? Nexio.warning : Color.secondary)
                    Button { searchTarget = SearchTarget(id: p.id, query: p.name) } label: { Label(t("Find photos online", "Найти фото в интернете", "Internetdan rasm qidirish"), systemImage: "magnifyingglass") }
                    TextField(t("What it is, price, what is special", "Что это, цена, чем особенный", "Nima ekani, narxi, nimasi alohida"), text: $p.details, axis: .vertical).lineLimit(2...6)
                    if let last = p.lastAdvertisedAt { Text(t("Last advertised \(Date(timeIntervalSince1970: Double(last) / 1000).formatted(date: .abbreviated, time: .omitted))", "Последняя реклама: \(Date(timeIntervalSince1970: Double(last) / 1000).formatted(date: .abbreviated, time: .omitted))", "Oxirgi reklama: \(Date(timeIntervalSince1970: Double(last) / 1000).formatted(date: .abbreviated, time: .omitted))")).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .onDelete { products.remove(atOffsets: $0) }
            Section { Button { products.append(Product(name: "")) } label: { Label(t("Add a product", "Добавить товар", "Tovar qo'shish"), systemImage: "plus") } }
        }
        .navigationTitle(t("Warehouse", "Склад", "Ombor")).navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .sheet(item: $searchTarget) { target in
            NavigationStack { ProductImageSearchSheet(query: target.query) { data in Task { await store(data, for: target.id) } } }
        }
        .task { products = await app.autopilot.products(); loaded = true }
        .onChange(of: products) { _, p in guard loaded else { return }; Task { try? await app.autopilot.saveProducts(p.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty || !$0.details.isEmpty }) } }
    }

    /// The photo comes straight from the Photos library.
    private func setPhoto(_ item: PhotosPickerItem, for id: UUID) async {
        defer { picked[id] = nil }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        await store(data, for: id)
    }

    /// Keeps a picture (from the Photos library or the web search) as the product's photo: upright, no larger than 2048 px.
    private func store(_ data: Data, for id: UUID) async {
        guard let image = UIImage(data: data) else { return }
        let scale = min(1, 2048 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = upright.jpegData(compressionQuality: 0.9),
              let file = try? await app.media.store(bytes: jpeg, kind: .image, mimeType: "image/jpeg", name: "Product-\(Int(Date().timeIntervalSince1970)).jpg", source: .uploaded),
              let i = products.firstIndex(where: { $0.id == id }) else { return }
        products[i].addPhoto(file.id)
    }
}

private struct ProductPhoto: View {
    @EnvironmentObject private var app: AppContainer
    let mediaId: Int64?
    @State private var file: MediaFile?

    var body: some View {
        Group {
            if let file { MediaThumbnail(file: file) } else { Image(systemName: "photo.badge.plus").font(.title2).foregroundStyle(.secondary) }
        }
        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: mediaId) { if let mediaId { file = try? await app.media.byId(mediaId) } else { file = nil } }
    }
}
