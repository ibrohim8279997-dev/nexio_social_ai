import SwiftUI
import Photos
import UserNotifications
import NexioDomain
import NexioStore

/// What the app can check about itself on this phone, each line with its real state. It does not certify anything:
/// a line says what was found, or that it cannot be known here.
struct SecurityCenterView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var report: SecurityReport?

    var body: some View {
        List {
          Group {
            if let report {
                Section(t("Providers and keys", "Провайдеры и ключи", "Provayderlar va kalitlar")) {
                    if report.providers.isEmpty { Text(t("No providers connected.", "Провайдеры не подключены.", "Provayderlar ulanmagan.")).foregroundStyle(.secondary) }
                    ForEach(report.providers) { p in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.subheadline.weight(.medium))
                                Text(p.https ? "HTTPS" : t("Not HTTPS", "Не HTTPS", "HTTPS emas")).font(.caption).foregroundStyle(p.https ? Color.secondary : Nexio.danger)
                            }
                            Spacer()
                            Chip(text: p.hasKey ? t("Key in Keychain", "Ключ в Keychain", "Kalit Keychain'da") : t("No key", "Нет ключа", "Kalit yo'q"), color: p.hasKey ? Nexio.success : Color.secondary)
                        }.accessibilityElement(children: .combine)
                    }
                    Text(t("Keys are never shown here. A key held on a phone can still be taken from a compromised or jailbroken device, so use keys with spending limits.",
                           "Ключи здесь никогда не показываются. Ключ на телефоне всё же можно извлечь с взломанного устройства, поэтому используйте ключи с лимитами расходов.",
                           "Kalitlar bu yerda hech qachon ko'rsatilmaydi. Telefondagi kalitni buzilgan yoki jailbreak qilingan qurilmadan olish mumkin, shuning uchun xarajat limitli kalitlardan foydalaning.")).font(.footnote).foregroundStyle(.secondary)
                }
                Section(t("Storage", "Хранилище", "Xotira")) {
                    row(t("Data protection", "Защита данных", "Ma'lumotlar himoyasi"), report.protection)
                    row(t("Media in iCloud backups", "Медиа в копиях iCloud", "iCloud zaxirasidagi media"), report.mediaExcludedFromBackup ? t("Excluded", "Исключены", "Kiritilmaydi") : t("Included", "Включены", "Kiritiladi"))
                    row(t("Privacy manifest", "Манифест конфиденциальности", "Maxfiylik manifesti"), report.hasPrivacyManifest ? t("In the app", "В приложении", "Ilovada") : t("Missing", "Отсутствует", "Yo'q"))
                    Text(t("Files use the “complete until first user authentication” class: encrypted by iOS, readable after the first unlock so scheduled work can run.",
                           "Файлы используют класс «полная защита до первой аутентификации»: iOS шифрует их, после первой разблокировки они доступны, чтобы работали запланированные задачи.",
                           "Fayllar «birinchi autentifikatsiyagacha to'liq himoya» sinfidan foydalanadi: iOS shifrlaydi, birinchi qulfdan chiqarishdan keyin rejalashtirilgan ishlar ishlashi uchun o'qiladi.")).font(.footnote).foregroundStyle(.secondary)
                }
                Section(t("Permissions", "Разрешения", "Ruxsatlar")) {
                    row(t("Notifications", "Уведомления", "Bildirishnomalar"), report.notifications)
                    row(t("Photos", "Фото", "Rasmlar"), report.photos)
                    Text(t("Photos are added through the system picker, which needs no library permission. The camera and local network are asked for only when you start a phone-to-phone transfer, and the microphone only when you record your voice for a video. The app does not request location or contacts.",
                           "Фото добавляются через системный выбор, которому не нужно разрешение на медиатеку. Камера и локальная сеть запрашиваются только при переносе между телефонами, микрофон — только когда вы записываете голос для видео. Приложение не запрашивает геолокацию и контакты.",
                           "Rasmlar tizim tanlagichi orqali qo'shiladi, unga galereya ruxsati kerak emas. Kamera va mahalliy tarmoq faqat telefondan telefonga ko'chirishni boshlaganingizda, mikrofon esa video uchun ovozingizni yozganingizda so'raladi. Ilova joylashuv va kontaktlarni so'ramaydi.")).font(.footnote).foregroundStyle(.secondary)
                }
                Section(t("Backup and migration", "Резервные копии и перенос", "Zaxira va ko'chirish")) {
                    row(t("Encrypted backup", "Зашифрованная копия", "Shifrlangan zaxira"), t("Available (AES-256-GCM)", "Доступно (AES-256-GCM)", "Mavjud (AES-256-GCM)"))
                    row(t("Phone-to-phone transfer", "Перенос между телефонами", "Telefondan telefonga ko'chirish"), t("Available", "Доступно", "Mavjud"))
                    Text(t("Backups are encrypted with your passphrase and checked fully before a restore changes anything; the replaced data is kept until you delete it. Transfer goes straight between the two phones with a one-time QR key, a matching code on both screens and your approval on the new phone. Neither is certified by anyone; both are tested in the app's automated tests, and have not been run on two physical phones yet.",
                           "Копии шифруются вашей парольной фразой и полностью проверяются, прежде чем восстановление что-то изменит; заменённые данные хранятся, пока вы их не удалите. Перенос идёт напрямую между телефонами по одноразовому QR-ключу, с совпадающим кодом на обоих экранах и вашим согласием на новом телефоне. Ни то ни другое никем не сертифицировано; оба проверены автотестами приложения и ещё не запускались на двух реальных телефонах.",
                           "Zaxiralar parolingiz bilan shifrlanadi va tiklash biror narsani o'zgartirishdan oldin to'liq tekshiriladi; almashtirilgan ma'lumotlar o'chirmaguningizcha saqlanadi. Ko'chirish ikki telefon o'rtasida to'g'ridan-to'g'ri, bir martalik QR kalit, ikkala ekrandagi mos kod va yangi telefondagi roziligingiz bilan bo'ladi. Ikkalasi ham hech kim tomonidan sertifikatlanmagan; ilovaning avtomatik testlarida tekshirilgan, hali ikkita haqiqiy telefonda sinalmagan.")).font(.footnote).foregroundStyle(.secondary)
                }
                Section(t("By design", "По замыслу", "Dizayn bo'yicha")) {
                    ForEach(designPoints, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.subheadline) }
                }
                Section(t("Automated tests", "Автотесты", "Avtomatik testlar")) {
                    Text(t("Test results are not stored inside the app. They are run in Xcode and written up in the verification reports in the project’s docs folder.",
                           "Результаты тестов не хранятся в приложении. Их запускают в Xcode и описывают в отчётах о проверке в папке docs проекта.",
                           "Test natijalari ilova ichida saqlanmaydi. Ular Xcode'da ishga tushiriladi va loyiha docs papkasidagi tekshiruv hisobotlarida yoziladi.")).font(.footnote).foregroundStyle(.secondary)
                }
            } else { ProgressView() }
          }.listRowBackground(Nexio.card(scheme))
        }
        .scrollContentBackground(.hidden)
        .background(Nexio.background(scheme))
        .navigationTitle(tr("shell_section_security"))
        .task { report = await SecurityReport.gather(app) }
    }

    private var designPoints: [String] {
        [t("Instagram passwords are never asked for or stored.", "Пароли Instagram никогда не запрашиваются и не хранятся.", "Instagram parollari hech qachon so'ralmaydi va saqlanmaydi."),
         t("Nothing is published without your approval.", "Ничего не публикуется без вашего одобрения.", "Sizning tasdig'ingizsiz hech narsa e'lon qilinmaydi."),
         t("Provider addresses must be HTTPS; certificate checks are never turned off.", "Адреса провайдеров должны быть HTTPS; проверка сертификатов не отключается.", "Provayder manzillari HTTPS bo'lishi shart; sertifikat tekshiruvi hech qachon o'chirilmaydi."),
         t("Keys and tokens are kept out of logs and the database.", "Ключи и токены не попадают в журналы и базу данных.", "Kalit va tokenlar jurnallar va bazaga tushmaydi.")]
    }

    private func row(_ label: String, _ value: String) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(label).font(.subheadline)
            Spacer(minLength: 8)
            Text(value).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }.accessibilityElement(children: .combine)
    }
}

struct SecurityReport {
    struct ProviderLine: Identifiable { let id: Int64; let name: String; let https: Bool; let hasKey: Bool }
    var providers: [ProviderLine]
    var protection: String
    var mediaExcludedFromBackup: Bool
    var hasPrivacyManifest: Bool
    var notifications: String
    var photos: String

    @MainActor
    static func gather(_ app: AppContainer) async -> SecurityReport {
        var lines: [ProviderLine] = []
        for p in (try? await app.providers.providers()) ?? [] {
            let key = (try? await app.credentials.has(CredentialAlias.provider(p.id))) ?? false
            lines.append(ProviderLine(id: p.id, name: p.name, https: p.baseUrl.lowercased().hasPrefix("https://"), hasKey: key))
        }
        let level = DataProtection.level(of: app.storageDirectory)
        let protection: String = level == nil
            ? t("Set by the app; this device does not report it", "Задаётся приложением; устройство не сообщает класс", "Ilova belgilagan; qurilma xabar bermaydi")
            : (level == DataProtection.level ? t("Complete until first user authentication", "Полная до первой аутентификации", "Birinchi autentifikatsiyagacha to'liq") : String(describing: level!))
        let media = app.storageDirectory.appendingPathComponent("media")
        let excluded = (try? media.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup ?? false
        let manifest = Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy") != nil
        let notif = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return SecurityReport(providers: lines, protection: protection, mediaExcludedFromBackup: excluded, hasPrivacyManifest: manifest,
                              notifications: name(of: notif), photos: name(of: photos))
    }

    private static func name(of s: UNAuthorizationStatus) -> String {
        switch s {
        case .authorized, .provisional, .ephemeral: t("Allowed", "Разрешены", "Ruxsat berilgan")
        case .denied: t("Denied in iOS Settings", "Запрещены в настройках iOS", "iOS sozlamalarida taqiqlangan")
        default: t("Not asked yet", "Ещё не запрашивались", "Hali so'ralmagan")
        }
    }

    private static func name(of s: PHAuthorizationStatus) -> String {
        switch s {
        case .authorized: t("Full access", "Полный доступ", "To'liq kirish")
        case .limited: t("Limited access", "Ограниченный доступ", "Cheklangan kirish")
        case .denied, .restricted: t("Denied", "Запрещён", "Taqiqlangan")
        default: t("Not requested (system picker used)", "Не запрашивался (системный выбор)", "So'ralmagan (tizim tanlagichi ishlatiladi)")
        }
    }
}
