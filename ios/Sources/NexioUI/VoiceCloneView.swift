import SwiftUI
import NexioDomain

/// Builds a voice from the owner's own recording through ElevenLabs, so typed voiceover text can be read in that voice.
/// Only for the owner's own voice (or someone who has agreed): the owner has to say so before anything is uploaded.
struct VoiceCloneView: View {
    @EnvironmentObject private var app: AppContainer
    @State private var clonedId = ""
    @State private var clonedName = ""
    @State private var hasProvider = false
    @State private var sample: MediaFile?
    @State private var name = ""
    @State private var consent = false
    @State private var pickSample = false
    @State private var record = false
    @State private var confirmCreate = false
    @State private var confirmRemove = false
    @State private var busy = false
    @State private var message: String?
    @State private var isError = false

    private static let maxSampleBytes: Int64 = 10 << 20

    var body: some View {
        NexioForm {
            if !clonedId.isEmpty {
                Section(t("Your cloned voice", "Ваш клонированный голос", "Klon qilingan ovozingiz")) {
                    Label(clonedName.isEmpty ? t("My voice", "Мой голос", "Mening ovozim") : clonedName, systemImage: "waveform.circle.fill").foregroundStyle(Nexio.success)
                    Text(t("Voiceover text in Video Studio is read in this voice. You can turn it off per video.", "Текст озвучки в Video Studio читается этим голосом. Для каждого видео его можно отключить.", "Video Studio'dagi ovozli izoh matni shu ovozda o'qiladi. Har bir video uchun o'chirib qo'yish mumkin.")).font(.footnote).foregroundStyle(.secondary)
                    Button(t("Remove my voice clone", "Удалить клон моего голоса", "Ovoz klonimni o'chirish"), role: .destructive) { confirmRemove = true }.disabled(busy)
                }
            }
            if !hasProvider {
                Section { Text(t("Add an ElevenLabs provider and your key in API Manager first (choose “ElevenLabs (voice)”).", "Сначала добавьте провайдера ElevenLabs и ваш ключ в API Manager (выберите «ElevenLabs (voice)»).", "Avval API Manager'da ElevenLabs provayderini va kalitingizni qo'shing («ElevenLabs (voice)»ni tanlang).")).font(.footnote).foregroundStyle(Nexio.warning) }
            }
            Section(clonedId.isEmpty ? t("Create your voice clone", "Создать клон голоса", "Ovoz klonini yaratish") : t("Replace it with a new one", "Заменить новым", "Yangisiga almashtirish")) {
                Text(t("Record yourself speaking clearly in a quiet room, then create the clone from that recording. A longer, clean recording usually gives a better result.", "Запишите свою чёткую речь в тихой комнате и создайте клон по этой записи. Чем длиннее и чище запись, тем обычно лучше результат.", "Tinch xonada aniq gapirib yozing va klonni shu yozuvdan yarating. Yozuv uzunroq va toza bo'lsa, natija odatda yaxshiroq bo'ladi.")).font(.footnote)
                if let s = sample { Label(s.displayName, systemImage: "mic").lineLimit(2) }
                Button { record = true } label: { Label(t("Record a sample", "Записать образец", "Namuna yozish"), systemImage: "mic.circle") }
                Button { pickSample = true } label: { Label(t("Use a recording from the library", "Выбрать запись из медиатеки", "Kutubxonadagi yozuvni tanlash"), systemImage: "waveform") }
                FormField(label: t("Name for this voice", "Название голоса", "Ovoz nomi")) { TextField("", text: $name).nexioField() }
                Toggle(isOn: $consent) {
                    Text(t("This is my own voice, or the speaker has agreed to it being cloned.", "Это мой собственный голос, либо говорящий согласился на клонирование.", "Bu mening ovozim yoki gapiruvchi klon qilinishiga rozi."))
                }
                Button { confirmCreate = true } label: { busy ? AnyView(ProgressView()) : AnyView(Label(t("Create clone", "Создать клон", "Klon yaratish"), systemImage: "wand.and.stars")) }
                    .disabled(busy || !hasProvider || sample == nil || !consent || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) } }
            Section {
                Text(t("The recording is sent to ElevenLabs over HTTPS and is subject to their terms and your plan. The key stays in this phone's Keychain. Never clone someone else's voice without their permission, and do not present a cloned voice as a real person speaking when it is not.",
                       "Запись отправляется в ElevenLabs по HTTPS и подпадает под их условия и ваш тариф. Ключ хранится в Keychain этого телефона. Не клонируйте чужой голос без разрешения и не выдавайте клонированный голос за живую речь человека.",
                       "Yozuv ElevenLabs'ga HTTPS orqali yuboriladi va ularning shartlari hamda tarifingizga bo'ysunadi. Kalit shu telefon Keychain'ida qoladi. Birovning ovozini ruxsatsiz klon qilmang va klon ovozni haqiqiy odam gapirgandek ko'rsatmang.")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(t("Voice clone", "Клон голоса", "Ovoz klon")).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pickSample) { NavigationStack { MusicPicker(selected: $sample, onlyVoice: true) { _ in } } }
        .sheet(isPresented: $record) { NavigationStack { VoiceRecorderSheet(title: t("Voice sample", "Образец голоса", "Ovoz namunasi")) { sample = $0 } } }
        .confirmationDialog(t("Send this recording to ElevenLabs?", "Отправить запись в ElevenLabs?", "Yozuv ElevenLabs'ga yuborilsinmi?"), isPresented: $confirmCreate, titleVisibility: .visible) {
            Button(t("Create the clone", "Создать клон", "Klonni yaratish")) { Task { await create() } }
        } message: { Text(t("Your recording leaves this phone and goes to ElevenLabs, which may count against your plan.", "Ваша запись покинет телефон и уйдёт в ElevenLabs; это может учитываться в вашем тарифе.", "Yozuvingiz telefondan chiqib ElevenLabs'ga ketadi; bu tarifingizda hisoblanishi mumkin.")) }
        .confirmationDialog(t("Remove the voice clone?", "Удалить клон голоса?", "Ovoz klon o'chirilsinmi?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(t("Remove", "Удалить", "O'chirish"), role: .destructive) { Task { await remove() } }
        } message: { Text(t("It is deleted from your ElevenLabs account as well. Your recording stays in the Media Library.", "Он будет удалён и из вашего аккаунта ElevenLabs. Запись останется в Медиатеке.", "U ElevenLabs hisobingizdan ham o'chiriladi. Yozuv Media kutubxonasida qoladi.")) }
        .task { await load() }
        .task { for await list in app.providers.observeProviders() { hasProvider = list.contains { $0.type == .elevenlabs && $0.enabled } } }
    }

    private func load() async {
        clonedId = (try? await app.settings.get(SettingKeys.clonedVoiceId)) ?? ""
        clonedName = (try? await app.settings.get(SettingKeys.clonedVoiceName)) ?? ""
    }

    private func create() async {
        guard let sample else { return }
        busy = true; message = nil; defer { busy = false }
        do {
            let url = URL(fileURLWithPath: app.media.absolutePath(sample))
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            guard size > 0, size <= Self.maxSampleBytes else {
                message = t("The recording must be under 10 MB. Record a shorter sample.", "Запись должна быть меньше 10 МБ. Запишите образец короче.", "Yozuv 10 MB dan kichik bo'lishi kerak. Qisqaroq namuna yozing."); isError = true; return
            }
            let previous = clonedId
            let id = try await app.gateway.cloneVoice(name: name.trimmingCharacters(in: .whitespaces), sample: try Data(contentsOf: url), fileName: "sample.m4a", mimeType: sample.mimeType)
            try await app.settings.set(SettingKeys.clonedVoiceId, id)
            try await app.settings.set(SettingKeys.clonedVoiceName, name.trimmingCharacters(in: .whitespaces))
            // The voice it replaces is removed from the account, so old clones do not pile up there.
            if !previous.isEmpty, previous != id { try? await app.gateway.deleteClonedVoice(previous) }
            clonedId = id; clonedName = name.trimmingCharacters(in: .whitespaces); consent = false
            message = t("Your voice clone is ready.", "Клон голоса готов.", "Ovoz klon tayyor."); isError = false
        } catch { message = (error as? AiException)?.message ?? error.localizedDescription; isError = true }
    }

    private func remove() async {
        busy = true; message = nil; defer { busy = false }
        do {
            try await app.gateway.deleteClonedVoice(clonedId)
            try await app.settings.set(SettingKeys.clonedVoiceId, ""); try await app.settings.set(SettingKeys.clonedVoiceName, "")
            clonedId = ""; clonedName = ""
            message = t("The voice clone was removed.", "Клон голоса удалён.", "Ovoz klon o'chirildi."); isError = false
        } catch {
            // Not deleted remotely: keep the link so the owner can try again instead of losing track of it.
            message = (error as? AiException)?.message ?? error.localizedDescription; isError = true
        }
    }
}
