import Foundation
import AVFoundation
import ImageIO
import UIKit
import UserNotifications
import SwiftUI
import NexioDomain
import NexioData
import NexioStore

/// Hand-written dependency graph, as on Android: small enough to read, with no framework to pay for.
@MainActor
public final class AppContainer: ObservableObject {
    /// Folder holding the database and the media files; Settings measures it for storage management.
    public let storageDirectory: URL
    public let db: NexioDatabase
    public let credentials: CredentialStore
    public let settings: SqlSettingsRepository
    public let brand: SqlBrandRepository
    public let media: LocalMediaRepository
    public let providers: SqlProviderRepository
    public let agents: SqlAgentRepository
    public let content: SqlContentRepository
    public let expenses: SqlExpenseRepository
    public let video: SqlVideoRepository
    public let instagram: SqlInstagramRepository
    public let activity: SqlActivityRepository
    public let gateway: AiGateway
    public let engine: AgentEngine
    public let planner: ContentPlanner
    public let publisher: InstagramPublisher
    public let instagramAnalytics: InstagramAnalytics
    /// The monthly video plan, the warehouse, and the part that makes and posts what is due.
    let autopilot: Autopilot
    /// The Graph API client, kept so the Instagram screen can connect an account and refresh its token.
    let instagramApi: InstagramApi
    /// Video Studio's two workflows: AI video through a provider, and photo-to-video assembled on this phone.
    let videoPipeline: VideoPipeline
    let cloudStudio: CloudStudio
    /// The temporary media host, so the publishing preview can say whether hosting is set up.
    let mediaHost: MediaHost

    /// Selected main tab (0 Home, 1 Agents, 2 Calendar, 3 Studio, 4 Insights); quick actions switch it.
    @Published public var selectedTab = 0

    /// The container the background task reaches; set when the app creates it.
    public nonisolated(unsafe) static weak var current: AppContainer?
    var reminderTask: Task<Void, Never>?

    /// nil while the saved state is being read; false shows the first-run setup.
    @Published var onboardingDone: Bool?

    /// nil while the saved state is being read; false shows the first-launch password screen.
    @Published var accessGranted: Bool?

    /// How amounts are displayed; recorded amounts stay in USD.
    @Published var displayCurrency = DisplayCurrency()

    @Published public var language: String? {
        didSet { AppLanguage.override = language; Task { try? await settings.set("app_language", language ?? "system") } }
    }

    public init(directory: URL? = nil, credentials: CredentialStore = KeychainCredentialStore(), seedOnboarded: Bool = false) throws {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        storageDirectory = base
        // A restore the owner confirmed is applied now, before the database is opened; the result is shown in Backup & Restore.
        _ = RestoreJournal.applyPending(baseDirectory: base)
        db = try NexioDatabase(path: base.appendingPathComponent(NexioDatabase.fileName).path)
        DataProtection.protectStore(at: base)
        self.credentials = credentials
        settings = SqlSettingsRepository(db)
        brand = SqlBrandRepository(db)
        media = try LocalMediaRepository(db, root: base.appendingPathComponent("media"))
        providers = SqlProviderRepository(db, credentials: credentials)
        agents = SqlAgentRepository(db)
        content = SqlContentRepository(db)
        expenses = SqlExpenseRepository(db)
        video = SqlVideoRepository(db)
        instagram = SqlInstagramRepository(db)
        activity = SqlActivityRepository(db)
        gateway = AiGateway(providers: providers, agents: agents, credentials: credentials, clients: DefaultAiClientFactory(),
                            expenses: expenses, activity: activity)
        engine = AgentEngine(gateway: gateway, agents: agents, brand: brand, settings: settings, activity: activity)
        let mediaRepo = media
        planner = ContentPlanner(engine: engine, content: content, activity: activity,
                                 libraryImageCount: { await mediaRepo.imageCount() })
        let api = GraphInstagramApi()
        instagramApi = api
        let studio = CloudStudio(providers: providers, credentials: credentials, settings: settings, expenses: expenses, factory: DefaultManagedAgentsFactory())
        cloudStudio = studio
        videoPipeline = VideoPipeline(engine: engine, gateway: gateway, videos: video, media: media, renderer: AVFoundationVideoRenderer(),
                                      settings: settings, activity: activity, localSpeech: SystemSpeechSynthesizer(), lastFrame: { await ImageForAnalysis.lastFrame(ofVideoAt: $0, cutAt: $1) }, cloud: studio,
                                      studio: Self.klingStudioConfig(), tools: KlingMediaTools(),
                                      loadForAnalysis: { try ImageForAnalysis.load($0) })
        let host = S3MediaHost(settings: settings, credentials: credentials)
        mediaHost = host
        publisher = InstagramPublisher(api: api, host: host, repository: instagram,
                                       content: content, media: media, credentials: credentials, activity: activity)
        instagramAnalytics = InstagramAnalytics(api: api, repository: instagram, credentials: credentials)
        autopilot = Autopilot(engine: engine, gateway: gateway, settings: settings, videos: video, media: media, content: content,
                              pipeline: videoPipeline, publisher: publisher, activity: activity,
                              notify: { await AutopilotNotifier.notify($0, $1) }, planChanged: { await AutopilotNotifier.sync($0) })
        language = nil
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        Self.current = self
        startReminders()
        Task { [settings] in
            if seedOnboarded { try? await settings.set(SettingKeys.onboardingDone, "1") }
            // The UI tests start without the password step; a normal launch asks once.
            if directory != nil && credentials is InMemoryCredentialStore { try? await settings.set(SettingKeys.accessGranted, "1") }
            self.accessGranted = (try? await settings.get(SettingKeys.accessGranted)) == "1"
            self.displayCurrency = await DisplayCurrency.load(from: settings)
            self.onboardingDone = await Self.isOnboarded(settings: settings, brand: brand, providers: providers)
            // Uzbek unless the user picked another language; "system" is the explicit choice to follow the phone.
            let saved = (try? await settings.get("app_language")) ?? ""
            if saved != "system" { self.language = saved.isEmpty ? "uz" : saved }
        }
        // With an Anthropic key, the video studio is set up in the owner's Claude account once, in the background; without one this does nothing.
        // The UI tests never reach the network.
        if CloudStudio.enabled && !(credentials is InMemoryCredentialStore) { Task.detached { if await studio.isAvailable() { _ = try? await studio.prepare() } } }
        if !(credentials is InMemoryCredentialStore) { Task { [settings, media] in await Self.seedBrandFace(settings: settings, media: media); await Self.seedProductPhotos(settings: settings, media: media) } }
    }
}

extension AppContainer {
    /// For the UI tests only (the app target uses it when launched with `-uitest`): a throw-away folder and in-memory keys,
    /// so a test run never touches the real data or the Keychain.
    public static func forUITesting(onboarded: Bool) throws -> AppContainer {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexio-uitest-\(UUID().uuidString)")
        return try AppContainer(directory: dir, credentials: InMemoryCredentialStore(), seedOnboarded: onboarded)
    }
}

/// Keys kept in memory only; gone when the app closes.
final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    func put(_ alias: String, _ secret: String) async throws { lock.withLock { items[alias] = secret } }
    func get(_ alias: String) async throws -> String? { lock.withLock { items[alias] } }
    func has(_ alias: String) async throws -> Bool { lock.withLock { items[alias] != nil } }
    func delete(_ alias: String) async throws { lock.withLock { items[alias] = nil } }
    func masked(_ alias: String) async throws -> String? { lock.withLock { items[alias] }.map { _ in "••••" } }
}

/// A small JPEG of a photo, for the vision model. The original file is never sent.
enum ImageForAnalysis {
    /// A cut-out person has a transparent background, which a JPEG cannot hold: it is laid on a clean, light studio backdrop.
    /// A very tall or wide picture (a full-length cut-out) is centred on a 9:16 or 16:9 backdrop, because video providers refuse
    /// references narrower than 2:5.
    static func flattened(_ image: UIImage) -> UIImage {
        let ratio = image.size.width / max(image.size.height, 1)
        var canvas = image.size
        if ratio < 0.45 { canvas.width = image.size.height * 9 / 16 } else if ratio > 2.2 { canvas.height = image.size.width * 9 / 16 }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            UIColor(white: 0.93, alpha: 1).setFill(); context.fill(CGRect(origin: .zero, size: canvas))
            image.draw(at: CGPoint(x: (canvas.width - image.size.width) / 2, y: (canvas.height - image.size.height) / 2))
        }
    }

    static func load(_ path: String) throws -> ImageInput {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024]
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
              let data = flattened(UIImage(cgImage: cg)).jpegData(compressionQuality: 0.7) else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        return ImageInput(mimeType: "image/jpeg", bytes: data)
    }
}

extension ImageForAnalysis {
    /// The frame where a video is cut (its final frame when it is shorter) as a small JPEG, so the next scene begins exactly where this one ends
    /// in the finished video.
    static func lastFrame(ofVideoAt path: String, cutAt seconds: Double) async -> ImageInput? {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard var duration = try? await asset.load(.duration), duration.seconds > 0.2 else { return nil }
        if seconds > 0.2 { duration = CMTimeMinimum(duration, CMTime(seconds: seconds, preferredTimescale: 600)) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        guard let cg = try? await generator.image(at: CMTime(seconds: duration.seconds - 0.1, preferredTimescale: 600)).image,
              let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) else { return nil }
        return ImageInput(mimeType: "image/jpeg", bytes: data)
    }
}

extension AppContainer {
    /// How Kling videos are made: KlingConfig.json and KlingPromptTemplate.txt in the app's resources (edit them and rebuild). Missing or
    /// broken files keep the defaults written in KlingStudioConfig.
    static func klingStudioConfig() -> KlingStudioConfig {
        let json = Bundle.module.url(forResource: "KlingConfig", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        let template = Bundle.module.url(forResource: "KlingPromptTemplate", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return KlingStudioConfig.load(json: json, template: template)
    }

    /// The brand's face ships with the app: on the first launch it is put into the Media Library once and becomes the video face, unless the
    /// owner already chose one. Deleting it from the library later does not bring it back.
    fileprivate static func seedBrandFace(settings: SqlSettingsRepository, media: LocalMediaRepository) async {
        let flag = "brand_face_seeded"
        guard (try? await settings.get(flag)) != "1",
              let url = Bundle.module.url(forResource: "BrandFace", withExtension: "png"), let bytes = try? Data(contentsOf: url) else { return }
        guard let file = try? await media.store(bytes: bytes, kind: .image, mimeType: "image/png", name: "Brand face.png", source: .uploaded) else { return }
        let current = ((try? await settings.get(SettingKeys.presenterMediaId)) ?? nil)?.trimmingCharacters(in: .whitespaces) ?? ""
        if current.isEmpty { try? await settings.set(SettingKeys.presenterMediaId, String(file.id)) }
        try? await settings.set(flag, "1")
    }

    /// The Huawei Band 11 Pro photo ships with the app and is put into the Media Library once, to be chosen as a video's product photo.
    fileprivate static func seedProductPhotos(settings: SqlSettingsRepository, media: LocalMediaRepository) async {
        let flag = "product_photo_huawei_band_seeded"
        guard (try? await settings.get(flag)) != "1",
              let url = Bundle.module.url(forResource: "HuaweiBand11Pro", withExtension: "jpeg"), let bytes = try? Data(contentsOf: url) else { return }
        guard let file = try? await media.store(bytes: bytes, kind: .image, mimeType: "image/jpeg", name: "Huawei Band 11 Pro.jpg", source: .uploaded) else { return }
        // It is also added to the warehouse as a product with this photo (unless the owner already has one of that name).
        var products = ((try? await settings.get(AutopilotKeys.products)) ?? nil).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([Product].self, from: $0) } ?? []
        if !products.contains(where: { $0.name.lowercased().contains("huawei band 11") }) {
            var product = Product(name: "Huawei Band 11 Pro", details: "Slim fitness band with a tall rectangular screen and a soft strap, in black, light blue and green.")
            product.photoMediaId = file.id
            products.append(product)
            try? await settings.set(AutopilotKeys.products, VideoTimeline.encode(products))
        }
        try? await settings.set(flag, "1")
    }

    /// Done when it was finished, or when the phone already holds real work (a described business or a provider),
    /// so an existing install never meets the first-run setup.
    fileprivate static func isOnboarded(settings: SqlSettingsRepository, brand: SqlBrandRepository, providers: SqlProviderRepository) async -> Bool {
        if (try? await settings.get(SettingKeys.onboardingDone)) == "1" { return true }
        if (try? await brand.get())?.interviewCompletedAt != nil { return true }
        if let list = try? await providers.providers(), !list.isEmpty { return true }
        return false
    }
}

extension LocalMediaRepository {
    func imageCount() async -> Int {
        var count = 0
        for await all in observeAll() { count = all.filter { $0.kind == .image }.count; break }
        return count
    }
}

/// The picture work of the Kling studio, done with UIKit and AVFoundation on this phone.
struct KlingMediaTools: VideoMediaTools {
    /// Kling takes references from 300 px and between 1:2.5 and 2.5:1; Claude reads pictures best up to about 1568 px.
    static let maxSide: CGFloat = 1536, minSide: CGFloat = 512

    func frames(ofVideoAt path: String, count: Int, upTo seconds: Double) async -> [ImageInput] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let duration = try? await asset.load(.duration), duration.seconds > 0.2 else { return [] }
        let length = seconds > 0.2 ? min(duration.seconds, seconds) : duration.seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 768, height: 768)
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        var out: [ImageInput] = []
        let n = max(count, 1)
        for i in 0..<n {
            // Spread from just after the start to just before the end: the first and the last frame are where problems show most.
            let t = n == 1 ? length / 2 : 0.15 + (length - 0.3) * Double(i) / Double(n - 1)
            if let cg = try? await generator.image(at: CMTime(seconds: max(t, 0), preferredTimescale: 600)).image,
               let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) {
                out.append(ImageInput(mimeType: "image/jpeg", bytes: data))
            }
        }
        return out
    }

    func personReferences(at path: String) throws -> [ImageInput] {
        guard let image = UIImage(contentsOfFile: path), let cg = image.cgImage else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // A full-length figure gets a head-and-shoulders crop from its top; a portrait gets its upper part. The crop is the frontal photo.
        let cropHeight = w / h < 0.6 ? min(h, w * 1.25) : h * 0.6
        let head = cg.cropping(to: CGRect(x: 0, y: 0, width: w, height: cropHeight)) ?? cg
        return [try Self.jpeg(UIImage(cgImage: head)), try Self.jpeg(image)]
    }

    func productReference(at path: String) throws -> ImageInput {
        guard let image = UIImage(contentsOfFile: path) else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        return try Self.jpeg(image)
    }

    /// The same picture when an 8x8 difference hash differs in at most 6 of 64 bits.
    func looksAlike(_ a: Data, _ b: Data) -> Bool {
        guard let x = Self.dHash(a), let y = Self.dHash(b) else { return false }
        return (x ^ y).nonzeroBitCount <= 6
    }

    /// Upright, on a neutral light ground where it was transparent, padded only as far as Kling's 1:2.5 to 2.5:1 asks (never to the video's
    /// shape), between 512 and 1536 px on its long side.
    static func jpeg(_ image: UIImage) throws -> ImageInput {
        let ratio = image.size.width / max(image.size.height, 1)
        var canvas = image.size
        if ratio < 0.42 { canvas.width = image.size.height * 0.42 } else if ratio > 2.4 { canvas.height = image.size.width / 2.4 }
        let long = max(canvas.width, canvas.height)
        let scale = long > maxSide ? maxSide / long : (min(canvas.width, canvas.height) < minSide ? minSide / max(min(canvas.width, canvas.height), 1) : 1)
        let size = CGSize(width: (canvas.width * scale).rounded(), height: (canvas.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.93, alpha: 1).setFill(); context.fill(CGRect(origin: .zero, size: size))
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        guard let data = drawn.jpegData(compressionQuality: 0.9) else { throw AiException(.invalidRequest, Msg.photoUnreadable()) }
        return ImageInput(mimeType: "image/jpeg", bytes: data)
    }

    static func dHash(_ data: Data) -> UInt64? {
        guard let image = UIImage(data: data)?.cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: 9 * 8)
        guard let ctx = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        var hash: UInt64 = 0
        for row in 0..<8 { for col in 0..<8 { hash = hash << 1 | (px[row * 9 + col] > px[row * 9 + col + 1] ? 1 : 0) } }
        return hash
    }
}
