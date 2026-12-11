import SwiftUI
import UIKit
import NexioDomain

/// Makes a picture from a description with the image model the owner set up (for example Meta's Muse Image), saves it in the
/// Media Library as a JPEG (the format Instagram publishing needs), and hands it back so it can be used right away.
struct ImageGeneratorView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.dismiss) private var dismiss
    var onCreated: ((MediaFile) -> Void)?

    private let shapes: [(label: String, w: Int, h: Int)] = [("1:1", 1, 1), ("4:5", 4, 5), ("9:16", 9, 16), ("16:9", 16, 9)]
    @State private var prompt = ""
    @State private var shape = 1
    @State private var working = false
    @State private var result: MediaFile?
    @State private var preview: UIImage?
    @State private var message: String?
    @State private var isError = false
    @State private var notice: String?
    @State private var route: String?

    var body: some View {
        NexioForm {
            Section {
                FormField(label: t("Describe the picture", "Опишите картинку", "Rasmni ta'riflang")) { TextField("", text: $prompt, axis: .vertical).lineLimit(3...8).nexioField() }
                Picker(t("Shape", "Формат", "Shakl"), selection: $shape) { ForEach(shapes.indices, id: \.self) { Text(shapes[$0].label).tag($0) } }.pickerStyle(.segmented)
                HStack(alignment: .firstTextBaseline) {
                    Text(t("Made by", "Создаёт", "Yaratadi")).font(.footnote)
                    Spacer()
                    Text(route ?? t("no image model set up", "модель изображений не настроена", "rasm modeli sozlanmagan")).font(.footnote).foregroundStyle(route == nil ? Nexio.warning : .secondary).multilineTextAlignment(.trailing)
                }
                Button { Task { notice = await PaidRun.notice(app); if notice == nil { await generate() } } } label: {
                    working ? AnyView(ProgressView()) : AnyView(Label(result == nil ? t("Generate", "Создать", "Yaratish") : t("Generate again", "Создать заново", "Qayta yaratish"), systemImage: "wand.and.stars"))
                }.disabled(working || prompt.trimmingCharacters(in: .whitespaces).isEmpty || route == nil)
            } footer: {
                Text(t("The image is made by your provider and billed by it; set a price per image on the model to see costs. Describe real things you offer: the AI cannot know your actual product, so check the result before publishing.", "Картинку создаёт ваш провайдер и он же берёт плату; задайте цену за изображение у модели, чтобы видеть расходы. Описывайте то, что вы реально предлагаете: ИИ не знает ваш настоящий продукт, поэтому проверьте результат перед публикацией.", "Rasmni provayderingiz yaratadi va u haq oladi; xarajatni ko'rish uchun modelga rasm narxini kiriting. Haqiqatan taklif qiladigan narsangizni ta'riflang: AI sizning haqiqiy mahsulotingizni bilmaydi, shuning uchun e'londan oldin natijani tekshiring."))
            }
            if let preview, let result {
                Section(t("Result", "Результат", "Natija")) {
                    Image(uiImage: preview).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(result.displayName)
                    Text(t("Saved in the Media Library.", "Сохранено в Медиатеке.", "Media kutubxonasida saqlandi.")).font(.footnote).foregroundStyle(.secondary)
                    if onCreated != nil { Button { onCreated?(result); dismiss() } label: { Label(t("Use this image", "Использовать это изображение", "Shu rasmni ishlatish"), systemImage: "checkmark") }.buttonStyle(.nexioProminent) }
                }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(isError ? Nexio.danger : Nexio.success) } }
        }
        .navigationTitle(t("Generate an image", "Создать изображение", "Rasm yaratish")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close", "Закрыть", "Yopish")) { dismiss() } } }
        .confirmationDialog(t("Run this step?", "Запустить этот шаг?", "Bu qadam bajarilsinmi?"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }), titleVisibility: .visible) {
            Button(t("Run", "Запустить", "Ishga tushirish")) { notice = nil; Task { await generate() } }
            Button(tr("connect_cancel"), role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
        .task { route = await app.gateway.route(role: .visual, capability: .image) }
    }

    private func generate() async {
        working = true; message = nil
        defer { working = false }
        let size = shapes[shape]
        do {
            let image = try await app.gateway.image(role: .visual, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), aspectWidth: size.w, aspectHeight: size.h)
            // Instagram publishing takes JPEG only, so a picture of any other format is saved as JPEG.
            guard let ui = UIImage(data: image.bytes), let jpeg = ui.jpegData(compressionQuality: 0.92) else { throw AiException(.server, Msg.providerNoImage()) }
            let name = "AI – " + String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) + ".jpg"
            let file = try await app.media.store(bytes: jpeg, kind: .image, mimeType: "image/jpeg", name: name, source: .aiGenerated)
            result = file; preview = ui
            message = t("Done.", "Готово.", "Tayyor."); isError = false
        } catch is CancellationError {
        } catch { message = ErrorHints.explained((error as? AiException)?.message ?? error.localizedDescription); isError = true }
    }
}
