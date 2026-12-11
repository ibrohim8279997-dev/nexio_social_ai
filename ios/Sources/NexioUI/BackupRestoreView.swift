import SwiftUI
import UniformTypeIdentifiers
import NexioDomain
import NexioStore

/// Encrypted backup and restore of the whole workspace. Restoring is staged and checked first; the swap happens at the
/// next launch, and the replaced data is kept until the owner deletes it.
struct BackupRestoreView: View {
    @EnvironmentObject private var app: AppContainer
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var progress = 0.0
    @State private var created: URL?
    @State private var summary: BackupSummary?
    @State private var error: String?

    @State private var importing = false
    @State private var restorePassphrase = ""
    @State private var pickedArchive: URL?
    @State private var staged: StagedRestore?
    @State private var confirmReplace = false
    @State private var pending: StagedRestore?
    @State private var outcome: RestoreJournal.Outcome?
    @State private var previousBytes: Int64 = 0

    private var base: URL { app.storageDirectory }
    private var service: BackupService { BackupService(baseDirectory: base, database: app.db, appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") }

    var body: some View {
        NexioForm {
            if let outcome {
                Section(t("Last restore", "Последнее восстановление", "Oxirgi tiklash")) {
                    Text(outcome.ok ? t("Restored: \(outcome.contentCount) posts, \(outcome.mediaCount) media files.", "Восстановлено: публикаций \(outcome.contentCount), медиафайлов \(outcome.mediaCount).", "Tiklandi: \(outcome.contentCount) ta post, \(outcome.mediaCount) ta media fayl.")
                                      : (outcome.message ?? ""))
                        .foregroundStyle(outcome.ok ? Nexio.success : Nexio.danger)
                    if outcome.ok {
                        Text(t("API keys and the Instagram connection are not part of a backup. Enter the keys again in API Manager and reconnect Instagram.",
                               "Ключи API и подключение Instagram не входят в резервную копию. Введите ключи заново в API Manager и снова подключите Instagram.",
                               "API kalitlari va Instagram ulanishi zaxiraga kirmaydi. Kalitlarni API Manager'da qayta kiriting va Instagram'ni qayta ulang.")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(t("Dismiss", "Скрыть", "Yopish")) { RestoreJournal.clearOutcome(baseDirectory: base); self.outcome = nil }
                }
            }
            if previousBytes > 0 {
                Section(t("Replaced data", "Заменённые данные", "Almashtirilgan ma'lumotlar")) {
                    Text(t("The data from before the restore is still on this phone (\(ByteCountFormatter.string(fromByteCount: previousBytes, countStyle: .file))). Delete it once you are sure the restored data is right.",
                           "Данные до восстановления всё ещё на телефоне (\(ByteCountFormatter.string(fromByteCount: previousBytes, countStyle: .file))). Удалите их, когда убедитесь, что восстановленное верно.",
                           "Tiklashdan oldingi ma'lumotlar hali telefonda (\(ByteCountFormatter.string(fromByteCount: previousBytes, countStyle: .file))). Tiklangani to'g'riligiga ishonch hosil qilgach o'chiring.")).font(.footnote)
                    Button(t("Delete previous data", "Удалить прежние данные", "Oldingi ma'lumotlarni o'chirish"), role: .destructive) {
                        RestoreJournal.deletePreviousData(baseDirectory: base); previousBytes = 0
                    }
                }
            }
            if let pending {
                Section(t("Restart needed", "Нужен перезапуск", "Qayta ishga tushirish kerak")) {
                    Text(t("Restore is ready (\(pending.contentCount) posts, \(pending.mediaCount) media files). Close the app completely and open it again to finish.",
                           "Восстановление готово (публикаций \(pending.contentCount), медиафайлов \(pending.mediaCount)). Полностью закройте приложение и откройте снова.",
                           "Tiklash tayyor (\(pending.contentCount) ta post, \(pending.mediaCount) ta media fayl). Tugatish uchun ilovani to'liq yopib, qayta oching.")).font(.footnote)
                    Button(t("Cancel restore", "Отменить восстановление", "Tiklashni bekor qilish"), role: .destructive) { RestoreJournal.cancelPending(baseDirectory: base); self.pending = nil }
                }
            }
            Section(t("Create a backup", "Создать копию", "Zaxira yaratish")) {
                Text(t("The backup holds your posts, brand profile, settings and media files, encrypted with a passphrase. Nobody, including NEXIO LAB, can open it without that passphrase, and it cannot be recovered if you forget it. API keys are never included.",
                       "Копия содержит публикации, профиль бренда, настройки и медиафайлы, зашифрованные парольной фразой. Без неё никто, включая NEXIO LAB, не откроет копию, а забытую фразу восстановить нельзя. Ключи API не включаются.",
                       "Zaxirada postlar, brend profili, sozlamalar va media fayllar parol bilan shifrlangan holda bo'ladi. Parolsiz hech kim, shu jumladan NEXIO LAB ham ocholmaydi; unutilgan parolni tiklab bo'lmaydi. API kalitlari kirmaydi.")).font(.footnote).foregroundStyle(.secondary)
                FormField(label: t("Passphrase (8+ characters)", "Парольная фраза (8+ символов)", "Parol (8+ belgi)")) { SecureField("", text: $passphrase) }
                FormField(label: t("Repeat passphrase", "Повторите фразу", "Parolni takrorlang")) { SecureField("", text: $confirm) }
                Button { create() } label: { Text(t("Create backup", "Создать копию", "Zaxira yaratish")) }
                    .disabled(working || passphrase.count < 8 || passphrase != confirm)
                if working { ProgressView(value: progress).accessibilityLabel(t("Progress", "Прогресс", "Jarayon")).accessibilityValue("\(Int(progress * 100))%") }
                if let summary { Text(t("Backup ready: \(summary.fileCount) files, \(ByteCountFormatter.string(fromByteCount: summary.archiveBytes, countStyle: .file)).", "Копия готова: файлов \(summary.fileCount), \(ByteCountFormatter.string(fromByteCount: summary.archiveBytes, countStyle: .file)).", "Zaxira tayyor: \(summary.fileCount) ta fayl, \(ByteCountFormatter.string(fromByteCount: summary.archiveBytes, countStyle: .file)).")).font(.footnote)
                    if summary.missingMedia > 0 { Text(t("\(summary.missingMedia) media records had no file on this phone and were left out.", "У \(summary.missingMedia) записей медиа нет файла на телефоне, они не включены.", "\(summary.missingMedia) ta media yozuvining fayli telefonda yo'q edi, kiritilmadi.")).font(.footnote).foregroundStyle(Nexio.warning) }
                }
                if let created { ShareLink(item: created) { Label(t("Save or share the backup", "Сохранить или отправить копию", "Zaxirani saqlash yoki yuborish"), systemImage: "square.and.arrow.up") } }
            }
            Section(t("Restore from a backup", "Восстановить из копии", "Zaxiradan tiklash")) {
                Text(t("The file is decrypted and fully checked first. Nothing on this phone changes until you confirm; then the current data is replaced and kept aside.",
                       "Файл сначала расшифровывается и полностью проверяется. Пока вы не подтвердите, на телефоне ничего не меняется; затем текущие данные заменяются и откладываются в сторону.",
                       "Fayl avval shifrdan chiqarilib, to'liq tekshiriladi. Tasdiqlamaguningizcha telefonda hech narsa o'zgarmaydi; keyin joriy ma'lumotlar almashtirilib, chetga saqlanadi.")).font(.footnote).foregroundStyle(.secondary)
                FormField(label: t("Backup passphrase", "Парольная фраза копии", "Zaxira paroli")) { SecureField("", text: $restorePassphrase) }
                Button(t("Choose backup file", "Выбрать файл копии", "Zaxira faylini tanlash")) { importing = true }.disabled(working || restorePassphrase.isEmpty)
                if let staged {
                    Text(t("Checked: \(staged.contentCount) posts, \(staged.mediaCount) media files.", "Проверено: публикаций \(staged.contentCount), медиафайлов \(staged.mediaCount).", "Tekshirildi: \(staged.contentCount) ta post, \(staged.mediaCount) ta media fayl.")).foregroundStyle(Nexio.success)
                    Button(t("Replace my data…", "Заменить мои данные…", "Ma'lumotlarimni almashtirish…"), role: .destructive) { confirmReplace = true }
                }
            }
            Section {
                NavigationLink { MigrationView() } label: { Label(t("Move to another phone", "Перенос на другой телефон", "Boshqa telefonga ko'chirish"), systemImage: "arrow.left.arrow.right") }
            }
            if let error { Section { Text(error).foregroundStyle(Nexio.danger) } }
        }
        .navigationTitle(t("Backup & restore", "Копия и восстановление", "Zaxira va tiklash")).navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { stage(url) } else if case .failure(let e) = result { error = e.localizedDescription }
        }
        .confirmationDialog(t("Replace the data on this phone?", "Заменить данные на этом телефоне?", "Shu telefondagi ma'lumotlar almashtirilsinmi?"), isPresented: $confirmReplace, titleVisibility: .visible) {
            Button(t("Replace at next launch", "Заменить при следующем запуске", "Keyingi ishga tushirishda almashtirish"), role: .destructive) { confirmStaged() }
        } message: {
            Text(t("Your current posts, brand profile and media are replaced by the backup. They are kept aside until you delete them.",
                   "Текущие публикации, профиль бренда и медиа заменяются копией. Они хранятся отдельно, пока вы их не удалите.",
                   "Joriy postlar, brend profili va media zaxira bilan almashtiriladi. O'chirmaguningizcha chetda saqlanadi."))
        }
        .task { refresh() }
    }

    private func refresh() {
        outcome = RestoreJournal.lastOutcome(baseDirectory: base)
        pending = RestoreJournal.pending(baseDirectory: base)
        previousBytes = RestoreJournal.previousDataBytes(baseDirectory: base)
    }

    private func create() {
        working = true; error = nil; summary = nil; created = nil; progress = 0
        let secret = BackupSecret.password(passphrase)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Nexio-\(Int(Date().timeIntervalSince1970)).nexiobk")
        let svc = service
        Task {
            do {
                summary = try await svc.create(secret: secret, to: out) { p in Task { @MainActor in progress = p } }
                created = out; passphrase = ""; confirm = ""
            } catch let e as BackupException { error = e.message } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func stage(_ url: URL) {
        working = true; error = nil; staged = nil
        let secret = BackupSecret.password(restorePassphrase)
        let root = RestoreJournal.stagingRoot(base)
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                // The file is copied off the picker first, so a cloud file is fully downloaded before it is read.
                let local = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString).nexiobk")
                try FileManager.default.copyItem(at: url, to: local)
                defer { try? FileManager.default.removeItem(at: local) }
                RestoreJournal.cancelPending(baseDirectory: base)
                staged = try await Task.detached { try BackupService.stage(archive: local, secret: secret, into: root) }.value
            } catch let e as BackupException { error = e.message } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func confirmStaged() {
        guard let staged else { return }
        do { try RestoreJournal.markReady(staged, baseDirectory: base); pending = staged; self.staged = nil; restorePassphrase = "" }
        catch { self.error = error.localizedDescription }
    }
}
