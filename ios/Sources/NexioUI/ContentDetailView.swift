import SwiftUI
import NexioDomain

/// One post: what it shows, caption, hashtags, media, date, approval and history. `itemId == nil` creates a new post.
///
/// Approval is explicit and any change to an approved post sends it back to review, so what was approved is what goes out.
/// "Scheduled" here means this app will publish it at that time; Instagram holds nothing until publishing starts.
struct ContentDetailView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    let itemId: Int64?
    let startDate: Date?

    @State private var item = ContentItem(title: "", createdAt: 0, updatedAt: 0)
    @State private var original: ContentItem?
    @State private var loaded = false
    @State private var hasDate = false
    @State private var date = Date().addingTimeInterval(3600)
    @State private var mediaFile: MediaFile?
    @State private var carousel: [MediaFile] = []
    @State private var history: [ActivityEntry] = []
    @State private var picking = false
    @State private var generating = false
    @State private var confirmDelete = false
    @State private var message: String?
    @State private var isError = false
    @State private var costNotice: String?
    @State private var drafting = false
    @State private var draftTask: Task<Void, Never>?

    private var locked: Bool { !ContentWorkflow.canEdit(item.status) }
    private var isNew: Bool { itemId == nil && original == nil }

    var body: some View {
        NexioForm {
            Group {
                statusSection
                Section(t("Post", "Пост", "Post")) {
                    field(t("Title", "Название", "Sarlavha"), text: $item.title)
                    field(t("What the post shows (objective, script, scenes)", "Что показывает пост (цель, сценарий, сцены)", "Post nimani ko'rsatadi (maqsad, ssenariy, sahnalar)"), text: $item.description, axis: .vertical)
                    field(t("Caption (with the call to action)", "Подпись (с призывом к действию)", "Sarlavha (harakatga chaqiruv bilan)"), text: $item.caption, axis: .vertical)
                    field(t("Hashtags", "Хештеги", "Hashtaglar"), text: $item.hashtags)
                    Picker(t("Format", "Формат", "Format"), selection: $item.type) { ForEach(ContentType.allCases, id: \.self) { Text($0.label).tag($0) } }
                    Text("\(item.caption.count)/2200 · \(item.hashtags.filter { $0 == "#" }.count)/30 #").font(.caption).foregroundStyle(.secondary)
                }
                mediaSection
                Section(t("Date and time", "Дата и время", "Sana va vaqt")) {
                    Toggle(t("Choose a date", "Выбрать дату", "Sana tanlash"), isOn: $hasDate.animation())
                    if hasDate { DatePicker(t("Publish at", "Опубликовать в", "E'lon vaqti"), selection: $date) }
                }
                if !item.qualityNotes.isEmpty { Section(t("Quality Control notes", "Заметки контроля качества", "Sifat nazorati izohlari")) { Text(item.qualityNotes).font(.footnote) } }
                if let error = item.errorMessage, item.status == .failed { Section { Text(error).font(.footnote).foregroundStyle(Nexio.danger) } }
                actionsSection
                historySection
            }
            .disabled(locked)
        }
        .navigationTitle(isNew ? t("New post", "Новый пост", "Yangi post") : (item.title.isEmpty ? t("Post", "Пост", "Post") : item.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isNew { ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) { Button(tr("connect_save")) { Task { await save() } }.disabled(locked || item.title.trimmingCharacters(in: .whitespaces).isEmpty) }
        }
        .sheet(isPresented: $generating) {
            NavigationStack { ImageGeneratorView { file in
                if item.type == .carousel { if carousel.count < 10 { carousel.append(file) } } else if item.type != .reel { mediaFile = file; item.mediaId = file.id }
            } }
        }
        .sheet(isPresented: $picking) { NavigationStack { MediaPickerSheet(item: item, selected: $mediaFile, carousel: $carousel) } }
        .confirmationDialog(t("Delete this post?", "Удалить пост?", "Post o'chirilsinmi?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(t("Delete", "Удалить", "O'chirish"), role: .destructive) { Task { await delete() } }
        }
        .confirmationDialog(t("Draft another version?", "Создать ещё вариант?", "Yana bir variant yaratilsinmi?"), isPresented: Binding(get: { costNotice != nil }, set: { if !$0 { costNotice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { costNotice = nil; draftAnother() }
            Button(tr("connect_cancel"), role: .cancel) { costNotice = nil }
        } message: { Text(costNotice ?? "") }
        .task { await load() }
    }

    // MARK: Sections

    @ViewBuilder private var statusSection: some View {
        Section {
            HStack {
                Chip(text: item.status.label, color: item.status.color)
                Text(item.agentRole.title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let at = item.approvedAt { Text(t("Approved \(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened))", "Одобрено \(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened))", "Tasdiqlangan \(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened))")).font(.caption).foregroundStyle(.secondary) }
            }
            if item.status == .scheduled {
                Text(t("Scheduled in this app. It is published when the time comes and the app can run. Instagram has not accepted it yet.",
                       "Запланировано в этом приложении. Оно опубликуется, когда наступит время и приложение сможет работать. Instagram его ещё не принял.",
                       "Shu ilovada rejalashtirilgan. Vaqti kelganda va ilova ishlay olganda e'lon qilinadi. Instagram uni hali qabul qilmagan.")).font(.footnote).foregroundStyle(.secondary)
            }
            if locked { Text(t("This post is on its way or already published, so it cannot be edited.", "Пост уже публикуется или опубликован, поэтому его нельзя редактировать.", "Post e'lon qilinmoqda yoki e'lon qilingan, shuning uchun tahrirlab bo'lmaydi.")).font(.footnote).foregroundStyle(.secondary) }
            if let message { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) }
        }
    }

    @ViewBuilder private var mediaSection: some View {
        Section(t("Media", "Медиа", "Media")) {
            if item.type == .carousel {
                Text(t("\(carousel.count) of 2–10 images chosen", "Выбрано изображений: \(carousel.count) из 2–10", "2–10 tadan \(carousel.count) ta rasm tanlangan")).font(.subheadline)
                ScrollView(.horizontal) { HStack { ForEach(carousel) { MediaThumbnail(file: $0).frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8)) } } }
            } else if let mediaFile {
                MediaThumbnail(file: mediaFile).frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(mediaFile.displayName)
            } else { Text(t("No image or video yet. Instagram needs one.", "Пока нет изображения или видео. Для Instagram нужно.", "Hozircha rasm yoki video yo'q. Instagram uchun kerak.")).font(.footnote).foregroundStyle(.secondary) }
            Button(item.type == .carousel ? t("Choose images", "Выбрать изображения", "Rasmlarni tanlash") : t("Choose from the Media Library", "Выбрать из Медиатеки", "Media kutubxonasidan tanlash")) { picking = true }
            if item.type != .reel { Button { generating = true } label: { Label(t("Generate an image with AI", "Создать изображение с ИИ", "AI bilan rasm yaratish"), systemImage: "wand.and.stars") } }
            if mediaFile != nil && item.type != .carousel { Button(t("Remove", "Убрать", "Olib tashlash"), role: .destructive) { mediaFile = nil; item.mediaId = nil } }
        }
    }

    @ViewBuilder private var actionsSection: some View {
        if !isNew {
            Section {
                if [.draft, .review, .failed].contains(item.status) {
                    Button { Task { await approve() } } label: { Label(tr("plan_post_approve"), systemImage: "checkmark.seal") }.buttonStyle(.nexioProminent)
                }
                if item.status == .approved {
                    Button { Task { await schedule() } } label: { Label(t("Schedule in the app", "Запланировать в приложении", "Ilovada rejalashtirish"), systemImage: "clock") }.buttonStyle(.nexioProminent)
                }
                if item.status == .scheduled {
                    Button { Task { await unschedule() } } label: { Label(tr("plan_post_cancel_schedule"), systemImage: "clock.badge.xmark") }
                }
                Button { Task { await duplicate() } } label: { Label(t("Duplicate", "Дублировать", "Nusxa olish"), systemImage: "plus.square.on.square") }
                Button { Task { costNotice = await PaidRun.notice(app) ?? "" ; if costNotice == "" { costNotice = nil; draftAnother() } } } label: {
                    if drafting { ProgressView() } else { Label(t("Draft another version with AI", "Создать ещё вариант с ИИ", "AI bilan yana bir variant"), systemImage: "sparkles") }
                }
                Button(t("Delete", "Удалить", "O'chirish"), role: .destructive) { confirmDelete = true }
            } footer: { Text(t("Publishing to Instagram happens on the Instagram screen, after your approval.", "Публикация в Instagram выполняется на экране Instagram после вашего одобрения.", "Instagram'ga e'lon qilish sizning tasdig'ingizdan keyin Instagram ekranida bajariladi.")) }
        }
    }

    @ViewBuilder private var historySection: some View {
        if !history.isEmpty {
            Section(t("History", "История", "Tarix")) {
                ForEach(history) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.subheadline)
                        Text(Date(timeIntervalSince1970: Double(e.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, axis: Axis = .horizontal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField("…", text: text, axis: axis).lineLimit(axis == .vertical ? 2...8 : 1...1).accessibilityLabel(label)
        }
    }

    // MARK: Loading and saving

    private func load() async {
        guard !loaded else { return }
        loaded = true
        if let id = itemId, let found = try? await app.content.item(id) {
            item = found; original = found
            hasDate = found.scheduledAt != nil
            if let at = found.scheduledAt { date = Date(timeIntervalSince1970: Double(at) / 1000) }
        } else {
            let now = NexioClock.system.now()
            item = ContentItem(title: "", createdAt: now, updatedAt: now)
            item.status = .draft
            if let startDate { hasDate = true; date = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: startDate) ?? startDate }
        }
        await reloadMedia()
        await reloadHistory()
    }

    private func reloadMedia() async {
        mediaFile = nil; carousel = []
        if let id = item.mediaId { mediaFile = try? await app.media.byId(id) }
        if item.id != 0 { carousel = (try? await app.content.carouselMedia(item.id)) ?? [] }
    }

    private func reloadHistory() async {
        guard item.id != 0 else { history = []; return }
        var all: [ActivityEntry] = []
        for await entries in app.activity.observeActivity(limit: 300) { all = entries; break }
        history = all.filter { $0.detail.hasPrefix("#\(item.id) ") }
    }

    private func audit(_ title: String) async {
        try? await app.activity.log(title, detail: "#\(item.id) \(item.title)")
        await reloadHistory()
    }

    private func millis() -> Int64? { hasDate ? Int64(date.timeIntervalSince1970 * 1000) : nil }

    /// Writes the fields. For an existing post, `edited` decides whether the change needs a new approval.
    @discardableResult
    private func persist(carouselChanged: Bool = false) async -> Bool {
        var toSave = item
        toSave.scheduledAt = millis()
        if let original { toSave = ContentWorkflow.edited(before: original, after: toSave, carouselChanged: carouselChanged) }
        do {
            toSave.id = try await app.content.save(toSave)
            if toSave.type == .carousel { try await app.content.setCarouselMedia(toSave.id, mediaIds: carousel.map(\.id)) }
            let wasReset = original.map { $0.status != toSave.status } ?? false
            item = toSave; original = toSave
            if wasReset { await audit(t("Edited after approval, back to review", "Изменено после одобрения, снова на проверке", "Tasdiqdan keyin tahrirlandi, qayta tekshiruvda")) }
            return true
        } catch { show(error.localizedDescription, error: true); return false }
    }

    private func save() async {
        let wasNew = isNew
        item.mediaId = item.type == .carousel ? nil : (mediaFile?.id ?? item.mediaId)
        guard await persist(carouselChanged: true) else { return }
        if wasNew { await audit(t("Post created", "Пост создан", "Post yaratildi")); dismiss() } else { show(tr("shell_saved"), error: false) }
    }

    private func approve() async {
        item.mediaId = item.type == .carousel ? nil : (mediaFile?.id ?? item.mediaId)
        guard await persist() else { return }
        do {
            let approved = try ContentWorkflow.approve(item, now: NexioClock.system.now(), children: carousel)
            item.id = try await app.content.save(approved)
            item = approved; original = approved
            await audit(tr("plan_post_log_approved")); show(tr("plan_post_approved"), error: false)
        } catch { show(error.localizedDescription, error: true) }
    }

    private func schedule() async {
        guard await persist() else { return }
        do {
            let scheduled = try ContentWorkflow.schedule(item, now: NexioClock.system.now(), children: carousel)
            item.id = try await app.content.save(scheduled)
            item = scheduled; original = scheduled
            await audit(t("Scheduled in the app", "Запланировано в приложении", "Ilovada rejalashtirildi")); show(ContentStatus.scheduled.label, error: false)
        } catch { show(error.localizedDescription, error: true) }
    }

    private func unschedule() async {
        do {
            let back = try ContentWorkflow.unschedule(item)
            item.id = try await app.content.save(back)
            item = back; original = back
            await audit(tr("plan_post_cancel_schedule"))
        } catch { show(error.localizedDescription, error: true) }
    }

    private func duplicate() async {
        var copy = item
        copy.id = 0; copy.planId = nil; copy.status = .draft; copy.approvedAt = nil; copy.errorMessage = nil; copy.scheduledAt = nil
        copy.title += t(" (copy)", " (копия)", " (nusxa)")
        copy.createdAt = NexioClock.system.now()
        do {
            let newId = try await app.content.save(copy)
            if copy.type == .carousel { try await app.content.setCarouselMedia(newId, mediaIds: carousel.map(\.id)) }
            try? await app.activity.log(t("Post duplicated", "Пост продублирован", "Post nusxalandi"), detail: "#\(newId) \(copy.title)")
            show(t("Copy saved as a draft.", "Копия сохранена как черновик.", "Nusxa qoralama sifatida saqlandi."), error: false)
        } catch { show(error.localizedDescription, error: true) }
    }

    private func delete() async {
        do { try await app.content.delete(item); try? await app.activity.log(t("Post deleted", "Пост удалён", "Post o'chirildi"), detail: "#\(item.id) \(item.title)"); dismiss() }
        catch { show(error.localizedDescription, error: true) }
    }

    /// A new draft from the same idea. The original is left as it is.
    private func draftAnother() {
        drafting = true
        let idea = [item.title, item.description].filter { !$0.isEmpty }.joined(separator: ". ")
        draftTask = Task {
            do { _ = try await app.planner.draftPost(idea: idea, type: item.type, scheduledAt: nil); show(t("A new draft is waiting in the calendar.", "Новый черновик ждёт в календаре.", "Yangi qoralama kalendarda kutmoqda."), error: false) }
            catch is CancellationError {}
            catch { show(error.localizedDescription, error: true) }
            drafting = false; draftTask = nil
        }
    }

    private func show(_ text: String, error: Bool) { message = text; isError = error }
}

/// Picks a post's image or video from the library; for a carousel, 2 to 10 images in the chosen order.
struct MediaPickerSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let item: ContentItem
    @Binding var selected: MediaFile?
    @Binding var carousel: [MediaFile]
    @State private var files: [MediaFile] = []

    private var isCarousel: Bool { item.type == .carousel }

    var body: some View {
        ScrollView {
            if files.isEmpty { Text(t("The Media Library is empty. Add files there first.", "Медиатека пуста. Сначала добавьте файлы.", "Media kutubxonasi bo'sh. Avval fayl qo'shing.")).foregroundStyle(.secondary).padding(24) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(files) { f in
                    Button { tap(f) } label: {
                        MediaThumbnail(file: f).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .topTrailing) { badge(f) }
                    }.buttonStyle(.plain).accessibilityLabel(f.displayName)
                }
            }.padding(16)
        }
        .navigationTitle(t("Choose media", "Выбор медиа", "Media tanlash"))
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("Done", "Готово", "Tayyor")) { dismiss() } } }
        .task { for await all in app.media.observeAll() { files = all.filter { isCarousel ? $0.kind == .image : ($0.kind == .image || $0.kind == .video) } } }
    }

    @ViewBuilder private func badge(_ f: MediaFile) -> some View {
        if isCarousel, let i = carousel.firstIndex(where: { $0.id == f.id }) {
            Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).padding(6).background(Nexio.primaryFill, in: Circle()).padding(4)
        } else if !isCarousel, selected?.id == f.id {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Nexio.primaryFill).padding(4)
        }
    }

    private func tap(_ f: MediaFile) {
        if isCarousel {
            if let i = carousel.firstIndex(where: { $0.id == f.id }) { carousel.remove(at: i) } else if carousel.count < ContentWorkflow.carouselMax { carousel.append(f) }
        } else { selected = f; dismiss() }
    }
}
