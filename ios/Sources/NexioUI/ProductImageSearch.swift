import SwiftUI
import NexioDomain

/// One image found on the web. The owner looks at it and decides; nothing is picked automatically.
struct ImageHit: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let thumbnail: URL
    let full: URL
    /// The site it was found on, so the owner knows whose image it is.
    let source: String
}

/// Image search through the Brave Search API (the owner's own key, kept in the Keychain). Only https addresses are used.
enum ImageSearch {
    static let maxBytes = 12 << 20

    static func search(_ query: String, key: String) async throws -> [ImageHit] {
        var c = URLComponents(string: "https://api.search.brave.com/res/v1/images/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: "24"), URLQueryItem(name: "safesearch", value: "strict")]
        var r = URLRequest(url: c.url!)
        r.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw AiException(code == 401 || code == 403 ? .auth : .server, t("The image search refused the request (code \(code)). Check the key.", "Поиск картинок отклонил запрос (код \(code)). Проверьте ключ.", "Rasm qidiruvi so'rovni rad etdi (kod \(code)). Kalitni tekshiring."))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let results = root["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { item in
            guard let full = ((item["properties"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)),
                  let thumb = ((item["thumbnail"] as? [String: Any])?["src"] as? String).flatMap(URL.init(string:)),
                  full.scheme == "https", thumb.scheme == "https" else { return nil }
            return ImageHit(title: (item["title"] as? String) ?? "", thumbnail: thumb, full: full, source: (item["source"] as? String) ?? full.host ?? "")
        }
    }

    /// The picture as a JPEG no larger than 2048 px, or nil when it cannot be read as an image.
    static func download(_ url: URL) async throws -> Data? {
        guard url.scheme == "https" else { return nil }
        var r = URLRequest(url: url); r.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true, data.count <= maxBytes, let image = UIImage(data: data) else { return nil }
        let scale = min(1, 2048 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.9)
    }
}

/// Finds photos of a product online. The owner sees each result with the site it comes from and picks the one that is exactly this product.
struct ProductImageSearchSheet: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    @State var query: String
    let onPick: (Data) -> Void
    @State private var key = ""
    @State private var keySaved = false
    @State private var hits: [ImageHit] = []
    @State private var chosen: ImageHit?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NexioForm {
            if !keySaved {
                Section {
                    SecureField(t("Brave Search API key", "Ключ Brave Search API", "Brave Search API kaliti"), text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(tr("connect_save")) { Task { await saveKey() } }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: { Text(t("Get a free key at brave.com/search/api. It is kept in this phone's Keychain.", "Получите бесплатный ключ на brave.com/search/api. Он хранится в Keychain этого телефона.", "Bepul kalitni brave.com/search/api saytidan oling. U shu telefon Keychain'ida saqlanadi.")) }
            }
            Section {
                TextField(t("What to look for", "Что искать", "Nimani qidirish"), text: $query).submitLabel(.search).onSubmit { Task { await search() } }
                Button { Task { await search() } } label: { if busy { ProgressView() } else { Label(t("Search", "Искать", "Qidirish"), systemImage: "magnifyingglass") } }.disabled(busy || !keySaved || query.trimmingCharacters(in: .whitespaces).isEmpty)
                if let message { Text(message).font(.footnote).foregroundStyle(Nexio.danger) }
            } footer: { Text(t("The search cannot know it is exactly your product. Look at each picture and its site, and pick only the right one. Use only pictures you have the right to use.", "Поиск не знает, что это именно ваш товар. Смотрите на каждую картинку и её сайт и выбирайте только верную. Используйте только картинки, на которые у вас есть права.", "Qidiruv aynan sizning tovaringiz ekanini bilmaydi. Har bir rasm va uning saytiga qarang, faqat to'g'risini tanlang. Faqat huquqingiz bor rasmlardan foydalaning.")) }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(hits) { hit in
                        Button { chosen = hit } label: {
                            VStack(spacing: 2) {
                                AsyncImage(url: hit.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.15) }
                                    .frame(height: 100).clipShape(RoundedRectangle(cornerRadius: 8)).clipped()
                                Text(hit.source).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(hit.title.isEmpty ? hit.source : hit.title)
                    }
                }
            }
        }
        .navigationTitle(t("Find product photos", "Поиск фото товара", "Tovar rasmini qidirish")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
        .task { keySaved = ((try? await app.credentials.has(CredentialAlias.imageSearchKey)) ?? false); if keySaved && !query.isEmpty { await search() } }
        .confirmationDialog(t("Use this photo?", "Использовать это фото?", "Shu rasmdan foydalanaymi?"), isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible) {
            Button(t("Yes, this is my product", "Да, это мой товар", "Ha, bu mening tovarim")) { if let hit = chosen { Task { await use(hit) } } }
        } message: { Text(t("From \(chosen?.source ?? ""). Make sure it shows exactly this product and that you may use it.", "С сайта \(chosen?.source ?? ""). Убедитесь, что на ней именно этот товар и что вы вправе её использовать.", "\(chosen?.source ?? "") saytidan. Unda aynan shu tovar ekaniga va undan foydalanishga haqqingiz borligiga ishonch hosil qiling.")) }
    }

    private func saveKey() async {
        try? await app.credentials.put(CredentialAlias.imageSearchKey, key.trimmingCharacters(in: .whitespaces)); key = ""; keySaved = true
        if !query.isEmpty { await search() }
    }

    private func search() async {
        guard let secret = try? await app.credentials.get(CredentialAlias.imageSearchKey), !secret.isEmpty else { keySaved = false; return }
        busy = true; message = nil; defer { busy = false }
        do {
            hits = try await ImageSearch.search(query.trimmingCharacters(in: .whitespaces), key: secret)
            if hits.isEmpty { message = t("Nothing found. Try other words.", "Ничего не найдено. Попробуйте другие слова.", "Hech narsa topilmadi. Boshqa so'zlar bilan urinib ko'ring.") }
        } catch { message = (error as? AiException)?.message ?? error.localizedDescription }
    }

    private func use(_ hit: ImageHit) async {
        busy = true; message = nil; defer { busy = false }
        do {
            guard let jpeg = try await ImageSearch.download(hit.full) else { message = t("That picture could not be loaded. Pick another.", "Не удалось загрузить эту картинку. Выберите другую.", "Bu rasmni yuklab bo'lmadi. Boshqasini tanlang."); return }
            onPick(jpeg); dismiss()
        } catch { message = t("That picture could not be loaded. Pick another.", "Не удалось загрузить эту картинку. Выберите другую.", "Bu rasmni yuklab bo'lmadi. Boshqasini tanlang.") }
    }
}

/// The product of one video, chosen from the warehouse. It travels through the pipeline by its ID; its 2 to 4 photos are its reference in
/// every shot that shows it, never a frame of the video.
struct ProductPhotoRow: View {
    @EnvironmentObject private var app: AppContainer
    let projectId: Int64
    @State private var file: MediaFile?

    var body: some View {
        HStack(spacing: 12) {
            Group { if let file { MediaThumbnail(file: file) } else { Image(systemName: "shippingbox").font(.title2).foregroundStyle(.secondary) } }
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(t("Product photo", "Фото товара", "Tovar rasmi")).font(.subheadline.weight(.semibold))
                if file == nil {
                    Text(t("Without a real photo the AI guesses how the product looks, and often gets its shape and size wrong.",
                           "Без настоящего фото ИИ угадывает, как выглядит товар, и часто ошибается с формой и размером.",
                           "Haqiqiy rasm bo'lmasa, AI tovar ko'rinishini taxmin qiladi va ko'pincha shakli va o'lchamini xato chizadi.")).font(.caption).foregroundStyle(Nexio.warning)
                } else {
                    Text(t("Used in every scene: the AI studies its exact shape and size first.", "Используется в каждой сцене: ИИ сначала изучает его точную форму и размер.",
                           "Har bir sahnada ishlatiladi: AI avval uning aniq shakli va o'lchamini o'rganadi.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            NavigationLink { ProductPickerList(projectId: projectId) { file = $0 } } label: { Text(file == nil ? t("Choose", "Выбрать", "Tanlash") : t("Change", "Сменить", "Almashtirish")) }
            if file != nil { Button(role: .destructive) { Task { try? await app.settings.set(SettingKeys.videoProductMedia(projectId), ""); try? await app.settings.set(SettingKeys.videoProductId(projectId), ""); file = nil } } label: { Image(systemName: "xmark.circle") }.accessibilityLabel(t("Remove", "Убрать", "Olib tashlash")) }
        }
        .task {
            if let raw = try? await app.settings.get(SettingKeys.videoProductMedia(projectId)), let id = Int64(raw) { file = try? await app.media.byId(id) } else { file = nil }
        }
    }
}

/// The warehouse products that have a photo; one tap makes it this video's product photo.
struct ProductPickerList: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    let projectId: Int64
    let onPicked: (MediaFile) -> Void
    @State private var products: [Product] = []

    var body: some View {
        List {
            let withPhoto = products.filter { $0.photoMediaId != nil }
            if withPhoto.isEmpty { Text(t("No product has a photo yet. Add one in the Warehouse (Autopilot > Warehouse).", "Ни у одного товара нет фото. Добавьте его на складе (Автопилот > Склад).", "Hech bir tovarda rasm yo'q. Uni Omborda qo'shing (Avtopilot > Ombor).")).foregroundStyle(.secondary) }
            ForEach(withPhoto) { p in
                Button {
                    Task {
                        guard let id = p.photoMediaId, let file = try? await app.media.byId(id) else { return }
                        try? await app.settings.set(SettingKeys.videoProductId(projectId), p.id.uuidString)
                        try? await app.settings.set(SettingKeys.videoProductMedia(projectId), String(id))
                        onPicked(file); dismiss()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name.isEmpty ? t("Product", "Товар", "Tovar") : p.name)
                        Text(t("\(p.allPhotoIds.count) photo(s)", "Фото: \(p.allPhotoIds.count)", "Rasmlar: \(p.allPhotoIds.count)")).font(.caption)
                            .foregroundStyle(p.allPhotoIds.count < 2 ? Nexio.warning : Color.secondary)
                    }
                }
            }
        }
        .navigationTitle(t("Product photo", "Фото товара", "Tovar rasmi"))
        .task { products = await app.autopilot.products() }
    }
}
