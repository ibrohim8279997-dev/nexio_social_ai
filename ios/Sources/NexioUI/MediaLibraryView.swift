import SwiftUI
import PhotosUI
import AVFoundation
import AVKit
import UniformTypeIdentifiers
import NexioDomain

private enum MediaFilter: String, CaseIterable, Identifiable {
    case all, images, videos, generated
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: t("All", "Все", "Hammasi")
        case .images: t("Images", "Изображения", "Rasmlar")
        case .videos: t("Videos", "Видео", "Videolar")
        case .generated: t("Generated", "Созданные", "Yaratilgan")
        }
    }
    func matches(_ f: MediaFile) -> Bool {
        switch self {
        case .all: true
        case .images: f.kind == .image
        case .videos: f.kind == .video
        case .generated: f.source != .uploaded
        }
    }
}

extension MediaFile {
    /// A single shot of an AI video. Only the finished, joined video belongs in the Media Library; clips made before they had their own
    /// source are recognised by the name they were given.
    var isSceneClip: Bool {
        source == .sceneClip || (source == .aiGenerated && kind == .video && displayName.range(of: #" scene \d+\.mp4$"#, options: .regularExpression) != nil)
    }
}

/// The app's own copy of every photo, video and generated asset. Importing copies the file in; the original on the
/// phone is never changed or deleted. Photos come through the system picker, so the app never gets access to the library.
struct MediaLibraryView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var files: [MediaFile] = []
    @State private var filter = MediaFilter.all
    @State private var query = ""
    @State private var grid = true
    @State private var picked: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var generating = false
    @State private var busy = false
    @State private var message: String?

    private var shown: [MediaFile] {
        files.filter { !$0.isSceneClip && filter.matches($0) && (query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker(t("Filter", "Фильтр", "Filtr"), selection: $filter) { ForEach(MediaFilter.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                if busy { ProgressView(t("Adding…", "Добавление…", "Qo'shilmoqda…")) }
                if files.isEmpty { empty } else if shown.isEmpty {
                    Text(t("Nothing matches.", "Ничего не найдено.", "Hech narsa topilmadi.")).foregroundStyle(.secondary).padding(.top, 24)
                } else if grid { gridView } else { listView }
                Text(t("Files are copied into the app. Your originals are never changed.", "Файлы копируются в приложение. Оригиналы никогда не изменяются.", "Fayllar ilovaga nusxalanadi. Asl nusxalar hech qachon o'zgartirilmaydi."))
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }
            .padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .sheet(isPresented: $generating) { NavigationStack { ImageGeneratorView(onCreated: nil) } }
        .navigationTitle(tr("shell_section_media"))
        .searchable(text: $query, prompt: t("Search files", "Поиск файлов", "Fayllarni qidirish"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { grid.toggle() } label: { Image(systemName: grid ? "list.bullet" : "square.grid.2x2") }
                    .accessibilityLabel(grid ? t("Show as list", "Показать списком", "Ro'yxat ko'rinishi") : t("Show as grid", "Показать сеткой", "To'r ko'rinishi"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos])) { Label(t("From Photos", "Из Фото", "Rasmlardan"), systemImage: "photo.on.rectangle") }
                    Button { showFiles = true } label: { Label(t("From Files", "Из Файлов", "Fayllardan"), systemImage: "folder") }
                    Button { generating = true } label: { Label(t("Generate with AI", "Создать с ИИ", "AI bilan yaratish"), systemImage: "wand.and.stars") }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel(t("Add files", "Добавить файлы", "Fayl qo'shish"))
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .movie, .audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await importFiles(urls) } }
        }
        .onChange(of: picked) { _, items in if !items.isEmpty { Task { await importPhotos(items) } } }
        .task { for await all in app.media.observeAll() { files = all } }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(Nexio.primary).accessibilityHidden(true)
            Text(t("No files yet", "Файлов пока нет", "Hozircha fayllar yo'q")).font(.headline)
            Text(t("Add product photos, your logo and videos with the + button.", "Добавьте фото товаров, логотип и видео кнопкой +.", "+ tugmasi bilan mahsulot rasmlari, logo va videolarni qo'shing."))
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.vertical, 40)
    }

    private var gridView: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(shown) { f in
                NavigationLink { MediaDetailView(file: f) } label: {
                    MediaThumbnail(file: f).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(f.displayName), \(kindName(f.kind))")
            }
        }
    }

    private var listView: some View {
        VStack(spacing: 8) {
            ForEach(shown) { f in
                NavigationLink { MediaDetailView(file: f) } label: {
                    Card {
                        HStack(spacing: 12) {
                            MediaThumbnail(file: f).frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.displayName).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text("\(kindName(f.kind)) · \(ByteCountFormatter.string(fromByteCount: f.sizeBytes, countStyle: .file))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Import

    private func importFiles(_ urls: [URL]) async {
        busy = true; message = nil
        var added = 0, failed = 0
        for url in urls {
            do { _ = try await app.media.importFile(at: url, source: .uploaded); added += 1 } catch { failed += 1 }
        }
        report(added, failed)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        busy = true; message = nil
        var added = 0, failed = 0
        for item in items {
            do {
                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { failed += 1; continue }
                    defer { try? FileManager.default.removeItem(at: movie.url) }
                    _ = try await app.media.importFile(at: movie.url, source: .uploaded)
                } else {
                    guard let data = try await item.loadTransferable(type: Data.self) else { failed += 1; continue }
                    let type = item.supportedContentTypes.first { $0.conforms(to: .image) }
                    // HEIC is converted to JPEG on the way in: Instagram publishing needs JPEG. The original stays in Photos.
                    if type?.conforms(to: .heic) == true, let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.92) {
                        _ = try await app.media.store(bytes: jpeg, kind: .image, mimeType: "image/jpeg", name: "Photo-\(Int(Date().timeIntervalSince1970)).jpg", source: .uploaded)
                    } else {
                        let ext = type?.preferredFilenameExtension ?? "jpg"
                        _ = try await app.media.store(bytes: data, kind: .image, mimeType: type?.preferredMIMEType ?? "image/jpeg", name: "Photo-\(Int(Date().timeIntervalSince1970)).\(ext)", source: .uploaded)
                    }
                }
                added += 1
            } catch { failed += 1 }
        }
        picked = []
        report(added, failed)
    }

    private func report(_ added: Int, _ failed: Int) {
        busy = false
        var text = added > 0 ? tr("shell_files_added", added) : ""
        if failed > 0 { text += (text.isEmpty ? "" : " ") + t("\(failed) could not be read.", "Не удалось прочитать: \(failed).", "\(failed) tasini o'qib bo'lmadi.") }
        message = text.isEmpty ? nil : text
    }

    private func kindName(_ kind: MediaKind) -> String {
        switch kind {
        case .image: t("Image", "Изображение", "Rasm")
        case .video: t("Video", "Видео", "Video")
        case .audio: t("Audio", "Аудио", "Audio")
        case .document: t("Document", "Документ", "Hujjat")
        }
    }
}

/// A video handed over by the system picker, copied to a temporary file so it can be imported like any other file.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

// MARK: - Thumbnails

enum Thumbnails {
    /// NSCache is thread-safe, so sharing it between the loading tasks is fine.
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()

    static func image(for file: MediaFile, path: String, side: CGFloat) async -> UIImage? {
        let key = "\(file.sha256)-\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let made: UIImage? = await Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: path)
            switch file.kind {
            case .image:
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                kCGImageSourceThumbnailMaxPixelSize: side * 3]
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            case .video:
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: side * 3, height: side * 3)
                guard let cg = try? await generator.image(at: .zero).image else { return nil }
                return UIImage(cgImage: cg)
            default: return nil
            }
        }.value
        if let made { cache.setObject(made, forKey: key) }
        return made
    }
}

struct MediaThumbnail: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    let file: MediaFile
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Nexio.card(scheme)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: icon).font(.title2).foregroundStyle(.secondary)
            }
            if file.kind == .video {
                Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white).shadow(radius: 2).accessibilityHidden(true)
            }
        }
        .clipped()
        .task(id: file.sha256) { image = await Thumbnails.image(for: file, path: app.media.absolutePath(file), side: 120) }
    }

    private var icon: String {
        switch file.kind { case .image: "photo"; case .video: "film"; case .audio: "waveform"; case .document: "doc" }
    }
}

// MARK: - Detail

struct MediaDetailView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    let file: MediaFile
    @State private var usage: MediaUsage?
    @State private var confirmDelete = false
    @State private var error: String?

    private var service: MediaUsageService { MediaUsageService(content: app.content, brand: app.brand, media: app.media) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        row(t("Name", "Имя", "Nomi"), file.displayName)
                        row(t("Size", "Размер", "Hajmi"), ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                        row(t("Added", "Добавлено", "Qo'shilgan"), Date(timeIntervalSince1970: Double(file.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                        if let w = file.width, let h = file.height { row(t("Dimensions", "Размеры", "O'lchami"), "\(w) × \(h)") }
                        if let d = file.durationMs { row(t("Length", "Длительность", "Davomiyligi"), Duration.milliseconds(d).formatted(.time(pattern: .minuteSecond))) }
                        row(t("Source", "Источник", "Manba"), sourceName)
                        row("SHA-256", String(file.sha256.prefix(12)) + "…")
                    }
                }
                usageCard
                ErrorBanner(message: error)
                Button(t("Delete", "Удалить", "O'chirish"), role: .destructive) { confirmDelete = true }.buttonStyle(.bordered)
            }
            .padding(16).readableWidth()
        }
        .background(Nexio.background(scheme))
        .navigationTitle(file.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { usage = try? await service.usage(of: file) }
        .confirmationDialog(t("Delete this file?", "Удалить файл?", "Fayl o'chirilsinmi?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(t("Delete", "Удалить", "O'chirish"), role: .destructive) { delete() }
        } message: { Text(deleteMessage) }
    }

    @ViewBuilder private var preview: some View {
        switch file.kind {
        case .image:
            if let ui = UIImage(contentsOfFile: app.media.absolutePath(file)) {
                Image(uiImage: ui).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel(file.displayName)
            }
        case .video:
            LocalVideoPlayer(url: URL(fileURLWithPath: app.media.absolutePath(file))).frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 12))
        default:
            MediaThumbnail(file: file).frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var usageCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(t("Where it is used", "Где используется", "Qayerda ishlatiladi")).font(.headline)
                if let usage {
                    if usage.isEmpty { Text(t("Not used anywhere.", "Нигде не используется.", "Hech qayerda ishlatilmaydi.")).foregroundStyle(.secondary) }
                    if usage.isBrandLogo { Label(t("Brand logo", "Логотип бренда", "Brend logosi"), systemImage: "person.text.rectangle") }
                    ForEach(usage.posts + usage.carousels) { Label($0.title, systemImage: "square.and.pencil").lineLimit(1) }
                } else { ProgressView() }
            }
        }
    }

    private var deleteMessage: String {
        guard let usage, !usage.isEmpty else { return t("The app's copy is removed. The original in Photos or Files is not touched.", "Копия в приложении удалится. Оригинал в «Фото» или «Файлах» не затрагивается.", "Ilovadagi nusxa o'chiriladi. Rasmlar yoki Fayllardagi asl nusxaga tegilmaydi.") }
        return t("It is used in \(usage.count) place(s). Those references are removed, and approved posts go back to review. The original in Photos or Files is not touched.",
                 "Используется в местах: \(usage.count). Ссылки будут удалены, одобренные посты вернутся на проверку. Оригинал в «Фото» или «Файлах» не затрагивается.",
                 "\(usage.count) ta joyda ishlatiladi. Havolalar olib tashlanadi, tasdiqlangan postlar tekshiruvga qaytadi. Rasmlar yoki Fayllardagi asl nusxaga tegilmaydi.")
    }

    private var sourceName: String {
        switch file.source {
        case .uploaded: t("Added by you", "Добавлено вами", "Siz qo'shgansiz")
        case .aiGenerated: t("AI generated", "Создано ИИ", "AI yaratgan")
        case .rendered: t("Rendered in the app", "Собрано в приложении", "Ilovada yig'ilgan")
        case .sceneClip: t("Part of a video", "Часть видео", "Videoning bir qismi")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).font(.subheadline).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func delete() {
        Task {
            do { try await service.delete(file); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}
