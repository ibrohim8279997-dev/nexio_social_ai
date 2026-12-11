import SwiftUI
import UIKit
import NexioDomain
import NexioStore

/// Moves the whole workspace from one phone to another over a direct, encrypted link. The old phone shows a QR code, the new
/// phone scans it, both show the same six digits, and the new phone's owner agrees before anything on it is replaced.
@MainActor
final class MigrationModel: ObservableObject {
    enum Stage: Equatable { case idle, showingCode, working, finished }
    @Published var stage = Stage.idle
    @Published var qrText: String?
    @Published var phase: MigrationPhase = .connecting
    @Published var matchCode: String?
    @Published var offer: MigrationOffer?
    @Published var report: MigrationReport?
    @Published var error: String?
    @Published var bytesPerSecond: Double = 0

    private var task: Task<Void, Never>?
    private var codeAnswer: CheckedContinuation<Bool, Never>?
    private var offerAnswer: CheckedContinuation<Bool, Never>?
    private var transferStart: (time: Date, sent: Int64)?

    var isSource = true

    func cancel() {
        task?.cancel(); task = nil
        codeAnswer?.resume(returning: false); codeAnswer = nil
        offerAnswer?.resume(returning: false); offerAnswer = nil
        if stage != .finished { stage = .idle }
        matchCode = nil; offer = nil; qrText = nil
    }

    func answerCode(_ match: Bool) { matchCode = nil; codeAnswer?.resume(returning: match); codeAnswer = nil }
    func answerOffer(_ agree: Bool) { offer = nil; offerAnswer?.resume(returning: agree); offerAnswer = nil }

    private func askCode(_ code: String) async -> Bool {
        await withCheckedContinuation { c in codeAnswer = c; matchCode = code }
    }
    private func askOffer(_ o: MigrationOffer) async -> Bool {
        await withCheckedContinuation { c in offerAnswer = c; offer = o }
    }

    private func track(_ p: MigrationPhase) {
        phase = p
        if case .transferring(let sent, _) = p {
            if transferStart == nil || sent == 0 { transferStart = (Date(), sent) }
            if let s = transferStart, sent > s.sent { let dt = Date().timeIntervalSince(s.time); if dt > 0.5 { bytesPerSecond = Double(sent - s.sent) / dt } }
        }
    }

    private func finish(_ result: Result<MigrationReport, Error>) {
        task = nil
        switch result {
        case .success(let r): report = r; error = nil
        case .failure(let e):
            if e is CancellationError { stage = .idle; return }
            report = nil; error = (e as? BackupException)?.message ?? e.localizedDescription
        }
        matchCode = nil; offer = nil; qrText = nil; stage = .finished
    }

    /// The old phone.
    func startSending(app: AppContainer) {
        isSource = true; reset()
        let code = PairingCode.create(now: NexioClock.system.now())
        guard let keys = try? PairingKeys(code) else { return }
        qrText = code.encode(); stage = .showingCode
        let name = UIDevice.current.name
        let service = BackupService(baseDirectory: app.storageDirectory, database: app.db, appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1")
        task = Task {
            let transport = MultipeerTransport.advertise(keys: keys, deviceName: name)
            do {
                let wait = max(Double(code.expiresAt - NexioClock.system.now()) / 1000, 1)
                try await transport.waitConnected(timeout: wait)
                stage = .working; qrText = nil
                let report = try await MigrationSource(service: service, keys: keys, deviceName: name).run(
                    over: transport, confirmCode: { await self.askCode($0) }, progress: { p in Task { @MainActor in self.track(p) } })
                finish(.success(report))
            } catch { transport.disconnect(); finish(.failure(error)) }
        }
    }

    /// The new phone, with the text read from the QR code.
    func startReceiving(app: AppContainer, scanned: String) {
        isSource = false; reset()
        guard !scanned.isEmpty else { return }
        let name = UIDevice.current.name
        let base = app.storageDirectory
        task = Task {
            do {
                let code = try PairingCode.parse(scanned, now: NexioClock.system.now())
                let keys = try PairingKeys(code)
                stage = .working
                let transport = MultipeerTransport.browse(keys: keys, deviceName: name)
                do {
                    try await transport.waitConnected(timeout: 45)
                    let report = try await MigrationDestination(baseDirectory: base, keys: keys, deviceName: name).run(
                        over: transport, confirmCode: { await self.askCode($0) }, confirmReplace: { await self.askOffer($0) },
                        progress: { p in Task { @MainActor in self.track(p) } })
                    finish(.success(report))
                } catch { transport.disconnect(); throw error }
            } catch { finish(.failure(error)) }
        }
    }

    private func reset() { report = nil; error = nil; phase = .connecting; bytesPerSecond = 0; transferStart = nil; matchCode = nil; offer = nil }
}

struct MigrationView: View {
    @EnvironmentObject private var app: AppContainer
    @StateObject private var model = MigrationModel()
    @State private var scanning = false
    @State private var pasted = ""
    @State private var cameraDenied = false

    var body: some View {
        NexioForm {
            switch model.stage {
            case .idle: idleSections
            case .showingCode: codeSection
            case .working: workingSection
            case .finished: resultSection
            }
        }
        .navigationTitle(t("Move to another phone", "Перенос на другой телефон", "Boshqa telefonga ko'chirish")).navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.cancel() }
        .sheet(isPresented: $scanning) { scannerSheet }
        .alert(t("Do the codes match?", "Коды совпадают?", "Kodlar mos keladimi?"), isPresented: Binding(get: { model.matchCode != nil }, set: { _ in })) {
            Button(t("They match", "Совпадают", "Mos keladi")) { model.answerCode(true) }
            Button(t("They differ", "Не совпадают", "Mos kelmaydi"), role: .destructive) { model.answerCode(false) }
        } message: { Text("\(model.matchCode ?? "")\n" + t("Compare this with the code on the other phone. If they differ, do not continue.", "Сравните с кодом на другом телефоне. Если они различаются, не продолжайте.", "Boshqa telefondagi kod bilan solishtiring. Farq qilsa, davom etmang.")) }
        .alert(t("Replace the data on this phone?", "Заменить данные на этом телефоне?", "Shu telefondagi ma'lumotlar almashtirilsinmi?"), isPresented: Binding(get: { model.offer != nil }, set: { _ in })) {
            Button(t("Replace at next launch", "Заменить при следующем запуске", "Keyingi ishga tushirishda almashtirish"), role: .destructive) { model.answerOffer(true) }
            Button(tr("connect_cancel"), role: .cancel) { model.answerOffer(false) }
        } message: {
            let o = model.offer
            Text(t("\(o?.peerName ?? "The other phone") will send \(o?.mediaCount ?? 0) media files (\(ByteCountFormatter.string(fromByteCount: o?.bytes ?? 0, countStyle: .file))). Your current posts, brand profile and media here are replaced; the old data is kept aside until you delete it.",
                   "\(o?.peerName ?? "Другой телефон") отправит медиафайлов: \(o?.mediaCount ?? 0) (\(ByteCountFormatter.string(fromByteCount: o?.bytes ?? 0, countStyle: .file))). Текущие публикации, профиль бренда и медиа здесь будут заменены; старые данные хранятся отдельно, пока вы их не удалите.",
                   "\(o?.peerName ?? "Boshqa telefon") \(o?.mediaCount ?? 0) ta media fayl yuboradi (\(ByteCountFormatter.string(fromByteCount: o?.bytes ?? 0, countStyle: .file))). Bu yerdagi joriy postlar, brend profili va media almashtiriladi; eski ma'lumotlar o'chirmaguningizcha chetda saqlanadi."))
        }
    }

    @ViewBuilder private var idleSections: some View {
        Section {
            Text(t("Sends your posts, brand profile, settings and media straight to your other phone, encrypted, without any server. Keep both phones close, with Wi-Fi and Bluetooth on. Nothing is deleted from this phone. API keys and the Instagram connection do not travel: enter them again on the new phone.",
                   "Отправляет публикации, профиль бренда, настройки и медиа напрямую на другой телефон в зашифрованном виде, без сервера. Держите телефоны рядом, включите Wi-Fi и Bluetooth. С этого телефона ничего не удаляется. Ключи API и подключение Instagram не переносятся: введите их заново на новом телефоне.",
                   "Postlar, brend profili, sozlamalar va media'ni boshqa telefoningizga to'g'ridan-to'g'ri, shifrlangan holda, serversiz yuboradi. Telefonlarni yaqin tuting, Wi-Fi va Bluetooth'ni yoqing. Bu telefondan hech narsa o'chirilmaydi. API kalitlari va Instagram ulanishi ko'chmaydi: yangi telefonda qayta kiriting.")).font(.footnote)
        }
        Section(t("This is the old phone", "Это старый телефон", "Bu eski telefon")) {
            Button { model.startSending(app: app) } label: { Label(t("Show QR code and send", "Показать QR-код и отправить", "QR kodni ko'rsatib yuborish"), systemImage: "qrcode") }
        }
        Section(t("This is the new phone", "Это новый телефон", "Bu yangi telefon")) {
            Button { scanning = true } label: { Label(t("Scan the QR code", "Сканировать QR-код", "QR kodni skanerlash"), systemImage: "qrcode.viewfinder") }
            FormField(label: t("Or paste the code text", "Или вставьте текст кода", "Yoki kod matnini joylang")) { TextField("", text: $pasted).nexioField().textInputAutocapitalization(.never).autocorrectionDisabled() }
            if !pasted.isEmpty { Button(t("Connect", "Подключить", "Ulanish")) { model.startReceiving(app: app, scanned: pasted.trimmingCharacters(in: .whitespacesAndNewlines)); pasted = "" } }
        }
    }

    @ViewBuilder private var codeSection: some View {
        Section {
            if let text = model.qrText, let image = QRCode.image(for: text) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 280).frame(maxWidth: .infinity)
                    .padding(12).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(t("QR code for the new phone to scan", "QR-код для сканирования новым телефоном", "Yangi telefon skanerlashi uchun QR kod"))
                ShareLink(item: text) { Label(t("Share the code text instead", "Отправить текст кода", "Kod matnini yuborish"), systemImage: "square.and.arrow.up") }
            }
            ProgressView().frame(maxWidth: .infinity)
        } header: { Text(t("Scan this on the new phone", "Отсканируйте на новом телефоне", "Buni yangi telefonda skanerlang")) } footer: {
            Text(t("The code works for 10 minutes and only once. It holds a one-time key, nothing else. Waiting for the new phone…", "Код действует 10 минут и только один раз. В нём только одноразовый ключ. Ожидание нового телефона…", "Kod 10 daqiqa va faqat bir marta ishlaydi. Unda faqat bir martalik kalit bor. Yangi telefon kutilmoqda…"))
        }
        Section { Button(tr("connect_cancel"), role: .cancel) { model.cancel() } }
    }

    @ViewBuilder private var workingSection: some View {
        Section {
            switch model.phase {
            case .connecting, .confirmCode: Label(t("Connecting and checking the other phone…", "Подключение и проверка другого телефона…", "Ulanish va boshqa telefonni tekshirish…"), systemImage: "antenna.radiowaves.left.and.right")
            case .preparing(let p): VStack(alignment: .leading) { Text(t("Preparing the encrypted copy…", "Подготовка зашифрованной копии…", "Shifrlangan nusxa tayyorlanmoqda…")); ProgressView(value: p) }
            case .transferring(let sent, let total):
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("Transferring", "Передача", "Uzatilmoqda")).font(.headline)
                    ProgressView(value: Double(sent), total: Double(max(total, 1))).accessibilityLabel(t("Transfer progress", "Ход передачи", "Uzatish jarayoni")).accessibilityValue("\(Int(Double(sent) / Double(max(total, 1)) * 100))%")
                    Text("\(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))").font(.footnote.monospacedDigit())
                    if model.bytesPerSecond > 0 {
                        let left = Double(total - sent) / model.bytesPerSecond
                        Text(t("\(ByteCountFormatter.string(fromByteCount: Int64(model.bytesPerSecond), countStyle: .file))/s, about \(Int(left.rounded(.up))) s left", "\(ByteCountFormatter.string(fromByteCount: Int64(model.bytesPerSecond), countStyle: .file))/с, осталось около \(Int(left.rounded(.up))) с", "\(ByteCountFormatter.string(fromByteCount: Int64(model.bytesPerSecond), countStyle: .file))/s, taxminan \(Int(left.rounded(.up))) s qoldi")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            case .verifying: Label(t("Checking every byte…", "Проверка каждого байта…", "Har bir bayt tekshirilmoqda…"), systemImage: "checkmark.shield")
            case .finishing: Label(t("Finishing…", "Завершение…", "Yakunlanmoqda…"), systemImage: "hourglass")
            }
        }
        Section { Button(t("Cancel transfer", "Отменить перенос", "Ko'chirishni bekor qilish"), role: .destructive) { model.cancel() } }
    }

    @ViewBuilder private var resultSection: some View {
        Section {
            if let r = model.report {
                Label(t("Done", "Готово", "Tayyor"), systemImage: "checkmark.circle.fill").foregroundStyle(Nexio.success).font(.headline)
                Text(r.message)
                Text(t("\(r.fileCount) files, \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)), \(Int(r.seconds.rounded())) s", "Файлов: \(r.fileCount), \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)), \(Int(r.seconds.rounded())) с", "\(r.fileCount) ta fayl, \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)), \(Int(r.seconds.rounded())) s")).font(.footnote).foregroundStyle(.secondary)
            } else if let e = model.error {
                Label(t("Not completed", "Не завершено", "Yakunlanmadi"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Nexio.danger).font(.headline)
                Text(e)
                Text(t("Nothing was changed on either phone. A new attempt needs a new QR code; an interrupted transfer starts again from the beginning.", "Ни на одном телефоне ничего не изменено. Для новой попытки нужен новый QR-код; прерванный перенос начинается заново.", "Hech bir telefonda hech narsa o'zgarmadi. Yangi urinish uchun yangi QR kod kerak; uzilgan ko'chirish boshidan boshlanadi.")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section {
            Button(model.error == nil ? t("Close", "Закрыть", "Yopish") : t("Try again", "Повторить", "Qayta urinish")) { model.cancel() }
        }
    }

    private var scannerSheet: some View {
        NavigationStack {
            ZStack {
                QRScannerView(onCode: { text in scanning = false; model.startReceiving(app: app, scanned: text) }, onDenied: { cameraDenied = true })
                if cameraDenied {
                    Text(t("Camera access was not allowed. You can allow it in iOS Settings, or paste the code text instead.", "Доступ к камере не разрешён. Разрешите его в настройках iOS или вставьте текст кода.", "Kameraga ruxsat berilmadi. iOS sozlamalarida ruxsat bering yoki kod matnini joylang.")).padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)).padding()
                }
            }
            .ignoresSafeArea()
            .navigationTitle(t("Scan the QR code", "Сканировать QR-код", "QR kodni skanerlash")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("connect_cancel")) { scanning = false } } }
        }
    }
}
