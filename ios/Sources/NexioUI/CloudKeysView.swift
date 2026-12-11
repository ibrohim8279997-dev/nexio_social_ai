import SwiftUI
import NexioDomain

/// The owner's keys for paid video services that Claude may use in its container. They stay in the Keychain here and in an Anthropic vault there;
/// the container itself never sees them.
struct CloudKeysView: View {
    @EnvironmentObject private var app: AppContainer
    @State private var vizard = ""
    @State private var adobeId = ""
    @State private var adobeSecret = ""
    @State private var saved: [String: Bool] = [:]
    @State private var message: String?

    var body: some View {
        NexioForm {
            keySection(t("Vizard", "Vizard", "Vizard"), alias: CloudKeys.vizard, text: $vizard, placeholder: t("Vizard API key", "Ключ Vizard API", "Vizard API kaliti"),
                       footer: t("Cuts the best short clips out of a long video. API access needs a paid Vizard plan: Workspace Settings → API → Generate API Key.",
                                 "Вырезает лучшие короткие клипы из длинного видео. Доступ к API нужен платный тариф Vizard: Workspace Settings → API → Generate API Key.",
                                 "Uzun videodan eng yaxshi qisqa kliplarni kesadi. API uchun pullik Vizard tarifi kerak: Workspace Settings → API → Generate API Key."))
            Section {
                SecureField(t("Client ID", "Client ID", "Client ID"), text: $adobeId).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(t("Client secret", "Client secret", "Client secret"), text: $adobeSecret).textInputAutocapitalization(.never).autocorrectionDisabled()
                if saved[CloudKeys.adobeClientId] == true { Label(t("Saved", "Сохранено", "Saqlangan"), systemImage: "checkmark.circle").foregroundStyle(Nexio.success) }
                Button(t("Save", "Сохранить", "Saqlash")) { Task { await save(CloudKeys.adobeClientId, adobeId); await save(CloudKeys.adobeClientSecret, adobeSecret); adobeId = ""; adobeSecret = "" } }
                    .disabled(adobeId.isEmpty || adobeSecret.isEmpty)
                if saved[CloudKeys.adobeClientId] == true { Button(t("Remove", "Удалить", "O'chirish"), role: .destructive) { Task { await remove(CloudKeys.adobeClientId); await remove(CloudKeys.adobeClientSecret) } } }
            } header: { Text("Adobe Firefly Services") } footer: {
                Text(t("Generated short clips. Needs OAuth Server-to-Server credentials of an Adobe Developer Console project with Firefly Services access, which Adobe gives to business accounts.",
                       "Генерируемые короткие клипы. Нужны учётные данные OAuth Server-to-Server проекта Adobe Developer Console с доступом к Firefly Services, который Adobe даёт бизнес-аккаунтам.",
                       "Yaratiladigan qisqa kliplar. Firefly Services ruxsati bor Adobe Developer Console loyihasining OAuth Server-to-Server ma'lumotlari kerak; Adobe ularni biznes akkauntlarga beradi."))
            }
            Section {
                Text(t("video-use uses the key of your ElevenLabs voice provider to transcribe footage; add it under API providers.",
                       "video-use расшифровывает видео ключом вашего провайдера голоса ElevenLabs; добавьте его в разделе провайдеров API.",
                       "video-use videoni ElevenLabs ovoz provayderingiz kaliti bilan matnga o'giradi; uni API provayderlari bo'limida qo'shing.")).font(.footnote)
                Text(t("OpusClip is not available here yet: it only connects by signing in through a browser (OAuth), which a container cannot do. Vizard does the same job with a key.",
                       "OpusClip пока недоступен: он подключается только входом через браузер (OAuth), чего контейнер сделать не может. Vizard делает то же самое по ключу.",
                       "OpusClip hozircha yo'q: u faqat brauzer orqali kirish (OAuth) bilan ulanadi, konteyner buni qila olmaydi. Vizard xuddi shu ishni kalit bilan qiladi.")).font(.footnote).foregroundStyle(.secondary)
            } footer: {
                Text(t("Keys are kept in this phone's Keychain and in a vault of your Anthropic account. Claude's container only sees a placeholder, which becomes the key on requests to that service alone.",
                       "Ключи хранятся в Связке ключей телефона и в хранилище вашего аккаунта Anthropic. Контейнер Claude видит только заглушку, которая становится ключом лишь в запросах к этому сервису.",
                       "Kalitlar telefonning Keychain'ida va Anthropic akkauntingiz vault'ida saqlanadi. Claude konteyneri faqat o'rinbosarni ko'radi; u faqat o'sha xizmatga yuborilgan so'rovda kalitga aylanadi."))
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(Nexio.danger) } }
        }
        .navigationTitle(t("Video service keys", "Ключи видеосервисов", "Video xizmat kalitlari"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    @ViewBuilder private func keySection(_ title: String, alias: String, text: Binding<String>, placeholder: String, footer: String) -> some View {
        Section {
            SecureField(placeholder, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
            if saved[alias] == true { Label(t("Saved", "Сохранено", "Saqlangan"), systemImage: "checkmark.circle").foregroundStyle(Nexio.success) }
            Button(t("Save", "Сохранить", "Saqlash")) { Task { await save(alias, text.wrappedValue); text.wrappedValue = "" } }.disabled(text.wrappedValue.isEmpty)
            if saved[alias] == true { Button(t("Remove", "Удалить", "O'chirish"), role: .destructive) { Task { await remove(alias) } } }
        } header: { Text(title) } footer: { Text(footer) }
    }

    private func load() async {
        for alias in [CloudKeys.vizard, CloudKeys.adobeClientId] { saved[alias] = (try? await app.credentials.has(alias)) ?? false }
    }

    private func save(_ alias: String, _ value: String) async {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do { try await app.credentials.put(alias, clean); message = nil } catch { message = error.localizedDescription }
        await load()
    }

    private func remove(_ alias: String) async {
        try? await app.credentials.delete(alias)
        await load()
    }
}
