import SwiftUI
import PhotosUI
import NexioDomain

/// The one face of every video. It is chosen once, from the Photos library, and kept until the owner changes or removes it: every AI video
/// (made by hand or by the autopilot) uses it. Shown in the video list, in each AI video and in the autopilot settings.
struct PresenterRow: View {
    @EnvironmentObject private var app: AppContainer
    @State private var presenter: MediaFile?
    @State private var picked: PhotosPickerItem?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Group {
                    if let presenter { MediaThumbnail(file: presenter) } else { Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.secondary) }
                }.frame(width: 56, height: 56).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Video face", "Лицо видео", "Video yuzi")).font(.subheadline.weight(.semibold))
                    Text(presenter == nil ? t("Pick one photo. It is used in every video until you change it.", "Выберите одно фото. Оно используется во всех видео, пока вы его не смените.", "Bitta rasm tanlang. Uni o'zgartirmaguningizcha hamma videolarda ishlatiladi.") : t("Used in every video until you change it.", "Используется во всех видео, пока вы его не смените.", "O'zgartirmaguningizcha hamma videolarda ishlatiladi.")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                PhotosPicker(selection: $picked, matching: .images) { Text(presenter == nil ? t("Choose", "Выбрать", "Tanlash") : t("Change", "Сменить", "Almashtirish")) }.buttonStyle(.bordered)
            }
            if presenter != nil {
                Button(t("Remove the face", "Убрать лицо", "Yuzni olib tashlash"), role: .destructive) { Task { await remove() } }.font(.caption)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(Nexio.danger) }
        }
        .task { await load() }
        .onChange(of: picked) { _, item in if let item { Task { await set(item) } } }
    }

    private func load() async {
        if let raw = try? await app.settings.get(SettingKeys.presenterMediaId), let id = Int64(raw) { presenter = try? await app.media.byId(id) } else { presenter = nil }
    }

    private func remove() async {
        try? await app.settings.set(SettingKeys.presenterMediaId, "")
        presenter = nil
    }

    /// The photo comes straight from the Photos library, is upright and no larger than 2048 px.
    private func set(_ item: PhotosPickerItem) async {
        defer { picked = nil }
        message = nil
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            message = t("That photo could not be read.", "Не удалось прочитать это фото.", "Bu rasmni o'qib bo'lmadi."); return
        }
        let scale = min(1, 2048 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        // Only the person is kept: the background is cut away. Where that is not possible the photo is kept as it is, and the owner is told.
        let cut = await PersonCutout.cutout(upright)
        if cut == nil { message = t("The background could not be removed on this phone, so the whole photo is used. Pick a photo where the person is clearly visible.", "Не удалось убрать фон на этом телефоне, используется всё фото. Выберите фото, где человек хорошо виден.", "Bu telefonda fonni olib tashlab bo'lmadi, butun rasm ishlatiladi. Odam aniq ko'rinadigan rasmni tanlang.") }
        let stamp = Int(Date().timeIntervalSince1970)
        guard let bytes = cut?.pngData() ?? upright.jpegData(compressionQuality: 0.9) else { return }
        do {
            let file = try await app.media.store(bytes: bytes, kind: .image, mimeType: cut == nil ? "image/jpeg" : "image/png", name: cut == nil ? "Presenter-\(stamp).jpg" : "Presenter-\(stamp).png", source: .uploaded)
            try await app.settings.set(SettingKeys.presenterMediaId, String(file.id))
            presenter = file
        } catch { message = error.localizedDescription }
    }
}
