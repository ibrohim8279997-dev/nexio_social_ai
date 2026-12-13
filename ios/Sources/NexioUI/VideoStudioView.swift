import SwiftUI
import AVKit
import Photos
import PhotosUI
import NexioDomain

extension VideoStatus {
    var label: String { tr("video_status_\(rawValue.lowercased())") }
    var color: Color {
        switch self {
        case .ready: Nexio.success
        case .failed: Nexio.danger
        case .conceptReady, .qcReview: Nexio.warning
        case .generating, .rendering: Nexio.primaryText
        default: Color.secondary
        }
    }
}

/// Video projects. A new one is either an AI video (a provider generates the footage) or a photo video (photos assembled
/// on this phone). Local editing does not create motion that was not in the photos.
struct VideoStudioView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var projects: [VideoProject] = []
    @State private var open: Int64?

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Card { PresenterRow() }
                if projects.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(Nexio.primary).accessibilityHidden(true)
                        Text(t("No video projects yet", "Видеопроектов пока нет", "Hozircha video loyihalar yo'q")).font(.headline)
                        Text(t("Turn product photos into a video, or have an AI provider generate one.", "Превратите фото товаров в видео или попросите ИИ-провайдера создать видео.", "Mahsulot rasmlarini videoga aylantiring yoki AI provayderdan video yaratishni so'rang.")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(.vertical, 40)
                }
                ForEach(projects) { p in
                    NavigationLink { VideoProjectView(projectId: p.id) } label: {
                        Card {
                            AdaptiveStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.title).font(.subheadline.weight(.semibold))
                                    Text("\(p.mode == .fullAi ? t("AI video", "ИИ-видео", "AI video") : t("Photo video", "Видео из фото", "Fotodan video")) · \(p.aspectWidth):\(p.aspectHeight) · \(p.durationSeconds)s").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Chip(text: p.status.label, color: p.status.color)
                            }
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_tab_video_title")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { AutopilotView() } label: { Image(systemName: "calendar.badge.clock") }.accessibilityLabel(t("Autopilot", "Автопилот", "Avtopilot"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { create(.photoBased) } label: { Label(t("Photo video", "Видео из фото", "Fotodan video"), systemImage: "photo.stack") }
                    Button { create(.fullAi) } label: { Label(t("AI video", "ИИ-видео", "AI video"), systemImage: "sparkles") }
                } label: { Image(systemName: "plus") }.accessibilityLabel(t("New project", "Новый проект", "Yangi loyiha"))
            }
        }
        .navigationDestination(item: $open) { VideoProjectView(projectId: $0) }
        .task { for await all in app.video.observeAll() { projects = all } }
    }

    private func create(_ mode: VideoMode) {
        Task {
            let now = NexioClock.system.now()
            var p = VideoProject(title: t("New video", "Новое видео", "Yangi video"), mode: mode, createdAt: now, updatedAt: now)
            p.shortSidePx = 720
            if let id = try? await app.video.save(p) { open = id }
        }
    }
}

/// One project: settings, photos in order, concept, text and sound, then export. This is also the editor: order, length,
/// transition, caption, audio levels and export size are all changed here.
struct VideoProjectView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    let projectId: Int64

    @State private var project = VideoProject(title: "", mode: .photoBased, createdAt: 0, updatedAt: 0)
    @State private var loaded = false
    @State private var photos: [MediaFile] = []
    @State private var output: MediaFile?
    @State private var music: MediaFile?
    @State private var voiceVolume = 1.0
    @State private var musicVolume = 0.25
    @State private var voiceover: MediaFile?
    @State private var hasClonedVoice = false
    @State private var scenes: [VideoScene] = []
    @State private var directorText = ""
    @State private var routes: [(String, String?)] = []
    @State private var directorBusy = false
    @State private var directorResult: DirectorResult?
    @State private var directorUndo: EditingState?
    @State private var directorModel: String?
    @State private var scenesLoaded = false
    @State private var previewClip: MediaFile?
    @State private var useClonedVoice = true
    @State private var useFreeVoice = false
    @State private var recordVoice = false
    @State private var pickVoice = false
    @State private var musicAdvice: (name: String, id: Int64, reason: String)?
    @State private var adviceBusy = false
    @State private var slideTimes: [String: Double] = [:]
    @State private var overlays: [TextOverlay] = []
    @State private var videoModels: [AIModel] = []
    @State private var saveTask: Task<Void, Never>?
    @State private var work: Task<Void, Never>?
    @State private var progress = 0
    @State private var working = false
    @State private var message: String?
    @State private var isError = false
    @State private var notice: String?
    @State private var pendingAction: (() -> Void)?
    @State private var pickPhotos = false
    @State private var pickMusic = false
    @State private var confirmDelete = false
    @State private var freeBytes: Int64?
    @State private var questions: [SceneStudio.Question] = []
    @State private var stage: String?
    @State private var voiceCheck: String?
    @State private var outputHasAudio: Bool?
    @State private var confirmPublishNow = false
    @State private var cloudKind: CloudStudioKind = .realistic3D
    @State private var cloudLink = ""
    @State private var useClaude = false
    @State private var videoStyle: VideoStyle = .default
    /// The clips of this video are a cheaper preview until the owner asks for the final render.
    @State private var renderQuality: RenderQuality = .final
    @State private var cloudReady = false
    @State private var cloudPending = false

    private let aspects: [(String, Int, Int)] = [("9:16", 9, 16), ("1:1", 1, 1), ("16:9", 16, 9)]

    private var screen: some View {
        NexioForm {
            statusSection
            basicsSection
            if project.mode == .photoBased { photosSection; overlaysSection }
            if project.mode == .fullAi { generateSection; scenesSection; overlaysSection }
            if CloudStudio.enabled { cloudSection }
            modelsSection
            directorSection
            if project.mode == .photoBased { conceptSection }
            textAndSoundSection
            exportSection
            if let output { resultSection(output) }
            Section { Button(t("Delete project", "Удалить проект", "Loyihani o'chirish"), role: .destructive) { confirmDelete = true } }
        }
        .navigationTitle(project.title.isEmpty ? t("Video", "Видео", "Video") : project.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .sheet(isPresented: $pickPhotos) { NavigationStack { VideoPhotoPicker(selected: photos) { chosen in photos = chosen; Task { try? await app.video.setPhotos(projectId, mediaIds: chosen.map(\.id)) } } } }
        .sheet(isPresented: Binding(get: { !questions.isEmpty }, set: { if !$0 { questions = [] } })) {
            NavigationStack {
                ClarifySheet(questions: questions) { answers in
                    questions = []
                    if !answers.isEmpty { project.objective += "\n\n" + answers }
                    startGenerateVideo(skipQuestions: true)
                }
            }
        }
        .sheet(item: $previewClip) { clip in NavigationStack { ClipPreview(file: clip) } }
        .sheet(isPresented: $recordVoice) { NavigationStack { VoiceRecorderSheet(title: project.title) { file in voiceover = file; project.voiceoverMediaId = file.id } } }
        .sheet(isPresented: $pickVoice) { NavigationStack { MusicPicker(selected: $voiceover, onlyVoice: true) { f in project.voiceoverMediaId = f?.id } } }
        .sheet(isPresented: $pickMusic) { NavigationStack { MusicPicker(selected: $music) { m in project.musicMediaId = m?.id } } }
        .confirmationDialog(t("Run this step?", "Запустить этот шаг?", "Bu qadam bajarilsinmi?"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { let go = pendingAction; notice = nil; pendingAction = nil; go?() }
            Button(tr("connect_cancel"), role: .cancel) { notice = nil; pendingAction = nil }
        } message: { Text(notice ?? "") }
        .confirmationDialog(t("Post this video to Instagram now?", "Опубликовать это видео в Instagram сейчас?", "Bu videoni hozir Instagram'ga e'lon qilaymi?"), isPresented: $confirmPublishNow, titleVisibility: .visible) {
            Button(t("Post now", "Опубликовать", "E'lon qilish")) { if let output { Task { await publishNow(output) } } }
        } message: { Text(t("It becomes public on your account. The caption and hashtags are written by the AI.", "Оно станет публичным в вашем аккаунте. Подпись и хештеги пишет ИИ.", "U akkauntingizda ommaviy bo'ladi. Sarlavha va hashtaglarni AI yozadi.")) }
        .confirmationDialog(t("Delete this project?", "Удалить проект?", "Loyiha o'chirilsinmi?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(t("Delete", "Удалить", "O'chirish"), role: .destructive) { Task { try? await app.video.delete(project); dismiss() } }
        } message: { Text(t("The finished video stays in the Media Library.", "Готовое видео останется в Медиатеке.", "Tayyor video Media kutubxonasida qoladi.")) }
    }

    private var screenWithLoading: some View {
        screen
        .task { await load() }
        .task { await refreshRoutes() }
        .task { await refreshCloud() }
        .task { useClaude = ((try? await app.settings.get(SettingKeys.videoUseClaude(projectId))) ?? nil) == "1" }
        .task { videoStyle = await app.videoPipeline.videoStyle(projectId) }
        .task { renderQuality = await app.videoPipeline.renderQuality(projectId) }
        .onAppear { Task { hasClonedVoice = !(((try? await app.settings.get(SettingKeys.clonedVoiceId)) ?? "").isEmpty) } }
        .task { for await p in app.video.observe(projectId) { if let p, saveTask == nil { apply(p) } } }
        .task {
            for await m in app.providers.observeModels() {
                let kling = Set(((try? await app.providers.providers()) ?? []).filter { $0.type == .kling }.map(\.id))
                videoModels = m.filter { $0.selected && $0.supportsVideo && kling.contains($0.providerId) }
            }
        }
    }

    var body: some View {
        screenWithLoading
        .onChange(of: project) { _, _ in if loaded { scheduleSave() } }
        .onChange(of: voiceVolume) { _, v in Task { try? await app.settings.set(SettingKeys.videoVoiceVolume(projectId), String(v)) } }
        .onChange(of: slideTimes) { _, v in Task { try? await app.settings.set(SettingKeys.videoSlideSeconds(projectId), v.isEmpty ? "" : VideoTimeline.encode(v)) } }
        .onChange(of: overlays) { _, v in Task { try? await app.settings.set(SettingKeys.videoOverlays(projectId), v.isEmpty ? "" : VideoTimeline.encode(v)) } }
        .onChange(of: scenes) { _, v in if scenesLoaded { Task { try? await app.videoPipeline.saveScenes(projectId, v) } } }
        .onChange(of: useClonedVoice) { _, v in Task { try? await app.settings.set(SettingKeys.videoUseClonedVoice(projectId), v ? "1" : "0") } }
        .onChange(of: musicVolume) { _, v in Task { try? await app.settings.set(SettingKeys.videoMusicVolume(projectId), String(v)) } }
    }

    // MARK: Sections

    @ViewBuilder private var statusSection: some View {
        Section {
            HStack { Chip(text: project.status.label, color: project.status.color); Spacer() }
            if working {
                if let stage { Text(stage).font(.footnote.weight(.semibold)) }
                ProgressView(value: Double(progress), total: 100).accessibilityLabel(t("Progress", "Прогресс", "Jarayon")).accessibilityValue("\(progress)%")
                Button(tr("connect_cancel"), role: .cancel) { work?.cancel() }
            }
            if let e = project.errorMessage, project.status == .failed { Text(e).font(.footnote).foregroundStyle(Nexio.danger) }
            if let message { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) }
        }
    }

    @ViewBuilder private var basicsSection: some View {
        Section(t("Project", "Проект", "Loyiha")) {
            TextField(t("Title", "Название", "Sarlavha"), text: $project.title)
            TextField(t("What is this video for?", "Для чего это видео?", "Bu video nima uchun?"), text: $project.objective, axis: .vertical).lineLimit(1...4)
            Picker(t("Shape", "Формат", "Shakl"), selection: Binding(get: { "\(project.aspectWidth):\(project.aspectHeight)" }, set: { v in
                if let a = aspects.first(where: { $0.0 == v }) { project.aspectWidth = a.1; project.aspectHeight = a.2 }
            })) { ForEach(aspects, id: \.0) { Text($0.0).tag($0.0) } }.pickerStyle(.segmented)
            Stepper(t("Length: \(project.durationSeconds) s", "Длительность: \(project.durationSeconds) с", "Davomiyligi: \(project.durationSeconds) s"), value: $project.durationSeconds, in: 3...60)
                .disabled(project.mode == .photoBased && !slideTimes.isEmpty)
            if project.mode == .photoBased {
                Picker(t("Transition", "Переход", "O'tish"), selection: $project.transition) {
                    Text(t("Cut", "Склейка", "Kesish")).tag(VideoTransition.none); Text(t("Fade", "Затухание", "So'nish")).tag(VideoTransition.fade); Text(t("Slow zoom", "Медленный зум", "Sekin yaqinlashtirish")).tag(VideoTransition.zoom)
                }
            }
        }
    }

    @ViewBuilder private var photosSection: some View {
        Section {
            if photos.isEmpty { Text(t("No photos yet.", "Фото пока нет.", "Hozircha rasmlar yo'q.")).font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(photos.enumerated()), id: \.element.id) { i, f in
                HStack(spacing: 10) {
                    Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 18)
                    MediaThumbnail(file: f).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(f.displayName).font(.subheadline).lineLimit(1)
                        if f.kind == .video {
                            Label(t("Video clip, \(slideSeconds(of: f).formatted()) s with its own sound", "Видеоклип, \(slideSeconds(of: f).formatted()) с, со своим звуком", "Videoklip, \(slideSeconds(of: f).formatted()) s, o'z ovozi bilan"), systemImage: "play.rectangle").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Stepper(value: Binding(get: { slideSeconds(of: f) }, set: { slideTimes = customTimes(setting: f, to: $0) }),
                                    in: VideoTimeline.minSlide...VideoTimeline.maxSlide, step: VideoTimeline.step) {
                                Text(t("\(slideSeconds(of: f).formatted()) s on screen", "\(slideSeconds(of: f).formatted()) с на экране", "Ekranda \(slideSeconds(of: f).formatted()) s")).font(.caption)
                            }
                        }
                    }
                }
            }
            .onMove { from, to in photos.move(fromOffsets: from, toOffset: to); Task { try? await app.video.setPhotos(projectId, mediaIds: photos.map(\.id)) } }
            .onDelete { offsets in photos.remove(atOffsets: offsets); Task { try? await app.video.setPhotos(projectId, mediaIds: photos.map(\.id)) } }
            Button { pickPhotos = true } label: { Label(t("Choose photos and videos", "Выбрать фото и видео", "Rasm va videolarni tanlash"), systemImage: "photo.on.rectangle") }
            if !slideTimes.isEmpty {
                Text(t("Total length: \(totalSeconds) s (from your own times)", "Общая длительность: \(totalSeconds) с (по вашему времени)", "Umumiy davomiylik: \(totalSeconds) s (o'zingiz belgilagan vaqtlardan)")).font(.footnote)
                Button(t("Equal time for every photo", "Поровну на каждое фото", "Har bir rasmga teng vaqt")) { slideTimes = [:] }
            }
        } header: { Text(t("Photos, in order", "Фото по порядку", "Rasmlar, tartib bilan")) } footer: {
            Text(t("Tap Edit to reorder or remove. Photos come from your Media Library; the originals are never changed. Unless you set a photo's time, each photo gets an equal share of the length.", "Нажмите «Изменить», чтобы переставить или убрать. Фото берутся из Медиатеки, оригиналы не меняются. Если не задать время для фото, каждому достаётся равная доля длительности.", "Tartiblash yoki olib tashlash uchun Tahrirlashni bosing. Rasmlar Media kutubxonasidan olinadi, asl nusxalar o'zgarmaydi. Rasm vaqtini o'zgartirmasangiz, davomiylik teng bo'linadi."))
        }
    }

    @ViewBuilder private var overlaysSection: some View {
        Section {
            ForEach($overlays) { $o in
                VStack(alignment: .leading, spacing: 6) {
                    TextField(t("Text", "Текст", "Matn"), text: $o.text, axis: .vertical).lineLimit(1...3)
                    Picker(t("Position", "Положение", "Joylashuv"), selection: $o.position) {
                        Text(t("Top", "Сверху", "Tepa")).tag(TextOverlay.Position.top); Text(t("Middle", "Центр", "O'rta")).tag(TextOverlay.Position.center); Text(t("Bottom", "Снизу", "Past")).tag(TextOverlay.Position.bottom)
                    }.pickerStyle(.segmented)
                    Stepper(t("From \(o.start.formatted()) s", "С \(o.start.formatted()) с", "\(o.start.formatted()) s dan"), value: $o.start, in: 0...max(Double(totalSeconds) - 0.5, 0), step: 0.5)
                    Stepper(t("Until \(o.end.formatted()) s", "До \(o.end.formatted()) с", "\(o.end.formatted()) s gacha"), value: $o.end, in: 0.5...Double(max(totalSeconds, 1)), step: 0.5)
                    if o.end <= o.start { Text(t("It ends before it starts, so it will not show.", "Заканчивается раньше начала, поэтому не будет показан.", "Boshlanishidan oldin tugaydi, shuning uchun ko'rinmaydi.")).font(.caption).foregroundStyle(Nexio.warning) }
                }
            }
            .onDelete { overlays.remove(atOffsets: $0) }
            Button { overlays.append(TextOverlay(text: "", start: 0, end: Double(min(max(totalSeconds, 1), 3)))) } label: { Label(t("Add text over the video", "Добавить текст поверх видео", "Video ustiga matn qo'shish"), systemImage: "textformat") }
                .disabled(overlays.count >= 10)
        } header: { Text(t("Text layers", "Текстовые слои", "Matn qatlamlari")) } footer: {
            Text(t("Each line shows between the two times you set. Up to 10.", "Каждая строка показывается между заданными моментами. До 10.", "Har bir matn belgilangan ikki vaqt oralig'ida ko'rinadi. 10 tagacha."))
        }
    }

    // MARK: One-tap AI video

    private var ideaIsEmpty: Bool { [project.objective, project.script, project.storyboard].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && scenes.isEmpty }

    @ViewBuilder private var generateSection: some View {
        Section {
            PresenterRow()
            ProductPhotoRow(projectId: projectId)
            VideoStylePicker(selection: Binding(get: { videoStyle }, set: { v in
                videoStyle = v; Task { await app.videoPipeline.setVideoStyle(projectId, v) }
            }))
            Toggle(t("Always ask me questions first", "Всегда сначала задавать мне вопросы", "Har doim avval menga savol berilsin"), isOn: Binding(get: { useClaude }, set: { v in
                useClaude = v; Task { try? await app.settings.set(SettingKeys.videoUseClaude(projectId), v ? "1" : "0") }
            }))
            Text(t("Claude always writes the shot list and the Kling prompt of every shot. Off: it asks questions only when the idea is too short or too long.",
                   "Claude всегда пишет шот-лист и промпт Kling для каждого шота. Выкл.: вопросы задаются, только если идея слишком короткая или слишком длинная.",
                   "Claude har doim shot-list va har bir shot uchun Kling promptini yozadi. O'chiq: savollar faqat g'oya juda qisqa yoki juda uzun bo'lsa beriladi.")).font(.caption).foregroundStyle(.secondary)
            Button { ask(seconds: max(project.durationSeconds, SceneStudio.totalSeconds(scenes))) { startGenerateVideo() } } label: { Label(t("Generate video", "Создать видео", "Video yaratish"), systemImage: "play.rectangle.fill") }
                .buttonStyle(.nexioProminent).disabled(working || ideaIsEmpty || videoModels.isEmpty)
            if !project.qualityNotes.isEmpty && project.status == .ready { Text(project.qualityNotes).font(.footnote).foregroundStyle(project.voiceoverMediaId == nil ? Nexio.warning : Color.secondary) }
            if output != nil && renderQuality == .draft && !scenes.isEmpty {
                let config = app.videoPipeline.studioConfig
                Button { ask(seconds: SceneStudio.totalSeconds(scenes)) { startFinalRender() } } label: {
                    Label(t("Final render (\(config.finalResolution))", "Финальный рендер (\(config.finalResolution))", "Yakuniy render (\(config.finalResolution))"), systemImage: "sparkles.tv")
                }.buttonStyle(.bordered).disabled(working)
                Text(t("The preview was made at \(config.draftResolution). The final render makes every shot again at \(config.finalResolution) from the same shot list and first frames; Kling draws each clip anew, so details may differ a little.",
                       "Превью сделано в \(config.draftResolution). Финальный рендер заново снимает каждый шот в \(config.finalResolution) по тому же шот-листу и с теми же стартовыми кадрами; Kling рисует клип заново, поэтому детали могут немного отличаться.",
                       "Ko'rib chiqish \(config.draftResolution) sifatida qilingan. Yakuniy render har bir shotni o'sha shot-list va birinchi kadrlar bilan \(config.finalResolution) sifatida qayta oladi; Kling klipni qaytadan chizadi, shuning uchun tafsilotlar biroz farq qilishi mumkin."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if ideaIsEmpty && !working { Text(t("Write your idea above first.", "Сначала напишите идею выше.", "Avval yuqoriga g'oyangizni yozing.")).font(.footnote).foregroundStyle(.secondary) }
            if videoModels.isEmpty { Text(Msg.noModelForCapability(Capability.video.label)).font(.footnote).foregroundStyle(Nexio.warning) }
        } header: { Text(t("Video", "Видео", "Video")) } footer: {
            Text(t("One tap writes the scenes like a cinema commercial, shoots every one, joins them into a single video and adds a human-sounding voice (ElevenLabs when it is set up, in your language; otherwise the phone's voice in Russian). If your idea is too short, the AI asks a few quick questions first. Keep the app open while it works. If it stops, tap Generate video again: the finished scenes are kept and only the rest is made. Each clip is paid per second by your video provider.", "Одно нажатие: сцены пишутся как кино-реклама, снимается каждая, всё склеивается в одно видео и добавляется живой голос (ElevenLabs, если он подключён, на вашем языке; иначе голос телефона на русском). Если идея слишком короткая, ИИ сначала задаст несколько быстрых вопросов. Не закрывайте приложение, пока идёт работа. Если остановилось, нажмите «Создать видео» снова: готовые сцены сохраняются. Каждый клип оплачивается провайдеру посекундно.", "Bir bosish: sahnalar kino-reklama kabi yoziladi, har biri olinadi, hammasi bitta videoga birlashtiriladi va jonli ovoz qo'shiladi (ElevenLabs ulangan bo'lsa, o'z tilingizda; aks holda telefon ovozi ruscha). G'oya juda qisqa bo'lsa, AI avval bir nechta tezkor savol beradi. Ish davomida ilovani yopmang. To'xtab qolsa, «Video yaratish»ni yana bosing: tayyor sahnalar saqlanadi, faqat qolgani yaratiladi. Har bir klip uchun video provayder soniya bo'yicha haq oladi."))
        }
    }

    // MARK: Open-source tools in a Claude container

    @ViewBuilder private var cloudSection: some View {
        Section {
            Picker(t("Tool", "Инструмент", "Vosita"), selection: $cloudKind) { ForEach(CloudStudioKind.allCases) { Text($0.label).tag($0) } }
            Text(cloudKind.summary).font(.footnote).foregroundStyle(.secondary)
            if cloudKind.needsLink {
                TextField(t("Link to the long video (YouTube, Google Drive, Vimeo)", "Ссылка на длинное видео (YouTube, Google Drive, Vimeo)", "Uzun videoga havola (YouTube, Google Drive, Vimeo)"), text: $cloudLink)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            }
            if cloudKind.needsFootage && photos.isEmpty && scenes.allSatisfy({ $0.clipMediaId == nil }) {
                Text(t("Add your photos or videos to this project first.", "Сначала добавьте в проект свои фото или видео.", "Avval loyihaga o'z rasm yoki videolaringizni qo'shing.")).font(.footnote).foregroundStyle(Nexio.warning)
            }
            NavigationLink { CloudKeysView() } label: { Label(t("Keys of paid video services", "Ключи платных видеосервисов", "Pullik video xizmatlar kalitlari"), systemImage: "key") }
            Button {
                // The video agent's per-second estimate does not apply here: the container is paid from the Anthropic balance, up to the cap.
                Task {
                    if var text = await PaidRun.notice(app) {
                        // The realistic mode also shoots the scenes with the video provider, which is paid per second.
                        if cloudKind.shootsRealFootage && !videoModels.isEmpty { text += "\n" + costEstimate(seconds: max(project.durationSeconds, SceneStudio.totalSeconds(scenes))) }
                        notice = text; pendingAction = { startCloudVideo() }
                    } else { startCloudVideo() }
                }
            } label: {
                Label(cloudPending ? t("Keep waiting for the video", "Продолжить ждать видео", "Videoni kutishda davom etish") : t("Make in Claude", "Сделать в Claude", "Claude'da yaratish"), systemImage: "cloud")
            }
            .disabled(working || !cloudReady || (ideaIsEmpty && !cloudKind.needsFootage && !cloudKind.needsLink) || (cloudKind.needsLink && cloudLink.trimmingCharacters(in: .whitespaces).isEmpty && !cloudPending))
            if cloudPending && !working {
                Button(t("Stop the video in Claude", "Остановить видео в Claude", "Claude'dagi videoni to'xtatish"), role: .destructive) {
                    Task { await run { try await app.videoPipeline.stopCloudVideo(projectId) }; await refreshCloud(); await refreshOutput() }
                }
            }
            if !cloudReady { Text(CloudStudio.needsAnthropic).font(.footnote).foregroundStyle(Nexio.warning) }
        } header: { Text(t("Second way: open-source tools in Claude", "Второй способ: открытые инструменты в Claude", "Ikkinchi yo'l: Claude'dagi ochiq vositalar")) } footer: {
            Text(t("Claude installs the tool in a container in your Anthropic account and makes the whole video there; nothing is installed on this phone. The voice is made here first. Each video costs at most $\(CloudStudio.budgetCents / 100) of your Anthropic balance and takes 10 minutes to 2 hours; Realistic 3D also pays your video provider for the scenes. If the app closes, tap the button again: the same video is waited for, not paid twice.",
                   "Claude устанавливает инструмент в контейнере вашего аккаунта Anthropic и делает там всё видео; на телефон ничего не ставится. Голос делается здесь заранее. Одно видео стоит не больше $\(CloudStudio.budgetCents / 100) с баланса Anthropic и занимает от 10 минут до 2 часов; «Реалистичное 3D» также оплачивает сцены видеопровайдеру. Если приложение закрылось, нажмите кнопку снова: то же видео будет ожидаться, без повторной оплаты.",
                   "Claude vositani Anthropic akkauntingizdagi konteynerga o'rnatadi va butun videoni o'sha yerda yaratadi; telefonga hech narsa o'rnatilmaydi. Ovoz oldindan shu yerda tayyorlanadi. Bitta video Anthropic balansingizdan ko'pi bilan $\(CloudStudio.budgetCents / 100) turadi va 10 daqiqadan 2 soatgacha oladi; «Realistik 3D» sahnalar uchun video provayderga ham to'laydi. Ilova yopilib qolsa, tugmani yana bosing: o'sha video kutiladi, qayta to'lanmaydi."))
        }
    }

    private func refreshCloud() async {
        cloudReady = await app.cloudStudio.isAvailable()
        cloudPending = !((try? await app.settings.get(CloudStudio.sessionKey(projectId))) ?? nil ?? "").isEmpty
    }

    private func startCloudVideo() {
        let pipeline = app.videoPipeline, id = projectId, kind = cloudKind, link = cloudLink
        work = Task {
            await saveNow()
            await run { try await pipeline.cloudVideo(id, kind: kind, link: link, onStage: { s in Task { @MainActor in stage = s } }, onProgress: { p in Task { @MainActor in progress = p } }) }
            stage = nil; work = nil
            await reloadTexts()
            await refreshOutput()
            await refreshCloud()
        }
    }

    /// Asks the screenwriter whether the idea is enough (only when there are no scenes yet), then makes the whole video.
    private func startGenerateVideo(skipQuestions: Bool = false) {
        let pipeline = app.videoPipeline, id = projectId
        work = Task {
            await saveNow()
            await run {
                if !skipQuestions, scenes.isEmpty {
                    let asked = try await pipeline.clarify(id)
                    if !asked.isEmpty { questions = asked; return }
                }
                defer { Task { @MainActor in scenes = (try? await pipeline.scenes(id)) ?? scenes } }
                try await pipeline.generateVideo(id, onStage: { s in Task { @MainActor in stage = s } }, onProgress: { p in Task { @MainActor in progress = p } })
            }
            if !questions.isEmpty { message = nil }
            stage = nil; work = nil
            renderQuality = await pipeline.renderQuality(id)
            await reloadTexts()
            await refreshOutput()
        }
    }

    /// Makes every shot again at the final quality, then joins them.
    private func startFinalRender() {
        let pipeline = app.videoPipeline, id = projectId
        work = Task {
            await saveNow()
            await run {
                defer { Task { @MainActor in scenes = (try? await pipeline.scenes(id)) ?? scenes } }
                try await pipeline.renderFinal(id, onStage: { s in Task { @MainActor in stage = s } }, onProgress: { p in Task { @MainActor in progress = p } })
            }
            stage = nil; work = nil
            renderQuality = await pipeline.renderQuality(id)
            await reloadTexts()
            await refreshOutput()
        }
    }

    /// The pipeline may write the voiceover and caption; take them in so a later save of this screen does not erase them.
    private func reloadTexts() async {
        guard let p = try? await app.video.byId(projectId) else { return }
        project.voiceoverText = p.voiceoverText; project.captionText = p.captionText
    }

    // MARK: Scene studio (AI video, shot by shot)

    @ViewBuilder private var scenesSection: some View {
        Section {
            if scenes.isEmpty {
                Text(t("An AI video is built shot by shot: write the scenes yourself or let the Video agent split your script, generate a clip for each, then join them here with your voice, music and text.", "ИИ-видео собирается по кадрам: напишите сцены сами или попросите агента Video разбить сценарий, создайте клип для каждой сцены и соберите их здесь с вашим голосом, музыкой и текстом.", "AI video sahna-sahna yig'iladi: sahnalarni o'zingiz yozing yoki Video agentidan ssenariyni bo'lishni so'rang, har biri uchun klip yarating va bu yerda ovozingiz, musiqa va matn bilan birlashtiring.")).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Scene \(index + 1)", "Сцена \(index + 1)", "\(index + 1)-sahna")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField(t("What happens in this shot", "Что происходит в этом кадре", "Bu kadrda nima bo'ladi"), text: Binding(get: { scene.prompt }, set: { v in if let i = scenes.firstIndex(where: { $0.id == scene.id }) { scenes[i].prompt = v } }), axis: .vertical).lineLimit(2...6)
                    Stepper(value: Binding(get: { scene.seconds }, set: { v in if let i = scenes.firstIndex(where: { $0.id == scene.id }) { scenes[i].seconds = v } }), in: VideoScene.minSeconds...VideoScene.maxSeconds) {
                        Text(t("\(scene.seconds) s", "\(scene.seconds) с", "\(scene.seconds) s")).font(.subheadline)
                    }
                    if let clipId = scene.clipMediaId {
                        if let check = scene.check {
                            switch check.verdict {
                            case .passed: Chip(text: t("Checked by Claude", "Проверено Claude", "Claude tekshirdi"), color: Nexio.success)
                            case .failed:
                                Chip(text: t("Did not pass the check: look at it", "Не прошла проверку: посмотрите", "Tekshiruvdan o'tmadi: ko'rib chiqing"), color: Nexio.danger)
                                if !check.issues.isEmpty { Text(check.issues.joined(separator: "\n")).font(.footnote).foregroundStyle(Nexio.danger) }
                            case .notChecked: Chip(text: t("Not checked", "Не проверено", "Tekshirilmagan"), color: .secondary)
                            }
                        }
                        AdaptiveStack {
                            Chip(text: t("Clip ready", "Клип готов", "Klip tayyor"), color: Nexio.success)
                            if let who = scene.generatedWith { Text(who).font(.caption).foregroundStyle(.secondary) }
                            Button(t("Watch", "Смотреть", "Ko'rish")) { Task { previewClip = try? await app.media.byId(clipId) } }.buttonStyle(.bordered)
                            Button(t("Generate again", "Создать заново", "Qayta yaratish")) { ask(seconds: scene.seconds) { generateScenes([scene.id]) } }.buttonStyle(.bordered).disabled(working)
                        }
                    } else {
                        AdaptiveStack {
                            Chip(text: scene.failure == nil ? t("No clip yet", "Клипа ещё нет", "Klip hali yo'q") : t("Failed", "Ошибка", "Xato"), color: scene.failure == nil ? .secondary : Nexio.danger)
                            Button(t("Generate clip", "Создать клип", "Klip yaratish")) { ask(seconds: scene.seconds) { generateScenes([scene.id]) } }.buttonStyle(.bordered).disabled(working || scene.prompt.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if let failure = scene.failure { Text(ErrorHints.explained(failure)).font(.footnote).foregroundStyle(Nexio.danger) }
                    }
                }
            }
            .onMove { from, to in scenes.move(fromOffsets: from, toOffset: to) }
            .onDelete { scenes.remove(atOffsets: $0) }
            Button { scenes.append(VideoScene(prompt: "", seconds: 5)) } label: { Label(t("Add a scene", "Добавить сцену", "Sahna qo'shish"), systemImage: "plus") }.disabled(scenes.count >= VideoScene.maxScenes)
            NavigationLink { RenderLogView(projectId: projectId) } label: { Label(t("Render log", "Журнал рендера", "Render jurnali"), systemImage: "doc.text.magnifyingglass") }
            Button { ask { Task { await run { try await app.videoPipeline.planScenes(projectId); scenes = try await app.videoPipeline.scenes(projectId) }; await reloadTexts() } } } label: { Label(t("Write the shot list with Claude", "Написать шот-лист с Claude", "Claude bilan shot-list yozish"), systemImage: "sparkles") }
                .disabled(working || (project.script.isEmpty && project.storyboard.isEmpty && project.objective.isEmpty))
            let ready = scenes.filter { $0.clipMediaId != nil }.count
            if ready > 0 {
                Button { Task { work = Task { await run { try await app.videoPipeline.assembleScenes(projectId, partial: true, onProgress: { p in Task { @MainActor in progress = p } }) } }; await work?.value; work = nil; await reloadTexts(); await refreshOutput() } } label: {
                    Label(t("Join the finished clips into one video (\(ready) of \(scenes.count))", "Склеить готовые клипы в одно видео (\(ready) из \(scenes.count))", "Tayyor klipllarni bitta videoga birlashtirish (\(ready)/\(scenes.count))"), systemImage: "rectangle.stack.badge.play")
                }.disabled(working)
            }
        } header: { Text(t("Scenes", "Сцены", "Sahnalar")) } footer: {
            Text(t("Each clip is generated by your video provider and is paid per second. Clips are joined on this phone with your voice, music and text. Tap Edit to reorder or remove scenes. The AI keeps no memory between clips, so repeat key details (people, product, colours) in each scene.", "Каждый клип создаёт ваш видеопровайдер, оплата посекундная. Клипы собираются на этом телефоне с вашим голосом, музыкой и текстом. Нажмите «Изменить», чтобы переставить или убрать сцены. У ИИ нет памяти между клипами, поэтому повторяйте ключевые детали (люди, продукт, цвета) в каждой сцене.", "Har bir klipni video provayderingiz yaratadi, to'lov soniya bo'yicha. Klipllar shu telefonda ovozingiz, musiqa va matn bilan birlashtiriladi. Sahnalarni tartiblash yoki olib tashlash uchun Tahrirlashni bosing. AI klipllar orasida eslab qolmaydi, shuning uchun asosiy tafsilotlarni (odamlar, mahsulot, ranglar) har bir sahnada takrorlang."))
        }
    }

    /// One at a time, in order; a failed scene stops the run and keeps its reason on the scene.
    private func generateScenes(_ ids: [UUID]) {
        let pipeline = app.videoPipeline, id = projectId
        work = Task {
            await run {
                for sceneId in ids {
                    try Task.checkCancellation()
                    do { try await pipeline.generateScene(id, sceneId: sceneId, onProgress: { p in Task { @MainActor in progress = p } }) }
                    catch { scenes = (try? await pipeline.scenes(id)) ?? scenes; throw error }
                    scenes = (try? await pipeline.scenes(id)) ?? scenes
                }
            }
            work = nil
        }
    }

    private var photoIds: [Int64] { photos.map(\.id) }
    /// A video clip plays for its own length; only photos have a time to set.
    private var clipSeconds: [Int64: Double] {
        Dictionary(photos.compactMap { f in f.kind == .video ? f.durationMs.map { (f.id, Double($0) / 1000) } : nil }, uniquingKeysWith: { first, _ in first })
    }
    private var timeline: [Double] { VideoTimeline.durations(photoIds: photoIds, projectSeconds: project.durationSeconds, custom: slideTimes, fixed: clipSeconds) }
    private var totalSeconds: Int { slideTimes.isEmpty && clipSeconds.isEmpty ? project.durationSeconds : VideoTimeline.totalSeconds(timeline) }
    private func slideSeconds(of f: MediaFile) -> Double { photoIds.firstIndex(of: f.id).map { timeline[$0] } ?? 0 }
    /// Setting one photo's time pins every photo's current time, so the others keep what they showed.
    private func customTimes(setting f: MediaFile, to value: Double) -> [String: Double] {
        var out = Dictionary(uniqueKeysWithValues: zip(photoIds.map { "\($0)" }, timeline))
        out["\(f.id)"] = value
        return out
    }

    @ViewBuilder private var conceptSection: some View {
        Section {
            TextField(t("Script", "Сценарий", "Ssenariy"), text: $project.script, axis: .vertical).lineLimit(2...8)
            TextField(t("Storyboard or scenes", "Раскадровка или сцены", "Kadrlar rejasi yoki sahnalar"), text: $project.storyboard, axis: .vertical).lineLimit(2...8)
            if !project.qualityNotes.isEmpty { Text(project.qualityNotes).font(.footnote).foregroundStyle(.secondary) }
            Button { ask { Task { await run { try await app.videoPipeline.prepareConcept(projectId) } } } } label: { Label(t("Prepare concept with AI", "Подготовить концепцию с ИИ", "AI bilan konsepsiya tayyorlash"), systemImage: "sparkles") }
                .disabled(working || (project.mode == .photoBased && photos.isEmpty))
            if [.draft, .conceptReady, .failed].contains(project.status) {
                Button { Task { project.status = .approved; await saveNow() } } label: { Label(project.status == .conceptReady ? t("Approve concept", "Одобрить концепцию", "Konsepsiyani tasdiqlash") : t("Use my own text, skip AI", "Использовать свой текст, без ИИ", "O'z matnimdan foydalanish, AIsiz"), systemImage: "checkmark.seal") }
                    .disabled(working || (project.mode == .fullAi && project.script.isEmpty && project.storyboard.isEmpty))
            }
        } header: { Text(t("Concept", "Концепция", "Konsepsiya")) } footer: {
            Text(t("The concept is written by the agents and needs your approval before anything is generated or rendered.", "Концепцию пишут агенты, и до создания или сборки видео она требует вашего одобрения.", "Konsepsiyani agentlar yozadi va video yaratilishi yoki yig'ilishidan oldin sizning tasdig'ingizni talab qiladi."))
        }
    }

    @ViewBuilder private var textAndSoundSection: some View {
        Section {
            TextField(t("On-screen text (subtitle)", "Текст на экране (субтитр)", "Ekrandagi matn (subtitr)"), text: $project.captionText, axis: .vertical).lineLimit(1...3)
            if project.mode == .photoBased || project.mode == .fullAi {
                TextField(t("Voiceover text (AI speech)", "Текст озвучки (речь ИИ)", "Ovozli izoh matni (AI nutqi)"), text: $project.voiceoverText, axis: .vertical).lineLimit(1...4)
                if let m = music { Label(m.displayName, systemImage: "music.note").lineLimit(1) }
                Button { pickMusic = true } label: { Label(music == nil ? t("Choose music from the library", "Выбрать музыку из медиатеки", "Musiqani kutubxonadan tanlash") : t("Change music", "Сменить музыку", "Musiqani almashtirish"), systemImage: "music.note.list") }
                if music != nil { Button(t("Remove music", "Убрать музыку", "Musiqani olib tashlash"), role: .destructive) { music = nil; project.musicMediaId = nil } }
                NavigationLink { VoiceCloneView() } label: { Label(hasClonedVoice ? t("My cloned voice", "Мой клонированный голос", "Mening klon ovozim") : t("Clone my voice (ElevenLabs)", "Клонировать мой голос (ElevenLabs)", "Ovozimni klon qilish (ElevenLabs)"), systemImage: "person.wave.2") }
                Toggle(t("Free voice of this phone (reads Russian, English and more)", "Бесплатный голос телефона (читает по-русски, по-английски и др.)", "Telefonning bepul ovozi (rus, ingliz va boshqa tillarda o'qiydi)"), isOn: Binding(get: { useFreeVoice }, set: { v in
                    useFreeVoice = v
                    Task { try? await app.settings.set(SettingKeys.videoUseFreeVoice(projectId), v ? "1" : "0") }
                    // A voiceover already read by an AI voice is dropped, so the next video is read by the voice just chosen. A recording of the owner is kept.
                    if voiceover?.source == .aiGenerated { voiceover = nil; project.voiceoverMediaId = nil }
                }))
                Button {
                    let sample = project.voiceoverText.trimmingCharacters(in: .whitespacesAndNewlines)
                    do { voiceCheck = t("Playing: ", "Воспроизводится: ", "Eshittirilmoqda: ") + (try VoiceCheck.play(sample.isEmpty ? "Привет! Это проверка голоса для рекламного ролика." : String(sample.prefix(200)))) }
                    catch { voiceCheck = (error as? AiException)?.message ?? error.localizedDescription }
                } label: { Label(t("Hear the phone's voice", "Прослушать голос телефона", "Telefon ovozini eshitish"), systemImage: "speaker.wave.2") }
                if let voiceCheck { Text(voiceCheck).font(.footnote).foregroundStyle(.secondary) }
                if hasClonedVoice && !useFreeVoice { Toggle(t("Read the voiceover text in my cloned voice", "Читать текст озвучки моим клонированным голосом", "Ovozli izoh matnini klon ovozim bilan o'qish"), isOn: $useClonedVoice) }
                if let v = voiceover { Label(v.displayName, systemImage: "mic").lineLimit(1) }
                Button { recordVoice = true } label: { Label(voiceover == nil ? t("Record your voice", "Записать свой голос", "Ovozingizni yozish") : t("Record again", "Записать заново", "Qayta yozish"), systemImage: "mic.circle") }
                Button { pickVoice = true } label: { Label(t("Use a voice recording from the library", "Выбрать запись голоса из медиатеки", "Kutubxonadagi ovoz yozuvini tanlash"), systemImage: "waveform") }
                if voiceover != nil { Button(t("Remove my voice", "Убрать мой голос", "Ovozimni olib tashlash"), role: .destructive) { voiceover = nil; project.voiceoverMediaId = nil } }
                Button { ask { Task { await suggestMusic() } } } label: { Label(t("Suggest music from my library", "Подобрать музыку из моей медиатеки", "Kutubxonamdan musiqa tavsiya qilish"), systemImage: "sparkles") }
                    .disabled(working || adviceBusy)
                if adviceBusy { ProgressView() }
                if let a = musicAdvice {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t("Suggested: \(a.name)", "Предложено: \(a.name)", "Tavsiya: \(a.name)")).font(.subheadline.weight(.semibold))
                        if !a.reason.isEmpty { Text(a.reason).font(.footnote) }
                        Button(t("Use this track", "Использовать этот трек", "Shu trekni ishlatish")) { Task { if let m = try? await app.media.byId(a.id) { music = m; project.musicMediaId = m.id; musicAdvice = nil } } }.buttonStyle(.bordered)
                    }
                }
                VStack(alignment: .leading) { Text(t("Voiceover level", "Громкость озвучки", "Ovozli izoh balandligi")).font(.caption); Slider(value: $voiceVolume, in: 0...1) }
                VStack(alignment: .leading) { Text(t("Music level", "Громкость музыки", "Musiqa balandligi")).font(.caption); Slider(value: $musicVolume, in: 0...1) }
            }
        } header: { Text(t("Text and sound", "Текст и звук", "Matn va ovoz")) } footer: {
            Text(t("The AI does not hear your tracks. It picks from numbers measured on this phone (length, tempo, loudness) and the file names, and says so. Your own recorded voice is used as it is. A voice clone is made only from your own recording, only after you say it is your voice. Use music only if you made it or are licensed to use it. The app does not supply music.", "ИИ не слушает ваши треки: он выбирает по числам, измеренным на этом телефоне (длина, темп, громкость), и названиям файлов. Записанный вами голос используется как есть. Клон голоса создаётся только по вашей собственной записи и только после вашего подтверждения, что это ваш голос. Используйте музыку, только если вы её создали или у вас есть лицензия. Приложение музыку не предоставляет.", "AI treklaringizni eshitmaydi: u shu telefonda o'lchangan raqamlar (uzunlik, temp, balandlik) va fayl nomlari bo'yicha tanlaydi. O'zingiz yozgan ovoz o'zgarishsiz ishlatiladi. Ovoz klon faqat o'zingizning yozuvingizdan va ovoz o'zingizniki ekanini tasdiqlaganingizdan keyin yaratiladi. Musiqani faqat o'zingiz yaratgan yoki litsenziyangiz bo'lsa ishlating. Ilova musiqa bermaydi."))
        }
    }

    @ViewBuilder private var exportSection: some View {
        let size = project.outputSize()
        let withAudio = music != nil || !project.voiceoverText.isEmpty
        Section {
            Picker(t("Resolution", "Разрешение", "Ruxsat"), selection: $project.shortSidePx) { Text("540p").tag(540); Text("720p").tag(720); Text("1080p").tag(1080) }
            Picker(t("Frame rate", "Частота кадров", "Kadr chastotasi"), selection: $project.frameRate) { Text("24").tag(24); Text("30").tag(30) }
            if project.mode == .photoBased {
                let bytes = AVFoundationVideoRenderer.estimatedBytes(width: size.width, height: size.height, fps: project.frameRate, seconds: project.mode == .photoBased ? totalSeconds : project.durationSeconds, withAudio: withAudio)
                Text(t("\(size.width) × \(size.height), about \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))", "\(size.width) × \(size.height), около \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))", "\(size.width) × \(size.height), taxminan \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")).font(.footnote).foregroundStyle(.secondary)
                if let freeBytes, freeBytes < bytes * 2 { Text(Msg.notEnoughStorage()).font(.footnote).foregroundStyle(Nexio.danger) }
                if let small = photos.first(where: { max($0.width ?? 0, $0.height ?? 0) > 0 && max($0.width ?? 0, $0.height ?? 0) < max(size.width, size.height) / 2 }) {
                    Text(t("“\(small.displayName)” is small for this resolution and will look soft.", "«\(small.displayName)» мало для этого разрешения и будет выглядеть мягким.", "«\(small.displayName)» bu ruxsat uchun kichik va xira ko'rinadi.")).font(.footnote).foregroundStyle(Nexio.warning)
                }
            } else { Text(costEstimate()).font(.footnote).foregroundStyle(.secondary) }
            if project.mode == .photoBased {
                Button { ask { Task { await generate() } } } label: { Label(t("Render the video", "Собрать видео", "Videoni yig'ish"), systemImage: "play.rectangle") }
                    .buttonStyle(.nexioProminent).disabled(working || project.status != .approved || photos.isEmpty)
                if project.status != .approved && !working { Text(t("Approve the concept first.", "Сначала одобрите концепцию.", "Avval konsepsiyani tasdiqlang.")).font(.footnote).foregroundStyle(.secondary) }
            }
        } header: { Text(t("Export", "Экспорт", "Eksport")) } footer: {
            Text(project.mode == .fullAi
                 ? t("Realistic motion needs an external AI video service. This phone only assembles the result.", "Реалистичное движение требует внешнего сервиса ИИ-видео. Телефон только принимает результат.", "Real harakat tashqi AI video xizmatini talab qiladi. Telefon faqat natijani qabul qiladi.")
                 : t("Local editing assembles your photos. It does not create motion that is not in them.", "Локальная сборка соединяет ваши фото. Она не создаёт движения, которого в них нет.", "Lokal tahrir rasmlaringizni birlashtiradi. Ularda yo'q harakatni yaratmaydi."))
        }
    }

    @ViewBuilder private func resultSection(_ file: MediaFile) -> some View {
        Section(t("Result", "Результат", "Natija")) {
            LocalVideoPlayer(url: URL(fileURLWithPath: app.media.absolutePath(file))).frame(height: 240).clipShape(RoundedRectangle(cornerRadius: 10))
            if project.mode == .fullAi && (outputHasAudio == false || project.voiceoverMediaId == nil) {
                Label(t("This video has no voice.", "В этом видео нет голоса.", "Bu videoda ovoz yo'q."), systemImage: "speaker.slash").font(.subheadline).foregroundStyle(Nexio.warning)
                Button { Task { await addVoice() } } label: { Label(t("Add the voice", "Добавить голос", "Ovoz qo'shish"), systemImage: "speaker.wave.2.fill") }.buttonStyle(.nexioProminent).disabled(working)
            }
            Text("\(file.displayName) · \(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))").font(.footnote).foregroundStyle(.secondary)
            Text(t("Saved in the Media Library.", "Сохранено в Медиатеке.", "Media kutubxonasida saqlangan.")).font(.footnote).foregroundStyle(.secondary)
            ShareLink(item: URL(fileURLWithPath: app.media.absolutePath(file))) { Label(t("Share or open in another app (CapCut, Canva…)", "Поделиться или открыть в другом приложении (CapCut, Canva…)", "Ulashish yoki boshqa ilovada ochish (CapCut, Canva…)"), systemImage: "square.and.arrow.up") }
            Button { Task { await makeReelDraft(file) } } label: { Label(t("Create an Instagram Reel draft", "Создать черновик Reels для Instagram", "Instagram Reels qoralamasini yaratish"), systemImage: "camera") }
            Text(t("Adds a draft to the Content Calendar. Nothing is published: you review, approve and schedule it there.", "Добавляет черновик в Календарь контента. Ничего не публикуется: вы проверяете, одобряете и планируете его там.", "Kontent kalendariga qoralama qo'shadi. Hech narsa e'lon qilinmaydi: uni o'sha yerda ko'rib chiqasiz, tasdiqlaysiz va rejalashtirasiz.")).font(.footnote).foregroundStyle(.secondary)
            Button { confirmPublishNow = true } label: { Label(t("Post to Instagram now", "Опубликовать в Instagram сейчас", "Hozir Instagram'ga e'lon qilish"), systemImage: "paperplane") }.disabled(working)
            Button { Task { await saveToPhotos(file) } } label: { Label(t("Save to Photos", "Сохранить в Фото", "Rasmlarga saqlash"), systemImage: "square.and.arrow.down") }
        }
    }

    // MARK: Cost

    /// An estimate from the price the owner typed for a video model: price per second times length. A bill can differ.
    private func costEstimate(seconds: Int? = nil) -> String {
        let seconds = seconds ?? project.durationSeconds
        guard let m = videoModels.first(where: { $0.pricePerVideoSecond != nil }), let price = m.pricePerVideoSecond else {
            return t("No price is set for a video model, so the cost cannot be estimated.", "Для модели видео не задана цена, поэтому стоимость оценить нельзя.", "Video modeli uchun narx belgilanmagan, shuning uchun narxni baholab bo'lmaydi.")
        }
        let total = price * Double(seconds)
        return t("Estimated about \(app.displayCurrency.format(total)) (your price for \(m.displayName) × \(seconds) s). Not a bill; the provider's charge can differ.",
                 "Оценка около \(app.displayCurrency.format(total)) (ваша цена для \(m.displayName) × \(seconds) с). Это не счёт; сумма провайдера может отличаться.",
                 "Taxminiy \(app.displayCurrency.format(total)) (\(m.displayName) uchun narxingiz × \(seconds) s). Bu hisob-kitob emas; provayder summasi farq qilishi mumkin.")
    }

    // MARK: Actions

    /// Every step that calls a provider asks first, unless the owner turned the question off.
    private func ask(seconds: Int? = nil, _ action: @escaping () -> Void) {
        Task {
            if var text = await PaidRun.notice(app) {
                if project.mode == .fullAi { text += "\n" + costEstimate(seconds: seconds) }
                notice = text; pendingAction = action
            } else { action() }
        }
    }

    private func run(_ step: @escaping () async throws -> Void) async {
        working = true; message = nil; progress = 0
        // The phone must not lock while a video is being made: a locked screen suspends the app and the work stops.
        UIApplication.shared.isIdleTimerDisabled = true
        defer { working = false; UIApplication.shared.isIdleTimerDisabled = false }
        do { try await step(); message = t("Done.", "Готово.", "Tayyor.") ; isError = false }
        catch is CancellationError { message = Msg.videoStoppedBySystem(); isError = true }
        catch { message = ErrorHints.explained((error as? AiException)?.message ?? error.localizedDescription); isError = true }
    }

    /// Measures the owner's own tracks on this phone, then asks the Video agent to pick one from the numbers.
    private func suggestMusic() async {
        adviceBusy = true; message = nil; musicAdvice = nil
        defer { adviceBusy = false }
        do {
            let candidates = await musicCandidates()
            guard !candidates.isEmpty else { message = t("No readable music in the Media Library. Add a track you have the rights to from Files.", "В Медиатеке нет читаемой музыки. Добавьте трек, на который у вас есть права, из Файлов.", "Media kutubxonasida o'qiladigan musiqa yo'q. Huquqingiz bor trekni Fayllardan qo'shing."); isError = true; return }
            let brief = [project.objective, project.script, project.visualDirection, project.captionText].filter { !$0.isEmpty }.joined(separator: "\n")
            let seconds = project.mode == .photoBased ? totalSeconds : project.durationSeconds
            let answer = try await app.gateway.complete(role: .video, system: MusicAdvisor.system, messages: [.user(MusicAdvisor.prompt(brief: brief.isEmpty ? project.title : brief, videoSeconds: seconds, candidates: candidates))])
            guard let choice = MusicAdvisor.parse(answer.text, allowed: Set(candidates.map(\.id))), let c = candidates.first(where: { $0.id == choice.id }) else {
                message = t("The AI did not name one of your tracks. Nothing was changed.", "ИИ не назвал ни один из ваших треков. Ничего не изменено.", "AI treklaringizdan birini nomlamadi. Hech narsa o'zgartirilmadi."); isError = true; return
            }
            musicAdvice = (c.name, c.id, choice.reason)
        } catch is CancellationError {
        } catch { message = (error as? AiException)?.message ?? error.localizedDescription; isError = true }
    }

    // MARK: AI director (Claude edits through tools)

    @ViewBuilder private var directorSection: some View {
        Section {
            Text(t("Tell the AI what you want changed. It edits the shot list, text, voiceover text and music by calling editing tools, and shows exactly what it did. It cannot generate clips or spend money by itself: it only asks, and you decide. You can undo everything it changed.", "Скажите ИИ, что изменить. Он правит список кадров, текст, текст озвучки и музыку через инструменты монтажа и показывает, что именно сделал. Сам он не создаёт клипы и не тратит деньги: он только просит, а решаете вы. Все его изменения можно отменить.", "AI'ga nimani o'zgartirishni ayting. U kadrlar ro'yxati, matn, ovozli izoh matni va musiqani montaj vositalari orqali tahrirlaydi va aynan nima qilganini ko'rsatadi. U o'zi klip yaratmaydi va pul sarflamaydi: faqat so'raydi, qaror sizniki. U o'zgartirgan hamma narsani bekor qilish mumkin.")).font(.footnote).foregroundStyle(.secondary)
            FormField(label: t("What should the AI change?", "Что должен изменить ИИ?", "AI nimani o'zgartirsin?")) { TextField("", text: $directorText, axis: .vertical).lineLimit(2...5).nexioField() }
            Button { ask { Task { await runDirector() } } } label: { Label(t("Edit with AI", "Править с ИИ", "AI bilan tahrirlash"), systemImage: "wand.and.stars") }
                .disabled(working || directorBusy || directorText.trimmingCharacters(in: .whitespaces).isEmpty)
            if directorBusy { ProgressView() }
            if let r = directorResult {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("What the AI did", "Что сделал ИИ", "AI nima qildi")).font(.subheadline.weight(.semibold))
                    if r.actions.isEmpty { Text(t("No changes.", "Без изменений.", "O'zgarish yo'q.")).font(.footnote) }
                    ForEach(Array(r.actions.enumerated()), id: \.offset) { _, line in Label(line, systemImage: "checkmark.circle").font(.footnote) }
                    if !r.summary.isEmpty { Text(r.summary).font(.footnote).foregroundStyle(.secondary) }
                    if let m = directorModel, !m.isEmpty { Text(t("Done by: \(m)", "Выполнено: \(m)", "Bajargan: \(m)")).font(.caption).foregroundStyle(.secondary) }
                    if r.stoppedEarly { Text(t("It was stopped after reaching its limit of steps.", "Остановлен: достигнут предел шагов.", "Qadamlar chegarasiga yetgani uchun to'xtatildi.")).font(.footnote).foregroundStyle(Nexio.warning) }
                }
                ForEach(Array(r.proposals.enumerated()), id: \.offset) { _, proposal in
                    switch proposal {
                    case .generateClips(let numbers):
                        let picked = numbers.compactMap { $0 - 1 < scenes.count ? scenes[$0 - 1] : nil }
                        Button { ask(seconds: picked.reduce(0) { $0 + $1.seconds }) { generateScenes(picked.map(\.id)) } } label: {
                            Label(t("Generate clips for shots \(numbers.map(String.init).joined(separator: ", "))", "Создать клипы для кадров \(numbers.map(String.init).joined(separator: ", "))", "\(numbers.map(String.init).joined(separator: ", "))-kadrlar uchun klip yaratish"), systemImage: "film.stack")
                        }.disabled(working || picked.isEmpty)
                    case .assemble:
                        Text(t("The AI suggests joining the clips when they are ready (use “Join the clips” above).", "ИИ предлагает собрать клипы, когда они будут готовы (кнопка «Собрать клипы» выше).", "AI klipllar tayyor bo'lgach ularni birlashtirishni taklif qiladi (yuqoridagi «Klipllarni birlashtirish» tugmasi).")).font(.footnote)
                    }
                }
                if directorUndo != nil {
                    Button(t("Undo the AI's changes", "Отменить изменения ИИ", "AI o'zgartirishlarini bekor qilish"), role: .destructive) { undoDirector() }
                }
            }
        } header: { Text(t("AI director", "ИИ-режиссёр", "AI rejissyor")) } footer: {
            Text(t("Works with the AI you set for the Video agent. It cannot hear music or watch video: it works from your text, measured track numbers and file names.", "Работает с ИИ, выбранным для агента Video. Он не слышит музыку и не смотрит видео: работает по вашему тексту, измеренным числам треков и названиям файлов.", "Video agenti uchun tanlangan AI bilan ishlaydi. U musiqani eshitmaydi va videoni ko'rmaydi: matningiz, o'lchangan trek raqamlari va fayl nomlari bo'yicha ishlaydi."))
        }
    }

    /// Shows which provider and model each kind of work really goes to, taken from the same choice the calls make.
    @ViewBuilder private var modelsSection: some View {
        Section {
            ForEach(Array(routes.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0).font(.subheadline)
                    Spacer()
                    Text(row.1 ?? t("not set up", "не настроено", "sozlanmagan")).font(.footnote).foregroundStyle(row.1 == nil ? Nexio.warning : .secondary).multilineTextAlignment(.trailing)
                }
            }
        } header: { Text(t("Which models do the work", "Какие модели выполняют работу", "Ishni qaysi modellar bajaradi")) } footer: {
            Text(t("Text jobs (script, scenes, AI director) use the model you set for the Video agent. Claude cannot generate video, so clips go to the first selected model that can. The voice comes from a speech model.", "Текстовые задачи (сценарий, сцены, ИИ-режиссёр) идут на модель, выбранную для агента Video. Claude не создаёт видео, поэтому клипы получает первая выбранная модель, которая умеет. Голос даёт модель речи.", "Matn vazifalari (ssenariy, sahnalar, AI rejissyor) Video agenti uchun tanlangan modelga ketadi. Claude video yarata olmaydi, shuning uchun klipllarni buni uddalaydigan birinchi tanlangan model oladi. Ovozni nutq modeli beradi."))
        }
    }

    private func refreshRoutes() async {
        let g = app.gateway
        routes = [(t("Script, scenes, AI director", "Сценарий, сцены, ИИ-режиссёр", "Ssenariy, sahnalar, AI rejissyor"), await g.route(role: .video, capability: .text)),
                  (t("Video clips", "Видеоклипы", "Video klipllar"), await g.route(role: .video, capability: .video)),
                  (t("Voice (typed text)", "Голос (набранный текст)", "Ovoz (yozilgan matn)"), await g.route(role: .video, capability: .speech))]
    }

    private func editingState() -> EditingState {
        EditingState(scenes: scenes, overlays: overlays, caption: project.captionText, voiceoverText: project.voiceoverText,
                     musicTrackId: music?.id, musicVolume: musicVolume, voiceVolume: voiceVolume)
    }

    private func applyEditing(_ state: EditingState) async {
        scenes = state.scenes; overlays = state.overlays
        project.captionText = state.caption; project.voiceoverText = state.voiceoverText
        musicVolume = state.musicVolume; voiceVolume = state.voiceVolume
        if let id = state.musicTrackId { music = try? await app.media.byId(id); project.musicMediaId = music?.id } else { music = nil; project.musicMediaId = nil }
    }

    private func undoDirector() {
        guard let old = directorUndo else { return }
        Task { await applyEditing(old); directorUndo = nil; directorResult = nil }
    }

    private func musicCandidates() async -> [MusicCandidate] {
        var library: [MediaFile] = []
        for await all in app.media.observeAll() { library = all.filter { $0.kind == .audio && $0.source == .uploaded && !VoiceNaming.isVoice($0) }; break }
        var candidates: [MusicCandidate] = []
        for file in library.prefix(12) {
            if let f = try? await AudioDecoder.features(of: URL(fileURLWithPath: app.media.absolutePath(file))) { candidates.append(MusicCandidate(id: file.id, name: file.displayName, features: f)) }
        }
        return candidates
    }

    private func runDirector() async {
        directorBusy = true; message = nil
        defer { directorBusy = false }
        let before = editingState()
        do {
            let brief = [project.objective, project.script, project.storyboard, project.visualDirection].filter { !$0.isEmpty }.joined(separator: "\n")
            let context = DirectorContext(brief: brief.isEmpty ? project.title : brief, totalSeconds: project.mode == .photoBased ? totalSeconds : max(SceneStudio.totalSeconds(scenes), project.durationSeconds),
                                          aspect: "\(project.aspectWidth):\(project.aspectHeight)", allowScenes: project.mode == .fullAi, tracks: await musicCandidates())
            let result = try await EditingDirector(gateway: app.gateway).run(instruction: directorText, state: before, context: context)
            await applyEditing(result.state)
            directorResult = result
            directorModel = result.modelLabel
            directorUndo = result.actions.isEmpty ? nil : before
        } catch is CancellationError {
        } catch { message = (error as? AiException)?.message ?? error.localizedDescription; isError = true }
    }

    private func generate() async {
        await saveNow()
        freeBytes = nil
        let pipeline = app.videoPipeline, id = projectId
        work = Task { await run { try await pipeline.generate(id, onProgress: { p in Task { @MainActor in progress = p } }) } }
        await work?.value
        work = nil
        await refreshOutput()
    }

    /// A draft only: the post still has to be reviewed and approved before anything reaches Instagram.
    private func makeReelDraft(_ file: MediaFile) async {
        let now = NexioClock.system.now()
        var post = ContentItem(title: project.title.isEmpty ? t("Video", "Видео", "Video") : project.title, createdAt: now, updatedAt: now)
        post.type = .reel; post.status = .draft; post.mediaId = file.id; post.agentRole = .video
        post.caption = project.captionText.isEmpty ? project.voiceoverText : project.captionText
        post.description = project.objective
        do { _ = try await app.content.save(post); message = t("Draft created in the Content Calendar.", "Черновик создан в Календаре контента.", "Qoralama Kontent kalendarida yaratildi."); isError = false }
        catch { message = error.localizedDescription; isError = true }
    }

    private func publishNow(_ file: MediaFile) async {
        working = true; message = nil; defer { working = false }
        do {
            await saveNow()
            let post = try await app.autopilot.publishReel(project: project, file: file)
            switch post.state {
            case .published: message = t("Posted to Instagram.", "Опубликовано в Instagram.", "Instagram'ga e'lon qilindi."); isError = false
            case .failed: message = ErrorHints.explained(post.lastError ?? ""); isError = true
            default: message = t("Instagram is still processing it. Check the Instagram screen in a few minutes.", "Instagram ещё обрабатывает видео. Проверьте экран Instagram через несколько минут.", "Instagram hali qayta ishlayapti. Bir necha daqiqadan keyin Instagram ekranini tekshiring."); isError = false
            }
        } catch { message = ErrorHints.explained((error as? InstagramException)?.message ?? (error as? AiException)?.message ?? error.localizedDescription); isError = true }
    }

    private func saveToPhotos(_ file: MediaFile) async {
        let url = URL(fileURLWithPath: app.media.absolutePath(file))
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized || PHPhotoLibrary.authorizationStatus(for: .addOnly) == .limited else {
            message = t("Photos access was not allowed. You can allow adding in iOS Settings.", "Доступ к Фото не разрешён. Разрешить добавление можно в настройках iOS.", "Rasmlarga kirish ruxsat etilmadi. Qo'shishga iOS sozlamalarida ruxsat berish mumkin."); isError = true; return
        }
        do { try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }; message = t("Saved to Photos.", "Сохранено в Фото.", "Rasmlarga saqlandi."); isError = false }
        catch { message = error.localizedDescription; isError = true }
    }

    // MARK: Loading and saving

    private func load() async {
        guard !loaded else { return }
        if let p = try? await app.video.byId(projectId) { project = p }
        photos = (try? await app.video.photos(projectId)) ?? []
        await refreshOutput()
        if let id = project.musicMediaId { music = try? await app.media.byId(id) }
        if let id = project.voiceoverMediaId { voiceover = try? await app.media.byId(id) }
        scenes = (try? await app.videoPipeline.scenes(projectId)) ?? []; scenesLoaded = true
        hasClonedVoice = !(((try? await app.settings.get(SettingKeys.clonedVoiceId)) ?? "").isEmpty)
        useClonedVoice = ((try? await app.settings.get(SettingKeys.videoUseClonedVoice(projectId))) ?? "1") != "0"
        // Free voice by default, unless this owner has a cloned voice of their own.
        let freeChoice = try? await app.settings.get(SettingKeys.videoUseFreeVoice(projectId))
        useFreeVoice = freeChoice.map { $0 == "1" } ?? !hasClonedVoice
        voiceVolume = Double((try? await app.settings.get(SettingKeys.videoVoiceVolume(projectId))) ?? "") ?? 1
        musicVolume = Double((try? await app.settings.get(SettingKeys.videoMusicVolume(projectId))) ?? "") ?? 0.25
        slideTimes = VideoTimeline.decodeTimes(try? await app.settings.get(SettingKeys.videoSlideSeconds(projectId)))
        overlays = VideoTimeline.decodeOverlays(try? await app.settings.get(SettingKeys.videoOverlays(projectId)))
        freeBytes = (try? URL(fileURLWithPath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        loaded = true
    }

    private func refreshOutput() async {
        if let p = try? await app.video.byId(projectId) { apply(p) }
        if let id = project.outputMediaId { output = try? await app.media.byId(id) } else { output = nil }
        if let output {
            let asset = AVURLAsset(url: URL(fileURLWithPath: app.media.absolutePath(output)))
            outputHasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
        } else { outputHasAudio = nil }
    }

    /// Lays the voice over a finished video that has none; the text is written by the AI when there is none.
    private func addVoice() async {
        await saveNow()
        work = Task { await run { try await app.videoPipeline.addVoice(projectId, onProgress: { p in Task { @MainActor in progress = p } }) } }
        await work?.value; work = nil
        await reloadTexts(); await refreshOutput()
    }

    /// Takes the fields the pipeline owns from the database; what the owner is typing is not overwritten.
    private func apply(_ p: VideoProject) {
        guard loaded else { return }
        project.status = p.status; project.errorMessage = p.errorMessage; project.qualityNotes = p.qualityNotes
        // The pipeline writes the voiceover and caption while it works; take them in so a later save of this screen cannot erase them.
        if working { project.voiceoverText = p.voiceoverText; project.captionText = p.captionText }
        project.providerJobId = p.providerJobId; project.outputMediaId = p.outputMediaId; project.voiceoverMediaId = p.voiceoverMediaId
        if p.script != project.script, p.status == .conceptReady { project.script = p.script }
        if p.storyboard != project.storyboard, p.status == .conceptReady { project.storyboard = p.storyboard }
        if p.captionText != project.captionText, p.status == .conceptReady { project.captionText = p.captionText }
        if p.voiceoverText != project.voiceoverText, p.status == .conceptReady { project.voiceoverText = p.voiceoverText }
        if p.visualDirection != project.visualDirection, p.status == .conceptReady { project.visualDirection = p.visualDirection }
        if let id = p.outputMediaId, output?.id != id { Task { output = try? await app.media.byId(id) } }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            await saveNow()
            saveTask = nil
        }
    }

    private func saveNow() async {
        // While the pipeline works, it owns the voiceover and caption: never write this screen's older copy over them.
        if working, let db = try? await app.video.byId(projectId) { project.voiceoverText = db.voiceoverText; project.captionText = db.captionText }
        project.updatedAt = NexioClock.system.now()
        _ = try? await app.video.save(project)
    }
}

struct VideoPhotoPicker: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @State var selected: [MediaFile]
    let onDone: ([MediaFile]) -> Void
    @State private var files: [MediaFile] = []

    var body: some View {
        ScrollView {
            if files.isEmpty { Text(t("No photos or videos in the Media Library yet. Add some there first.", "В Медиатеке пока нет фото и видео. Сначала добавьте их.", "Media kutubxonasida hali rasm va video yo'q. Avval ularni qo'shing.")).foregroundStyle(.secondary).padding(24) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(files) { f in
                    Button { toggle(f) } label: {
                        MediaThumbnail(file: f).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .topTrailing) { if let i = selected.firstIndex(where: { $0.id == f.id }) { Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white).padding(6).background(Nexio.primaryFill, in: Circle()).padding(4) } }
                            .overlay(alignment: .bottomLeading) {
                                if f.kind == .video {
                                    Label(f.durationMs.map { ($0 / 1000).formatted() + " s" } ?? "", systemImage: "play.fill").font(.caption2.bold()).foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.55), in: Capsule()).padding(4)
                                }
                            }
                    }.buttonStyle(.plain).accessibilityLabel(f.kind == .video ? t("Video, \(f.displayName)", "Видео, \(f.displayName)", "Video, \(f.displayName)") : f.displayName)
                }
            }.padding(16)
        }
        .navigationTitle(t("Choose photos and videos", "Выбор фото и видео", "Rasm va videolarni tanlash"))
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("Done", "Готово", "Tayyor")) { onDone(selected); dismiss() } } }
        .task { for await all in app.media.observeAll() { files = all.filter { ($0.kind == .image || $0.kind == .video) && !$0.isSceneClip } } }
    }

    private func toggle(_ f: MediaFile) {
        if let i = selected.firstIndex(where: { $0.id == f.id }) { selected.remove(at: i) } else { selected.append(f) }
    }
}

struct MusicPicker: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Binding var selected: MediaFile?
    var onlyVoice = false
    let onPick: (MediaFile?) -> Void
    @State private var files: [MediaFile] = []

    var body: some View {
        List {
            if files.isEmpty { Text(t("No audio files in the Media Library. Add a track you have the rights to from Files, or record your voice.", "В Медиатеке нет аудиофайлов. Добавьте трек, на который у вас есть права, из Файлов или запишите свой голос.", "Media kutubxonasida audio fayl yo'q. Huquqingiz bor trekni Fayllardan qo'shing yoki ovozingizni yozing.")).foregroundStyle(.secondary) }
            ForEach(files) { f in Button { selected = f; onPick(f); dismiss() } label: { HStack { Image(systemName: VoiceNaming.isVoice(f) ? "mic" : "music.note").accessibilityHidden(true); Text(f.displayName); Spacer(); if selected?.id == f.id { Image(systemName: "checkmark") } } } }
        }
        .navigationTitle(t("Music", "Музыка", "Musiqa"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
        .task { for await all in app.media.observeAll() { files = all.filter { $0.kind == .audio && $0.source == .uploaded && (onlyVoice ? VoiceNaming.isVoice($0) : !VoiceNaming.isVoice($0)) } } }
    }
}

/// Voice recordings are told apart from music by their name, so the music list and the suggestion never offer them.
enum VoiceNaming {
    static let prefix = "Voice – "
    static func isVoice(_ f: MediaFile) -> Bool { f.displayName.hasPrefix(prefix) }
}

struct VoiceRecorderSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = VoiceRecorder()
    let title: String
    let onSaved: (MediaFile) -> Void
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NexioForm {
            Section {
                Text(t("Your recording is used as the voiceover exactly as you record it. Speak in a quiet place, close to the phone.", "Ваша запись используется как озвучка в том виде, в каком вы её записали. Говорите в тихом месте, близко к телефону.", "Yozuvingiz ovozli izoh sifatida aynan yozganingizcha ishlatiladi. Tinch joyda, telefonga yaqin gapiring.")).font(.footnote)
            }
            Section {
                VStack(spacing: 12) {
                    Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond))).font(.system(.largeTitle, design: .monospaced))
                    ProgressView(value: Double(recorder.level)).tint(Nexio.accent).accessibilityHidden(true)
                    controls
                }.frame(maxWidth: .infinity)
                switch recorder.state {
                case .denied: Text(t("Microphone access was not allowed. You can allow it in iOS Settings.", "Доступ к микрофону не разрешён. Разрешить его можно в настройках iOS.", "Mikrofonga ruxsat berilmadi. Ruxsatni iOS sozlamalarida berish mumkin.")).font(.footnote).foregroundStyle(Nexio.danger)
                case .failed(let m): Text(m.isEmpty ? t("Recording could not start.", "Не удалось начать запись.", "Yozishni boshlab bo'lmadi.") : m).font(.footnote).foregroundStyle(Nexio.danger)
                default: EmptyView()
                }
                if let error { Text(error).font(.footnote).foregroundStyle(Nexio.danger) }
            }
        }
        .navigationTitle(t("Your voice", "Ваш голос", "Sizning ovozingiz")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { recorder.discard(); dismiss() } } }
        .interactiveDismissDisabled(isRecording)
    }

    private var isRecording: Bool { if case .recording = recorder.state { true } else { false } }

    @ViewBuilder private var controls: some View {
        switch recorder.state {
        case .idle, .denied, .failed:
            Button { Task { await recorder.start() } } label: { Label(t("Record", "Записать", "Yozish"), systemImage: "mic.fill") }.buttonStyle(.nexioProminent)
        case .recording:
            Button { recorder.stop() } label: { Label(t("Stop", "Стоп", "To'xtatish"), systemImage: "stop.fill") }.buttonStyle(.nexioProminent)
        case .recorded, .playing:
            AdaptiveStack {
                Button { recorder.togglePlayback() } label: { if case .playing = recorder.state { Label(t("Stop", "Стоп", "To'xtatish"), systemImage: "stop") } else { Label(t("Listen", "Прослушать", "Eshitish"), systemImage: "play.fill") } }.buttonStyle(.bordered)
                Button(t("Record again", "Записать заново", "Qayta yozish")) { recorder.discard() }.buttonStyle(.bordered)
                Button { Task { await save() } } label: { Label(t("Use this recording", "Использовать запись", "Yozuvni ishlatish"), systemImage: "checkmark") }.buttonStyle(.nexioProminent).disabled(saving)
            }
        }
    }

    private func save() async {
        guard let url = recorder.fileURL else { return }
        saving = true; defer { saving = false }
        do {
            let name = VoiceNaming.prefix + (title.isEmpty ? Date.now.formatted(date: .abbreviated, time: .shortened) : title) + ".m4a"
            let file = try await app.media.registerFile(path: url.path, kind: .audio, mimeType: "audio/mp4", name: name, source: .uploaded)
            onSaved(file); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Plays a local video. The player is made once per file: building it inside `body` would start a new AVPlayer (and a new
/// decoder) on every redraw, and this screen redraws often while a job runs.
struct LocalVideoPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onDisappear { player?.pause() }
            .onChange(of: url) { _, new in player?.pause(); player = AVPlayer(url: new) }
    }
}

struct ClipPreview: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let file: MediaFile
    var body: some View {
        LocalVideoPlayer(url: URL(fileURLWithPath: app.media.absolutePath(file)))
            .navigationTitle(file.displayName).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
    }
}


/// The screenwriter's quick test: a few multiple-choice questions when the idea is too thin. Every question may be skipped or answered in the owner's own words.
struct ClarifySheet: View {
    @Environment(\.dismiss) private var dismiss
    let questions: [SceneStudio.Question]
    let onDone: (String) -> Void
    @State private var picked: [UUID: String] = [:]
    @State private var typed: [UUID: String] = [:]

    var body: some View {
        NexioForm {
            Section {
                Text(t("Your idea is a bit short. Answer a few quick questions so the video turns out the way you want. You can skip any of them.", "Идея немного короткая. Ответьте на несколько быстрых вопросов, чтобы видео получилось таким, как вы хотите. Любой вопрос можно пропустить.", "G'oyangiz biroz qisqa. Video siz xohlagandek chiqishi uchun bir nechta tezkor savolga javob bering. Istalganini o'tkazib yuborish mumkin.")).font(.footnote)
            }
            ForEach(questions) { q in
                Section(q.text) {
                    ForEach(q.options, id: \.self) { option in
                        Button { picked[q.id] = option; typed[q.id] = "" } label: {
                            HStack { Text(option).foregroundStyle(.primary); Spacer(); if picked[q.id] == option { Image(systemName: "checkmark").foregroundStyle(Nexio.primary) } }
                        }
                    }
                    TextField(t("Or write your own answer", "Или напишите свой ответ", "Yoki o'z javobingizni yozing"), text: Binding(get: { typed[q.id] ?? "" }, set: { typed[q.id] = $0; if !$0.isEmpty { picked[q.id] = nil } }))
                }
            }
            Section {
                Button { done() } label: { Label(t("Continue and make the video", "Продолжить и создать видео", "Davom etish va video yaratish"), systemImage: "play.rectangle.fill") }.buttonStyle(.nexioProminent)
            }
        }
        .navigationTitle(t("A few questions", "Несколько вопросов", "Bir nechta savol")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { dismiss() } } }
    }

    private func done() {
        let lines: [String] = questions.compactMap { q in
            let own = (typed[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let answer = own.isEmpty ? picked[q.id] : own else { return nil }
            return "\(q.text) \(answer)"
        }
        dismiss()
        onDone(lines.joined(separator: "\n"))
    }
}

/// Everything sent to Kling for one video: product ID, reference files, the prompt of every shot, the Kling settings and Claude's check.
struct RenderLogView: View {
    @EnvironmentObject private var app: AppContainer
    let projectId: Int64
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? t("Nothing has been sent to Kling for this video yet.", "Для этого видео в Kling ещё ничего не отправлялось.", "Bu video uchun Kling'ga hali hech narsa yuborilmagan.") : text)
                .font(.system(.footnote, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(t("Render log", "Журнал рендера", "Render jurnali")).navigationBarTitleDisplayMode(.inline)
        .toolbar { if !text.isEmpty { ShareLink(item: text) } }
        .task {
            let log = await app.videoPipeline.renderLog(projectId)
            text = log.entries.isEmpty && log.shotList == nil ? "" : log.pretty()
        }
    }
}


/// The sample ads to choose the look of the video from, before it is made. The picture of each is a strip of frames of the sample.
struct VideoStylePicker: View {
    @Binding var selection: VideoStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("Choose the look of the video", "Выберите стиль видео", "Video uslubini tanlang")).font(.subheadline.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(VideoStyle.allCases) { style in card(style) }
                }.padding(.vertical, 2)
            }
            Text(selection.summary).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func card(_ style: VideoStyle) -> some View {
        let chosen = style == selection
        return Button { selection = style } label: {
            VStack(alignment: .leading, spacing: 6) {
                sample(style)
                    .frame(width: 230, height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 4) {
                    if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Nexio.accent) }
                    Text(style.title).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                }.frame(width: 230, alignment: .leading)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 12).strokeBorder(chosen ? Nexio.accent : Color.secondary.opacity(0.25), lineWidth: chosen ? 2 : 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func sample(_ style: VideoStyle) -> some View {
        if let url = Bundle.module.url(forResource: style.sampleImage, withExtension: "jpg"), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Color.secondary.opacity(0.2)
        }
    }
}
