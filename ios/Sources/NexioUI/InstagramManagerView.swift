import SwiftUI
import AuthenticationServices
import NexioDomain

/// Connects the owner's professional Instagram account through Meta's official API and publishes approved posts.
/// Passwords are never asked for. Nothing is published without the owner pressing the publish button on a preview.
struct InstagramManagerView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.webAuthenticationSession) private var webSession

    @State private var account: InstagramAccount?
    @State private var posts: [InstagramPost] = []
    @State private var items: [ContentItem] = []
    @State private var appId = ""
    @State private var configId = ""
    @State private var redirect = ""
    @State private var secret = ""
    @State private var secretSaved = false
    @State private var token = ""
    @State private var pending: InstagramAuthRequest?
    @State private var pasted = ""
    @State private var message: String?
    @State private var isError = false
    @State private var busy = false
    @State private var confirmDisconnect = false
    @State private var publishing: ContentItem?
    @State private var hostingLoaded = false

    private var connector: InstagramConnector { InstagramConnector(api: app.instagramApi, repository: app.instagram, credentials: app.credentials, clock: .system) }
    private var ready: [ContentItem] { items.filter { [.approved, .scheduled, .publishing, .failed].contains($0.status) } }

    var body: some View {
        NexioForm {
            connectionSection
            if account == nil || account?.needsReconnect == true { signInSection }
            hostingSection
            readySection
            historySection
            Section { Text(t("Publishing uses Meta's official API and needs an Instagram Business or Creator account. Personal accounts are not supported. Instagram limits how many posts an account can publish through the API in 24 hours.",
                             "Публикация идёт через официальный API Meta и требует аккаунт Instagram Business или Creator. Личные аккаунты не поддерживаются. Instagram ограничивает число публикаций через API за 24 часа.",
                             "Nashr Meta'ning rasmiy API'si orqali o'tadi va Instagram Business yoki Creator akkaunt talab qiladi. Shaxsiy akkauntlar qo'llab-quvvatlanmaydi. Instagram 24 soatda API orqali e'lon qilinadigan postlar sonini cheklaydi.")).font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle(tr("shell_section_instagram")).navigationBarTitleDisplayMode(.inline)
        .task { for await a in app.instagram.observeAccount() { account = a } }
        .task { for await p in app.instagram.observePosts() { posts = p } }
        .task { for await i in app.content.observeAll() { items = i } }
        .task { await loadSettings(); _ = try? await connector.refreshIfNeeded() }
        .sheet(item: $publishing) { item in NavigationStack { PublishSheet(item: item, account: account) } }
        .confirmationDialog(tr("connect_ig_confirm_disconnect"), isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button(tr("connect_ig_disconnect"), role: .destructive) { Task { try? await connector.disconnect(); show(tr("connect_ig_disconnected"), error: false) } }
        } message: { Text(t("The saved access is deleted from this phone. Posts already on Instagram stay there.", "Сохранённый доступ будет удалён с этого телефона. Уже опубликованные посты останутся.", "Saqlangan ruxsat shu telefondan o'chiriladi. Instagram'dagi postlar qoladi.")) }
    }

    // MARK: Connection

    @ViewBuilder private var connectionSection: some View {
        Section(tr("connect_ig_account")) {
            if let account {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("@\(account.username)").font(.headline)
                        Text(account.accountType.isEmpty ? "—" : account.accountType).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Chip(text: account.needsReconnect ? tr("connect_ig_reconnect") : tr("connect_connected"), color: account.needsReconnect ? Nexio.warning : Nexio.success)
                }
                if let expires = account.tokenExpiresAt {
                    let date = Date(timeIntervalSince1970: Double(expires) / 1000)
                    Text(tr("connect_ig_access_until", date.formatted(date: .abbreviated, time: .omitted) as NSString)).font(.footnote).foregroundStyle(.secondary)
                } else { Text(t("Expiry is not known for a pasted token.", "Срок действия вставленного токена неизвестен.", "Qo'yilgan tokenning muddati noma'lum.")).font(.footnote).foregroundStyle(.secondary) }
                Button(tr("connect_ig_disconnect"), role: .destructive) { confirmDisconnect = true }
            } else {
                Text(t("Not connected.", "Не подключено.", "Ulanmagan.")).foregroundStyle(.secondary)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) }
        }
    }

    @ViewBuilder private var signInSection: some View {
        Section {
            field(tr("connect_ig_app_id"), text: $appId)
            field(t("Configuration ID (Facebook Login)", "ID конфигурации (вход через Facebook)", "Konfiguratsiya ID (Facebook orqali kirish)"), text: $configId,
                  hint: t("Only for Meta apps with the Unified login use case. Leave empty for Instagram Login.",
                          "Только для приложений Meta со сценарием «единый вход». Для Instagram Login оставьте пустым.",
                          "Faqat Meta'da «yagona kirish» holatidagi ilovalar uchun. Instagram Login uchun bo'sh qoldiring."))
            field(tr("connect_ig_redirect"), text: $redirect, hint: tr("connect_ig_redirect_hint"))
            SecureField(secretSaved ? tr("connect_ig_replace_secret") : tr("connect_ig_app_secret"), text: $secret).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(tr("connect_save")) { Task { await saveSetup() } }.disabled(appId.isEmpty && redirect.isEmpty && secret.isEmpty && configId.isEmpty)
            Button { Task { await signIn() } } label: { if busy { ProgressView() } else { Label(tr("connect_ig_sign_in"), systemImage: "person.badge.key") } }
                .disabled(busy || appId.isEmpty || redirect.isEmpty || !secretSaved)
            if pending != nil {
                field(tr("connect_ig_pasted_address"), text: $pasted, hint: tr("connect_ig_pasted_hint"))
                Button(tr("connect_ig_finish")) { Task { await finish(pasted) } }.disabled(pasted.isEmpty || busy)
            }
        } header: { Text(tr("connect_ig_sign_in")) } footer: {
            Text(t("You sign in on Instagram's own page. You need an app in Meta for Developers with Instagram Login. The app secret is kept in this phone's Keychain; Meta advises exchanging the code on a server, so for more than one owner this step should move to one.",
                   "Вы входите на странице самого Instagram. Нужно приложение в Meta for Developers с Instagram Login. Секрет приложения хранится в Keychain телефона; Meta советует обменивать код на сервере, поэтому для нескольких владельцев этот шаг нужно вынести на сервер.",
                   "Siz Instagram'ning o'z sahifasida kirasiz. Meta for Developers'da Instagram Login'li ilova kerak. Ilova siri telefon Keychain'ida saqlanadi; Meta kodni serverda almashtirishni maslahat beradi, shuning uchun bir nechta egasi uchun bu qadam serverga ko'chirilishi kerak."))
        }
        Section {
            SecureField(tr("connect_ig_access_token"), text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(tr("connect_ig_connect_token")) { Task { await connectToken() } }.disabled(token.isEmpty || busy)
        } header: { Text(tr("connect_ig_use_token")) } footer: { Text(tr("connect_ig_access_token_hint")) }
    }

    // MARK: Hosting

    @State private var hEndpoint = ""
    @State private var hRegion = ""
    @State private var hBucket = ""
    @State private var hAccess = ""
    @State private var hSecret = ""
    @State private var hSecretSaved = false
    @State private var hBase = ""

    @ViewBuilder private var hostingSection: some View {
        Section {
            field(tr("connect_ig_s3_endpoint"), text: $hEndpoint)
            field(tr("connect_ig_region"), text: $hRegion, hint: tr("connect_ig_region_hint"))
            field(tr("connect_ig_bucket"), text: $hBucket)
            field(tr("connect_ig_access_key_id"), text: $hAccess)
            SecureField(hSecretSaved ? tr("connect_ig_replace_secret") : tr("connect_ig_secret_key"), text: $hSecret).textInputAutocapitalization(.never).autocorrectionDisabled()
            field(tr("connect_ig_public_base"), text: $hBase, hint: tr("connect_ig_public_base_hint"))
            Button(tr("connect_save")) { Task { await saveHosting() } }
        } header: { Text(tr("connect_ig_hosting_title")) } footer: { Text(tr("connect_ig_hosting_body")) }
    }

    // MARK: Publishing

    @ViewBuilder private var readySection: some View {
        Section(t("Ready to publish", "Готово к публикации", "E'lon qilishga tayyor")) {
            if ready.isEmpty { Text(t("No approved posts. Approve a post in the calendar first.", "Нет одобренных постов. Сначала одобрите пост в календаре.", "Tasdiqlangan postlar yo'q. Avval kalendarda postni tasdiqlang.")).font(.footnote).foregroundStyle(.secondary) }
            ForEach(ready) { item in
                Button { publishing = item } label: {
                    AdaptiveStack {
                        VStack(alignment: .leading, spacing: 2) { Text(item.title); Text(item.type.label).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Chip(text: item.status.label, color: item.status.color)
                    }
                }.buttonStyle(.plain).accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var historySection: some View {
        Section(tr("connect_ig_history")) {
            if posts.isEmpty { Text(tr("connect_ig_nothing_published")).font(.footnote).foregroundStyle(.secondary) }
            ForEach(posts.prefix(40)) { post in
                VStack(alignment: .leading, spacing: 4) {
                    AdaptiveStack {
                        Text(items.first { $0.id == post.contentItemId }?.title ?? "#\(post.contentItemId)")
                        Spacer()
                        Chip(text: stateLabel(post.state), color: stateColor(post.state))
                    }
                    if let error = post.lastError, post.state != .published { Text(error).font(.caption).foregroundStyle(.secondary) }
                    if post.state == .publishUncertain {
                        Text(tr("connect_ig_uncertain")).font(.caption).foregroundStyle(Nexio.warning)
                        HStack {
                            Button(tr("connect_ig_was_posted")) { Task { try? await app.publisher.resolveManually(post.id, wasPublished: true) } }.buttonStyle(.bordered)
                            Button(tr("connect_ig_was_not_posted")) { Task { try? await app.publisher.resolveManually(post.id, wasPublished: false) } }.buttonStyle(.bordered)
                        }
                    }
                    if let link = post.permalink, let url = URL(string: link) { Link(t("Open on Instagram", "Открыть в Instagram", "Instagram'da ochish"), destination: url).font(.caption) }
                }.accessibilityElement(children: .contain)
            }
        }
    }

    // MARK: Actions

    private func field(_ label: String, text: Binding<String>, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField("…", text: text).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(label)
            if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func loadSettings() async {
        guard !hostingLoaded else { return }
        hostingLoaded = true
        appId = (try? await app.settings.get(SettingKeys.metaAppId)) ?? ""
        redirect = (try? await app.settings.get(SettingKeys.metaRedirect)) ?? ""
        configId = (try? await app.settings.get(SettingKeys.metaConfigId)) ?? ""
        secretSaved = (try? await app.credentials.has(CredentialAlias.metaAppSecret)) ?? false
        hEndpoint = (try? await app.settings.get(SettingKeys.hostingEndpoint)) ?? ""
        hRegion = (try? await app.settings.get(SettingKeys.hostingRegion)) ?? ""
        hBucket = (try? await app.settings.get(SettingKeys.hostingBucket)) ?? ""
        hAccess = (try? await app.settings.get(SettingKeys.hostingAccessKey)) ?? ""
        hBase = (try? await app.settings.get(SettingKeys.hostingPublicBase)) ?? ""
        hSecretSaved = (try? await app.credentials.has(CredentialAlias.hostingSecret)) ?? false
    }

    private func saveSetup() async {
        try? await app.settings.set(SettingKeys.metaAppId, appId.trimmingCharacters(in: .whitespaces))
        try? await app.settings.set(SettingKeys.metaRedirect, redirect.trimmingCharacters(in: .whitespaces))
        try? await app.settings.set(SettingKeys.metaConfigId, configId.trimmingCharacters(in: .whitespaces))
        if !secret.isEmpty { try? await app.credentials.put(CredentialAlias.metaAppSecret, secret.trimmingCharacters(in: .whitespaces)); secret = ""; secretSaved = true }
        show(tr("shell_saved"), error: false)
    }

    private func saveHosting() async {
        func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        if !hEndpoint.isEmpty, !trimmed(hEndpoint).lowercased().hasPrefix("https://") { show(tr("connect_api_https_required"), error: true); return }
        if !hBase.isEmpty, !trimmed(hBase).lowercased().hasPrefix("https://") { show(tr("connect_api_https_required"), error: true); return }
        try? await app.settings.set(SettingKeys.hostingEndpoint, trimmed(hEndpoint))
        try? await app.settings.set(SettingKeys.hostingRegion, trimmed(hRegion))
        try? await app.settings.set(SettingKeys.hostingBucket, trimmed(hBucket))
        try? await app.settings.set(SettingKeys.hostingAccessKey, trimmed(hAccess))
        try? await app.settings.set(SettingKeys.hostingPublicBase, trimmed(hBase))
        if !hSecret.isEmpty { try? await app.credentials.put(CredentialAlias.hostingSecret, trimmed(hSecret)); hSecret = ""; hSecretSaved = true }
        show(tr("shell_saved"), error: false)
    }

    private func connectToken() async {
        busy = true; defer { busy = false }
        do { let a = try await connector.connect(token: token, expiresInSeconds: nil); token = ""; show(tr("connect_ig_connected") + " @\(a.username)", error: false) }
        catch {
            // The first three characters and the length say what kind of token was pasted, without showing the token.
            let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
            show(tr("connect_ig_token_refused", error.localizedDescription as NSString) + " [\(clean.prefix(3))…, \(clean.count)]", error: true)
        }
    }

    private func signIn() async {
        await saveSetup()
        guard let request = InstagramAuth.start(appId: appId, redirectUri: redirect, configId: configId) else { show(tr("connect_api_https_required"), error: true); return }
        pending = request; pasted = ""
        busy = true
        defer { busy = false }
        // The session shows Instagram's own sign-in page. Meta sends the owner to the https redirect page, which opens
        // nexio-instagram://oauth with the answer; the session catches that address, so no universal link is needed.
        // If it cannot come back, the owner closes the page and pastes the address shown on it.
        do {
            let result = try await webSession.authenticate(using: request.url, callbackURLScheme: InstagramAuth.callbackScheme)
            await finish(result.absoluteString)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            show(tr("connect_ig_pasted_hint"), error: false)
        } catch { show(error.localizedDescription, error: true) }
    }

    private func finish(_ text: String) async {
        guard let request = pending else { show(tr("connect_ig_auth_rejected"), error: true); return }
        switch InstagramAuth.parse(text, expecting: request) {
        case .rejected: show(tr("connect_ig_auth_rejected"), error: true)
        case .denied(let why): pending = nil; show(why ?? t("Sign-in was cancelled.", "Вход отменён.", "Kirish bekor qilindi."), error: true)
        case .code(let code):
            busy = true; defer { busy = false }
            pending = nil
            do { let a = try await connector.signIn(code: code, appId: appId, redirectUri: redirect, facebookLogin: !configId.trimmingCharacters(in: .whitespaces).isEmpty); show(tr("connect_ig_connected") + " @\(a.username)", error: false) }
            catch { show(error.localizedDescription, error: true) }
        }
    }

    private func show(_ text: String, error: Bool) { message = text; isError = error }

    private func stateLabel(_ s: PublishState) -> String {
        switch s {
        case .pending: tr("connect_publish_pending")
        case .mediaUploaded: tr("connect_publish_uploading")
        case .containerCreated: tr("connect_publish_processing")
        case .readyToPublish: tr("connect_publish_publishing")
        case .publishUncertain: tr("connect_publish_needs_checking")
        case .published: tr("connect_publish_published")
        case .failed: tr("connect_publish_failed")
        }
    }

    private func stateColor(_ s: PublishState) -> Color {
        switch s { case .published: Nexio.success; case .failed: Nexio.danger; case .publishUncertain: Nexio.warning; default: Nexio.primaryText }
    }
}

/// What will be posted, exactly as it will appear, and the one button that sends it.
struct PublishSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let item: ContentItem
    let account: InstagramAccount?
    @State private var media: MediaFile?
    @State private var carousel: [MediaFile] = []
    @State private var hostingReady = false
    @State private var confirm = false
    @State private var working = false
    @State private var result: InstagramPost?
    @State private var error: String?

    private var captionText: String { [item.caption, item.hashtags].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n\n") }
    private var problems: [String] {
        var out: [String] = []
        if account == nil { out.append(Msg.igConnectFirst()) } else if account?.needsReconnect == true { out.append(Msg.igReconnectFirst()) }
        // A video goes straight to Instagram; images and carousels need the hosting.
        if !hostingReady && !(item.type != .carousel && media?.kind == .video) { out.append(Msg.igSetupHosting()) }
        if let p = ContentWorkflow.problemForPublishing(item, carousel) { out.append(p) }
        if let media, media.kind == .image, media.mimeType != "image/jpeg" { out.append(t("Instagram accepts JPEG images only.", "Instagram принимает только JPEG.", "Instagram faqat JPEG rasmlarni qabul qiladi.")) }
        return out
    }

    var body: some View {
        NexioForm {
            Section(t("Preview", "Предпросмотр", "Ko'rinish")) {
                if item.type == .carousel { ScrollView(.horizontal) { HStack { ForEach(carousel) { MediaThumbnail(file: $0).frame(width: 90, height: 90).clipShape(RoundedRectangle(cornerRadius: 8)) } } } }
                else if let media { MediaThumbnail(file: media).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 10)) }
                Text(captionText.isEmpty ? "—" : captionText).font(.subheadline)
                Text("\(item.type.label) · @\(account?.username ?? "—")").font(.caption).foregroundStyle(.secondary)
            }
            if !problems.isEmpty { Section(t("Before publishing", "Перед публикацией", "E'londan oldin")) { ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(Nexio.warning).font(.subheadline) } } }
            Section {
                Button { confirm = true } label: { if working { ProgressView() } else { Label(t("Approve and publish now", "Одобрить и опубликовать сейчас", "Tasdiqlash va hozir e'lon qilish"), systemImage: "paperplane") } }
                    .buttonStyle(.nexioProminent).disabled(working || !problems.isEmpty)
                if let result { Text(resultText(result)).font(.footnote) }
                if let error { Text(error).font(.footnote).foregroundStyle(Nexio.danger) }
            } footer: { Text(t("This sends the post to your Instagram account. It cannot be undone from this app. If the connection drops while publishing, the app will not send it again until you confirm what happened.",
                               "Пост будет отправлен в ваш аккаунт Instagram. Из приложения это нельзя отменить. Если связь пропадёт при публикации, приложение не отправит его повторно, пока вы не подтвердите, что произошло.",
                               "Post Instagram akkauntingizga yuboriladi. Ilovadan buni bekor qilib bo'lmaydi. Nashr paytida aloqa uzilsa, nima bo'lganini tasdiqlamaguningizcha ilova uni qayta yubormaydi.")) }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
        .confirmationDialog(t("Publish to Instagram now?", "Опубликовать в Instagram сейчас?", "Hozir Instagram'ga e'lon qilinsinmi?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(t("Publish", "Опубликовать", "E'lon qilish")) { Task { await publish() } }
        } message: { Text("@\(account?.username ?? "")") }
        .task {
            if let id = item.mediaId { media = try? await app.media.byId(id) }
            if item.type == .carousel { carousel = (try? await app.content.carouselMedia(item.id)) ?? [] }
            hostingReady = await app.mediaHost.isConfigured()
        }
    }

    private func publish() async {
        working = true; error = nil
        defer { working = false }
        do {
            let started = try await app.publisher.begin(item.id)
            var current = try await app.publisher.run(started.id)
            // A video can take Instagram longer to process than one run waits (5 minutes); keep going instead of stopping silently.
            var rounds = 0
            while [.pending, .mediaUploaded, .containerCreated, .readyToPublish].contains(current.state), rounds < 6 {
                rounds += 1; result = current
                current = try await app.publisher.run(current.id)
            }
            result = current
        } catch { self.error = error.localizedDescription }
    }

    private func resultText(_ p: InstagramPost) -> String {
        switch p.state {
        case .published: tr("connect_publish_published")
        case .publishUncertain: tr("connect_ig_uncertain")
        case .failed: p.lastError ?? tr("connect_publish_failed")
        default: tr("connect_publish_processing")
        }
    }
}
