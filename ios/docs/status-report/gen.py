"""Builds the TZ-vs-project comparison as HTML. Usage: python3 -I gen.py out.html  (then render_pdf.swift makes the PDF).
Edit the rows below when the project changes; the counts at the top are computed from them."""
import sys, html

B, Q, Y = "Bor", "Qisman", "Yo'q"
UPDATED = "12.11.2026"

sections = [
("1. Asosiy ekranlar (spetsifikatsiya 4-bo'lim, A-Q)", [
 ("A. Onboarding (splash, welcome, workspace, maxfiylik, resume)", B,
  "Splash (logo, 0.9 s), welcome (ma'lumot lokal, internet kerakligi), ish maydoni (ism + biznes nomi; biznes nomi Brand Profile'ga tushadi), maxfiylik va ruxsatlar tushuntirishi, tayyor. Qadam har o'tishda saqlanadi: ilova majburan yopilib qayta ochilganda shu qadamdan davom etishi simulyatorda ko'rildi; to'liq oqim oxirigacha o'tildi.",
  "Provayder va intervyu uchun alohida kartalar (Bosh sahifada). Bildirishnoma ruxsati Sozlamalarda, yoqilganda so'raladi."),
 ("B. Home / Dashboard", B,
  "DashboardView: salomlashuv (ish maydoni nomi bilan), Main Agent holati, shu oydagi kontent holat sonlari, byudjet progressi, yaratilgan rasm/video, kutilayotgan nashrlar, tezkor amallar, faollik; Settings sarlavhadan. Simulyatorda iPhone va iPad'da ko'rildi.",
  "'Instagram'ni ulash' tezkor amali Instagram Manager'ni ochadi; haqiqiy akkaunt bilan sinalmagan."),
 ("C. AI Agents (Main + 6 mutaxassis)", B,
  "Main Agent kartasi (bajarish, bekor qilish), tasdiqlash/rad etish bo'limi, har agent: vazifa, model, imkoniyatlar, shu oydagi sarf, sozlamalar; faollik jurnali ekrani; holat nomlari (navbatda, bajarilmoqda, tasdiq kutilmoqda, bajarilgan, xato).",
  "Haqiqiy AI chaqiruvi bilan ishga tushirilmagan. Bekor qilish faqat shu ekrandan boshlangan vazifa uchun ishlaydi."),
 ("D. Oylik biznes intervyu", B,
  "Qadamma-qadam intervyu (har qadamda saqlanadi, to'xtagan joydan davom etadi), majburiy/ixtiyoriy belgilari, oylik 'nima o'zgardi?' tekshiruvi.",
  "Savollar ro'yxatida video uslublari/davomiyligi, mavjud foto/videolar va ruxsatlari, bitta videoga maksimal xarajat yo'q."),
 ("E. Brand Profile", B,
  "Barcha maydonlar tahriri, logo (PhotosPicker), tahrir tarixi (o'zgargan maydon nomlari), 'agentlar nimani o'qiydi' ko'rinishi.",
  "Vizual referenslar va boshqa brend aktivlarini yuklash yo'q."),
 ("F. Content Calendar (oy/hafta/agenda)", B,
  "Oy (nuqtalar bilan), hafta va agenda ko'rinishlari, holat filtri, kartalar (thumbnail, format, sana, holat, agent), yangi post, AI bilan qoralama va AI bilan oyni rejalash (pullik tasdiq bilan), kontekst menyusi orqali ko'chirish, sanasiz postlar bo'limi. Simulyatorda oy ko'rinishi va post yaratish ko'rildi.",
  "Platforma filtri yo'q (postda platforma maydoni yo'q, faqat Instagram). Surib ko'chirish (drag) yo'q. Mahalliy eslatmalar rejalashtiriladi (testlar bor), lekin iOS aniq vaqtda ishga tushirishni kafolatlamaydi. AI chaqiruvlari haqiqiy kalit bilan sinalmagan."),
 ("G. Content Detail", B,
  "Sarlavha, 'post nimani ko'rsatadi', sarlavha (CTA bilan), hashtaglar (hisoblagich), format, media tanlash (karusel uchun 2-10 rasm tartib bilan), sana, tasdiqlash, ilovada rejalashtirish ('Instagram hali qabul qilmagan' deb yozilgan), bekor qilish, nusxa olish, o'chirish (tasdiq bilan), tarix, 'AI bilan yana bir variant'. Tasdiqlangan postni o'zgartirish uni qayta tekshiruvga qaytaradi. Simulyatorda yaratish, tasdiqlash va mediasiz rejalashtirishning rad etilishi ko'rildi.",
  "Skript/hook/sahna/CTA alohida maydon emas (ma'lumotlar modelida description va caption bor). Har post uchun AI generatsiya tarixi saqlanmaydi (faqat faoliyat jurnali). Pullik ishdan oldin narx taxmini yo'q (provayder narxni oldindan bermaydi), faqat shu oydagi sarf ko'rsatiladi."),
 ("H. Video Studio (AI video + Photo-to-Video)", B, "VideoStudioView: loyihalar ro'yxati, PhotosPicker, musiqa tanlash, ovoz balandligi, AI video (provayder orqali) va telefonda yig'iladigan fotodan video; VideoPipeline testlari bor. Asl media o'zgarmaydi.", "Haqiqiy AI video provayder kaliti bilan sinalmagan. Simulyatorda hamma yo'l qo'lda aylanib chiqilmagan."),
 ("I. Video Editor / Export", B, "AVFoundation renderer (H.264, AVMutableComposition, AVAssetExportSession), eksport va galereyaga saqlash. Har rasm uchun o'z vaqti (0.5 s qadam; tartib o'zgarsa vaqt rasm bilan qoladi), jami davomiylik shu vaqtlardan hisoblanadi, 10 tagacha matn qatlami (tepa/o'rta/past, boshlanish va tugash vaqti), ovoz balandliklari; testlar haqiqiy kodlashni bajaradi va kadr piksellarini tekshiradi.", "Faqat fotodan video yig'iladi: tayyor video klipni kesish yo'q. Yangi tahrir ekrani simulyatorda qo'lda aylanib chiqilmagan; past xotira holati alohida tekshirilmagan."),
 ("J. Media Library", B,
  "Tizim Photos tanlagichi (galereyaga ruxsat so'ramaydi) va Files orqali import, to'r/ro'yxat, filtr (Hammasi/Rasmlar/Videolar/Yaratilgan), qidiruv, tafsilot (hajm, sana, o'lcham, davomiylik, manba, SHA-256), ishlatilish havolalari, xavfsiz o'chirish (havolalar tozalanadi, tasdiqlangan postlar tekshiruvga qaytadi; testlar bor), HEIC -> JPEG, asl fayl o'zgarmaydi. Bo'sh holat simulyatorda ko'rildi.",
  "Albomlar/papkalar va teglar yo'q. Haqiqiy suratlar bilan ekranda sinalmagan (faqat mantiq testlari)."),
 ("K. Instagram Manager", B, "InstagramManagerView: akkauntni ulash, token yangilash, uzish, nashr oldi ko'rinishi va tarix; nashr faqat rasmiy Meta API orqali va faqat egasi tasdiqlagandan keyin. Parol so'ralmaydi.", "Haqiqiy professional akkaunt va Meta ilovasi bilan sinalmagan (blocked)."),
 ("L. Analytics / Insights", B, "InsightsView: Swift Charts, faqat saqlangan haqiqiy metrikalar, 'mavjud emas' holatlari; hisoblash testlari bor.", "Haqiqiy Meta insights bilan sinalmagan; tavsiyalar mantig'i cheklangan."),
 ("M. AI Expenses", B,
  "Kun/hafta/oy/yil, jami, 'provayderdan' va 'taxminiy' alohida, tokenlar, rasm/video soni, o'rtacha narx, provayder/model/agent taqsimoti, byudjet va ogohlantirish chegarasi, har so'rovdagi narx snapshoti; ko'rsatish valyutasi (USD, EUR, GBP, RUB, UZS, KZT, TRY, AED): kurs qo'lda kiritiladi, manba ('qo'lda') va sana ko'rsatiladi, kurs avtomatik olinmaydi.",
  "Xarajatlar doim USD'da yoziladi (valyuta faqat ko'rinishni o'zgartiradi). Real vaqt kurslari yo'q (ataylab)."),
 ("N. API Manager", B,
  "Provayder qo'shish/o'chirish, kalitni niqoblash, kalitni tasdiq bilan o'chirish, ulanishni tekshirish, model tanlash, yoqish/o'chirish, asosiy va zaxira tartibi. Model nomlari provayder ro'yxatidan olinadi, narxni foydalanuvchi kiritadi; kodda qattiq yozilgani yo'q.",
  "Provayderlarning rasmiy hujjatlari tekshirilmadi. Haqiqiy kalit bilan sinalmagan."),
 ("O. Settings", B,
  "Egasi ismi, Brand Profile/API/Expenses/Media/Security havolalari, bildirishnomalar (ruxsat faqat yoqilganda so'raladi), pullik ishlardan oldin so'rash, mavzu va til (en/ru/uz), xotira ko'rsatkichi, versiya, maxfiylik matni, litsenziyalar.",
  "Data & Migration zaxira/tiklash ekranini ochadi; telefondan telefonga ko'chirish hali yo'q."),
 ("P. Data & Migration (ko'chirish + zaxira)", B, "BackupRestoreView: parol bilan shifrlangan zaxira, tekshirib tiklash, almashtirish tasdig'i, eski ma'lumotni saqlash. MigrationView: eski telefonda QR kod (faqat sessiya, bir martalik kalit, muddat), yangisida kamera bilan skanerlash yoki matn joylash, MultipeerConnectivity (Apple shifrlashi majburiy + QR kalitdan HMAC isboti), ikkala ekranda bir xil 6 xonali kod, yangi telefon egasining roziligi, shifrlangan uzatish, SHA-256 tekshiruvi, tezlik/qolgan vaqt/bekor qilish/qayta urinish, yakuniy hisobot. Protokol xotiradagi aloqada to'liq testlangan (14 test).", "Multipeer radiosi va kamera bilan skanerlash ikkita haqiqiy telefonda ishga tushirilmagan (simulyatorda ikki qurilma bilan sinab bo'lmaydi). Uzilgan uzatish davom ettirilmaydi: yangi QR kod bilan boshidan boshlanadi (sendResource cheklovi). Ekranlar katta matnda ko'rib chiqildi, topilgan kamchiliklar tuzatildi, lekin tuzatishlar qayta ko'zdan kechirilmagan."),
 ("Q. Security Center", B,
  "Haqiqiy holat: provayderlar va kalit Keychain'dami (kalit ko'rsatilmaydi), HTTPS, ma'lumotlar himoyasi sinfi, iCloud zaxirasidan chiqarilgan media, privacy manifest bor-yo'qligi, ruxsatlar holati (bildirishnoma, Photos), 'dizayn bo'yicha' kafolatlar; 'sertifikatlangan' belgisi yo'q. Simulyatorda ochib ko'rildi.",
  "Zaxira va ko'chirish 'mavjud' deydi va hech kim tomonidan sertifikatlanmaganini ochiq aytadi. Test natijalari ilova ichida emas (hisobotlarda bo'ladi)."),
]),
("2. Navigatsiya va dizayn-tizim (spetsifikatsiya 4, 7-bo'limlar)", [
 ("Asosiy tab bar: Home, Agents, Calendar, Studio, Insights", B, "RootView: aynan 5 ta tab; Settings Home sarlavhasidan ochiladi; tab bar ikkinchi fonda.", "-"),
 ("Standart ko'rinish: dark navy", B, "Standart tema 'dark'; #071426 fon, #0B1B31 ikkinchi fon, #102746 karta; light va system tanlash mumkin; ishga tushirish ekrani ham to'q ko'k.", "-"),
 ("Rang palitrasi", B, "Qorong'i rejim: primary #1677FF, accent #29B6FF, success #25D695, warning #FFB547, ikkilamchi matn #91A4BC (xato rangi #FF6B76 ga ochiltirildi). Yorug' rejim: AA kontrast uchun to'qroq variantlar.", "-"),
 ("Qayta ishlatiladigan komponentlar", B, "Card, Chip, ErrorBanner, Live, NexioForm, AdaptiveStack, tugma uslubi, maydon uslubi.", "-"),
 ("Lokalizatsiya", B, "en, ru va uz. O'zbekcha: interfeys, API Manager, agent nomlari, holatlar, brend savollari va agentlarning barcha 170 jumlasi (MsgUz.swift); har jumla uchun format belgilari ingliz matni bilan mosligi testda tekshiriladi.", "Hali iOS'da yo'q ekranlarning Android matnlari (~400 kalit) inglizcha ko'rsatiladi."),
 ("Dynamic Type / VoiceOver / yorug' rejim", Q,
  "Kontrast hisoblab tuzatildi (yorug' rejimda 4.5:1). Eng katta matn o'lchamida (accessibility XXXL) qo'l bilan Sozlamalar, Zaxira, Ko'chirish, Video Studio, Instagram Manager va Insights ham qorong'i, ham yorug' rejimda ko'rib chiqildi: crash yo'q; topilgan kamchiliklar (kesilgan katta sarlavhalar, mayda va xira maydon yorliqlari, 'Approv/ed' kabi uzilgan chip) tuzatildi: sarlavhalar inline, maydonlar tepasida doimiy yorliq, qatorlar AdaptiveStack.",
  "VoiceOver bilan haqiqatan tinglab ko'rilmagan (faqat yorliqlar hierarchy'da); tuzatishlar qayta ko'zdan kechirilmagan; rasm vaqti stepperlari katta matnda ko'rilmadi (Media kutubxonasi bo'sh edi); Kalendar, Media va Security katta o'lchamda tekshirilmagan."),
 ("Ilova ikonkasi", B, "icon-1024.png: elektr ko'k/cyan lentali 'N', to'q ko'k fon, matnsiz; alfa yo'q, burchaklar to'liq kvadrat (oldindan yumaloqlangani tuzatildi).", "Kichik o'lchamlarda ko'rinishi tekshirilmagan."),
]),
("3. Arxitektura va ma'lumotlar (spetsifikatsiya 3, 6, 8-bo'limlar)", [
 ("SwiftUI, Swift 6, iOS 17+", B, "Package.swift: iOS 17, macOS 14; target IPHONEOS_DEPLOYMENT_TARGET 17.0; Swift 6.0, strict concurrency.", "-"),
 ("Qatlamlar (presentation/domain/data)", B, "NexioUI, NexioDomain, NexioData, NexioStore; AppContainer.", "Alohida ViewModel'lar yo'q; holat AppContainer va Live orqali."),
 ("Lokal saqlash, migratsiyalar", B, "GRDB 7.9+ / SQLite, Android Room sxemasi v2, repozitoriylar; ma'lumot fayl qayta ochilganda saqlanishi testda tekshirilgan.", "SwiftData emas. Talab qilingan 20 ta entityning to'liq mosligi tekshirilmagan."),
 ("Keychain (kalit va tokenlar)", B, "KeychainCredentialStore: AfterFirstUnlockThisDeviceOnly. 8 ta test simulyatorda ilova ichida o'tdi.", "Haqiqiy qurilmada sinalmagan."),
 ("Media fayllarini himoyalash (Data Protection)", B, "DataProtection: 'birinchi qulfdan chiqarishgacha to'liq' sinfi baza papkasiga, baza fayllariga, media papkasiga va har yangi media faylga qo'yiladi.", "Simulyator sinfni xabar qilmaydi, shuning uchun qurilmada tasdiqlanmagan; test faqat qo'yilganini (xabar qilinsa) tekshiradi."),
 ("Swift Concurrency", B, "async/await, AsyncStream (Live), Sendable turlar.", "-"),
]),
("4. AI va agentlar (spetsifikatsiya 5-bo'lim)", [
 ("Provayder abstraksiyasi", B, "Anthropic, OpenAI, Groq (OpenAI-mos), AiClient/AiGateway.", "Haqiqiy kalit bilan sinalmagan."),
 ("Routing, retry, fallback, byudjet to'xtatish, ledger", B, "AiGateway; 8 ta test skriptlangan provayder bilan (retry, fallback, byudjet to'xtatish, narxsiz model, kalit yo'q).", "-"),
 ("Agent engine, sifat nazorati sikli, tsikldan himoya", B, "AgentEngine, AgentPrompts.", "Ilova ichida end-to-end va testlarda sinalmagan."),
 ("Tasdiqlash (nashr va qimmat amallar oldidan)", B, "Tasdiq kutayotgan vazifalar, tasdiqlash/rad etish; Sozlamalarda 'Pullik agent ishlaridan oldin so'rash' (standart yoqilgan): Agents, kalendar va kontent tafsilotida ishga tushirishdan oldin shu oydagi sarf va byudjet ko'rsatiladi; nashr uchun domen qoidasi: faqat tasdiqlangan post e'lon qilinadi.", "Narx ish tugamasdan oldin noma'lum, shuning uchun taxmin ko'rsatilmaydi. Nashr oldidan tasdiq ekrani Instagram Manager bilan birga qilinadi."),
 ("Model ID va narxlarni rasmiy hujjatdan tekshirish", Q, "Endpointlar rasmiy hujjatlar bilan solishtirildi (docs/provider-verification.md); kodda model nomi va narx qattiq yozilmagan.", "Haqiqiy kalit bilan chaqiruv qilinmagan; model nomlari va narxlar foydalanuvchi/provayder ro'yxatidan."),
]),
("5. Instagram, video, analitika (spetsifikatsiya 4H-L)", [
 ("Instagram Graph API adapteri", B, "GraphInstagramApi.", "Haqiqiy professional akkaunt bilan sinalmagan."),
 ("Nashr holat mashinasi, dublikatdan himoya", B, "InstagramPublisher: noaniq natijada to'xtaydi; InstagramTests (soxta API bilan).", "Haqiqiy Meta bilan sinalmagan."),
 ("Ommaviy URL uchun media hosting", B, "S3MediaHost (SigV4).", "Haqiqiy bucket bilan sinalmagan."),
 ("Meta OAuth (ASWebAuthenticationSession)", B, "InstagramAuth/InstagramConnector: state tekshiruvi, qisqa va uzoq muddatli token, yangilash; testlar soxta server bilan.", "Haqiqiy Meta ilovasi bilan sinalmagan (blocked)."),
 ("Photo-to-Video (AVFoundation renderer)", B, "AVFoundationVideoRenderer + VideoStudioView; haqiqiy kodlash testlari o'tdi.", "Haqiqiy qurilmada va uzun loyihalarda sinalmagan."),
 ("Tashqi AI video provayder adapteri", B, "VideoPipeline ish identifikatorini saqlaydi.", "Haqiqiy kalit bilan sinalmagan."),
 ("Ovoz yozish va o'z ovozingizni ovozli izoh qilish", B, "Video Studio'da ilova ichida yozish (mikrofon faqat 'Yozish' bosilganda so'raladi), eshitish, qayta yozish; yozuv aynan o'zgarishsiz ovozli izoh bo'ladi.", "Haqiqiy qurilmada mikrofon bilan sinalmagan (testlar logikani qamraydi, yozishning o'zi emas)."),
 ("Ovoz klon (ElevenLabs)", Q, "Provayder turi ElevenLabs: modellar ro'yxati, ovoz yaratish (o'z yozuvingizdan, 'ovoz meniki' tasdig'i bilan), matnni klon ovozda o'qish, klonni o'chirish (ElevenLabs'dan ham). Klon ovoz identifikatori boshqa provayderga yuborilmaydi (marshrut ElevenLabs'ga bog'langan). So'rovlar rasmiy hujjat bilan solishtirildi; 12 test soxta serverda.", "Haqiqiy ElevenLabs kaliti bilan hech qachon sinalmagan (blocked): javob formati, tarif cheklovlari, ruxsat talablari farq qilishi mumkin. Pullik (Starter tarifi)."),
 ("AI musiqa tavsiyasi", B, "Treklar shu telefonda o'lchanadi (uzunlik, temp, balandlik), agent faqat raqamlar va nomlar bo'yicha tanlaydi va 'eshitmayman' deb aytadi; faqat taklif qilingan trek qabul qilinadi. Temp aniqligi sintetik signalda ±4 BPM testlangan.", "Claude audio qabul qilmaydi, shuning uchun 'tinglab tanlash' yo'q. Haqiqiy kalit va haqiqiy treklar bilan sinalmagan."),
 ("AI video studiyasi (sahna-sahna)", B, "Video agenti ssenariyni sahnalarga bo'ladi, har sahna uchun alohida klip generatsiya (provayder orqali), xato sahnada saqlanadi va qayta uriniladi, klipllar shu telefonda ovoz, musiqa va matn bilan birlashtiriladi (aspect-fill, 10 ta test haqiqiy kodlash bilan). Har pullik qadam oldidan tasdiq va taxminiy narx.", "Haqiqiy video provayder bilan sinalmagan (blocked); klipllar orasida uslub barqarorligini provayder belgilaydi; birlashtirish ekrani qo'lda aylanib chiqilmagan."),
 ("AI rejissyor: Claude montajni vositalar (tool use) orqali boshqaradi", B, "Anthropic (tool_use) uchun vosita chaqiruvi yozilgan. AI sahna qo'shish/o'zgartirish/ko'chirish/o'chirish, matn qatlami, sarlavha, ovozli izoh matni, musiqa tanlash (faqat o'z kutubxonasidan), balandliklarni vositalar orqali tahrirlaydi; har argument tekshiriladi, xato AI'ga qaytariladi. Klip yaratish va birlashtirishni faqat so'raydi (taklif), qaror egasida; bitta tugma bilan hamma o'zgarish bekor qilinadi. Qadamlar chegaralangan (8 raund, 30 chaqiruv). 31 test.", "Haqiqiy Claude kaliti bilan sinalmagan (blocked). MCP serveri emas: vositalar ilova ichida, MCP'ga ehtiyoj yo'q (Claude'ning MCP konnektori ochiq internetdagi server talab qiladi)."),
 ("CapCut / Canva va boshqa ilovalarga uzatish", Q, "Tayyor videoni iOS 'Ulashish' menyusi orqali istalgan ilovaga yuborish (CapCut, Canva, ...).", "CapCut'ning loyihani import qiluvchi ochiq API'si yo'q; Canva Connect API (OAuth, dasturchi hisobi bilan) qilinmagan."),
 ("Analitika ma'lumotlarini olish va ko'rsatish", B, "Meta insights olish, snapshotlar saqlash, grafiklar.", "Haqiqiy akkaunt bilan sinalmagan."),
]),
("6. Zaxira, ko'chirish, maxfiylik (spetsifikatsiya 8, P bo'limlar)", [
 ("Shifrlangan zaxira kriptografiyasi", B, "BackupCrypto: AES-256-GCM (STREAM), PBKDF2; testlar: bo'laklar chegarasi, noto'g'ri parol, har qanday o'zgargan bayt, qisqartirilgan fayl, parol faylda yo'qligi.", "Xavfsizlik jihatdan alohida ko'rib chiqish tavsiya etiladi."),
 ("Pairing kodi, arxiv yo'li tekshiruvi, manifest turlari", B, "BackupCrypto.swift; testlar: traversal va g'alati nomlar, QR faqat sessiya/kalit/muddat, muddati o'tgan va buzilgan kodlar. Test symlink orqali tashqariga chiqish teshigini topdi va tuzatildi.", "Multipeer oqimi kodda bor; ikkita qurilmada sinalmagan."),
 ("BackupService (snapshot, ZIP, restore journal)", B, "O'z ZIP o'quvchi/yozuvchisi (Python zipfile va unzip bilan tekshirilgan), VACUUM INTO snapshot, manifest + SHA-256, staging, bazani tekshirish, almashtirish va xatoda qaytarish; 24 + 13 ta test.", "Qurilmada va katta hajmda sinalmagan; xavfsizlik bo'yicha alohida ko'rib chiqish tavsiya etiladi."),
 ("QR bilan juftlash + Multipeer ko'chirish", Q, "Kod yozilgan: QR yaratish/skanerlash, juftlash kaliti, tasdiq kodi, shifrlangan uzatish, SHA-256, rozilik, Info.plist matnlari (NSLocalNetworkUsageDescription, NSBonjourServices, NSCameraUsageDescription). Protokol testlari o'tdi.", "Faqat ikkita haqiqiy telefonda tekshiriladi (blocked): radio, kamera, mahalliy tarmoq ruxsati. Davom ettirish yo'q."),
 ("Privacy manifest (PrivacyInfo.xcprivacy)", B, "Ilova uchun PrivacyInfo.xcprivacy qo'shildi va ilova to'plamida bor: kuzatuv yo'q; UserDefaults (CA92.1), disk joyi (85F4.1), fayl vaqt belgilari (C617.1).", "Sizning qaroringiz: AI provayderlarga yuboriladigan kontent App Store maxfiylik javoblarida 'yig'ilgan ma'lumot'mi. Sabab kodlarini App Store Connect tekshiruvi bilan solishtirish kerak."),
 ("Info.plist foydalanish tavsiflari", B, "NSPhotoLibraryAdd, NSLocalNetwork, NSBonjourServices, NSCamera (PhotosPicker ruxsat so'ramaydi). Qorong'i ishga tushirish ekrani Info.plist bo'lagi orqali berildi.", "Local Network/Bonjour va kamera matnlari ko'chirish uchun qo'shildi; ruxsatlar funksiya ishlatilganda so'raladi. Arxivlangan Info.plist qayta tekshirilmagan."),
 ("Fon vazifalari va bildirishnomalar", B, "BGTaskScheduler (com.nexiolab.socialai.refresh), rejalashtirilgan mahalliy eslatmalar, muddati o'tgan postlarni tekshirish; testlar bor.", "iOS aniq vaqtda ishga tushirishni kafolatlamaydi; qurilmada sinalmagan."),
]),
("7. Build, test va chiqarish (spetsifikatsiya 9, 11-bo'limlar)", [
 ("Build", B, "Xcode build va xcodebuild muvaffaqiyatli (iPhone va iPad simulyatori); Xcode muammolar ro'yxati bo'sh (0).", "Toza (clean) build qilinmagan; Release/arxiv build sinalmagan."),
 ("Bundle ID va nom", B, "com.nexiolab.socialai; nomi 'NEXIO SOCIAL AI'; versiya 1.0 (1).", "-"),
 ("Imzolash va entitlements", Y, "Code sign style: Automatic.", "DEVELOPMENT_TEAM bo'sh, entitlements fayli yo'q."),
 ("Shifrlash eksport muvofiqligi", Y, "-", "ITSAppUsesNonExemptEncryption o'rnatilmagan (CryptoKit ishlatiladi); javob sizning qaroringiz."),
 ("iPad adaptiv qo'llab-quvvatlash", B, "iPad Pro 13 simulyatorida ishga tushirib ko'rildi: Bosh sahifa, Agents, Settings, intervyu; o'qiladigan ustun (720 pt) markazda, tab paneli tepada.", "Split View / Stage Manager sinalmagan; haqiqiy iPad'da sinalmagan."),
 ("Avtomatik testlar", B, "308 ta birlik testi (Swift Testing, ilova ichida) + 10 ta UI testi (XCUITest, haqiqiy ilovani bosib): onboarding, hamma tablar, zaxira ekrani parol tekshiruvi, ko'chirish ekrani, provayder qo'shish (kalit ko'rinmaydi, http rad etiladi), Security Center, video loyiha va sahna studiyasi, eng katta matn. Testlar bir nechta haqiqiy xatoni topdi (jumladan beat detektori shovqinda yolg'on temp topishi) va tuzatildi. UI testlari toza vaqtinchalik papkada va xotiradagi kalitlar bilan ishlaydi (Keychain'ga tegmaydi).", "UI testlari faqat simulyatorda; qurilmada, VoiceOver bilan, haqiqiy API va ikki telefon bilan ishga tushirilmagan. Kalendar, Media, Insights ekranlari uchun UI testlari yo'q."), ("Hujjatlar", B, "README (build, testlar, tillar), PORTING.md (holat), docs/TESTFLIGHT.md (arxiv va yuklash ro'yxati), docs/status-report (shu hisobot generatori).", "App Store maxfiylik metadata va maxfiylik siyosati URL'i tayyor emas."),
 ("5 bosqichli tekshiruv hisobotlari", Q, "docs/verification/: 1-5 bosqich hisobotlari; 3-bosqich zaxira, tiklash, ZIP, ko'chirish protokoli va Instagram (soxta serverda) testlari bilan yangilandi; bajarilmaganlari ochiq belgilangan.", "5-bosqich (qurilmada E2E) bajarilmagan (blocked); 3-bosqichda Multipeer radiosi, kamera va qurilmada tiklash bajarilmagan."),
 ("Ildizdagi GRDB/ papkasi", B, "Dublikat emas: GRDB 7.12.0 Swift paket bog'liqligi sifatida GitHub'dan olinadi; diskda alohida papka yo'q.", "-"),
]),
]

NEXT = [
 "QR bilan juftlash + Multipeer ko'chirish (hali yo'q): QR yaratish/skanerlash, tasdiq kodi, shifrlangan uzatish, Info.plist ruxsat matnlari.",
 "Haqiqiy iPhone/iPad'da sinov; yangi ekranlarni (zaxira, Instagram, Video Studio, Insights) qo'lda aylanib chiqish; toza build.",
 "Blokerlar (egasi qaroriga bog'liq): Apple Team/imzolash, shifrlash eksport savoli, App Store maxfiylik javoblari.",
 "Haqiqiy provayder kalitlari va Meta ilovasi bilan sinov menda yo'q: AI chaqiruvlari va Instagram nashri jonli ishga tushirilmagan.",
 "VoiceOver bilan tinglab tekshirish, yorug' rejim va katta matn o'lchamini yangi ekranlarda ko'rish.",
 "Video Editor: to'liq timeline, kesish, matn qatlamlari.",
]

rows = [r for _, rs in sections for r in rs]
total = len(rows); nb = sum(r[1] == B for r in rows); nq = sum(r[1] == Q for r in rows); ny = sum(r[1] == Y for r in rows)
col = {B: ("#D9F5E5", "#0a7a3d"), Q: ("#FFF0D6", "#b36b00"), Y: ("#FBE0E0", "#b00020")}
e = html.escape
out = ["""<html><head><meta charset="utf-8"><style>
*{-webkit-print-color-adjust:exact;print-color-adjust:exact}
body{font-family:Helvetica;font-size:9pt;color:#111}
tr,td{page-break-inside:avoid;break-inside:avoid}
h1{font-size:22pt;color:#101828;margin-bottom:2pt}
h2{font-size:14pt;color:#2F5BE0;margin-top:14pt;margin-bottom:4pt;page-break-after:avoid}
p.sub{font-size:9.5pt;color:#667085}
table{border-collapse:collapse;width:100%}
th{background:#2F5BE0;color:#fff;font-size:9pt;text-align:left;padding:5px}
td{border:1px solid #D0D5DD;padding:5px;font-size:8.5pt;vertical-align:top}
</style></head><body>"""]
out.append("<h1>NEXIO SOCIAL AI: TZ va joriy iOS loyiha solishtirmasi</h1>")
out.append(f"<p class='sub'>Manba: NEXIO SOCIAL AI iOS Master Prompt. Loyiha: ios/ (NexioSocialAI + NexioCore). Yangilangan: {UPDATED}. Baholash kod, build va testlar bo'yicha: Xcode build o'tadi, 284 ta test + 1 domen testi simulyatorda o'tdi; ilova iPhone va iPad simulyatorida ishga tushirilib asosiy ekranlar ko'rildi, lekin qurilmada sinalmagan va hamma ekran bosib chiqilmagan, shuning uchun 'Bor' = kod mavjud va build bo'ladi, hamma yo'li sinalgan degani emas.</p>")
out.append(f"<table><tr><td style='background:#F2F4F7'><b>Jami talablar: {total}</b></td><td style='background:#F2F4F7;color:#0a7a3d'><b>Bor: {nb}</b></td><td style='background:#F2F4F7;color:#b36b00'><b>Qisman: {nq}</b></td><td style='background:#F2F4F7;color:#b00020'><b>Yo'q: {ny}</b></td></tr></table>")
for title, rs in sections:
    out.append(f"<h2>{e(title)}</h2><table><tr><th width='24%'>Talab (TZ)</th><th width='8%'>Holat</th><th width='34%'>Loyihada bor</th><th width='34%'>Yetishmaydi / qilish kerak</th></tr>")
    for t_, s_, have, miss in rs:
        bg, fg = col[s_]
        out.append(f"<tr><td><b>{e(t_)}</b></td><td style='background:{bg};color:{fg}'><b>{e(s_)}</b></td><td>{e(have)}</td><td>{e(miss)}</td></tr>")
    out.append("</table>")
out.append("<h2>8. Xulosa va keyingi qadamlar</h2><ol>" + "".join(f"<li>{e(x)}</li>" for x in NEXT) + "</ol></body></html>")
open(sys.argv[1], "w").write("\n".join(out))
print(total, nb, nq, ny)
