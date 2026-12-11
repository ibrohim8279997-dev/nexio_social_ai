import SwiftUI
import NexioDomain

/// First-run setup: welcome, workspace, privacy, ready. The step is saved as the owner moves on, so closing the app
/// part-way resumes at the same step. Nothing here asks for an iOS permission; each one is asked when its feature is used.
struct OnboardingView: View {
    @EnvironmentObject private var app: AppContainer
    @Environment(\.colorScheme) private var scheme
    @State private var step = 0
    @State private var ownerName = ""
    @State private var workspaceName = ""
    @State private var loaded = false

    private let lastStep = 3

    var body: some View {
        VStack(spacing: 0) {
            progress
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch step {
                    case 0: welcome
                    case 1: workspace
                    case 2: privacy
                    default: ready
                    }
                }
                .padding(24).readableWidth()
            }
            buttons.padding(24).readableWidth()
        }
        .background(Nexio.background(scheme))
        .task { await load() }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image("Logo", bundle: .main).resizable().scaledToFit().frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22)).accessibilityHidden(true)
            Text(Brand.product).font(.largeTitle.bold())
            Text(Brand.slogan).font(.subheadline).foregroundStyle(Nexio.accent)
            point("iphone", t("Your data stays on this phone", "Ваши данные остаются на этом телефоне", "Ma'lumotlaringiz shu telefonda qoladi"),
                  t("Your business details, content, media and expenses are stored here, not on our servers.",
                    "Данные бизнеса, контент, медиа и расходы хранятся здесь, а не на наших серверах.",
                    "Biznes ma'lumotlari, kontent, media va xarajatlar bizning serverlarda emas, shu yerda saqlanadi."))
            point("wifi", t("The internet is needed to work", "Для работы нужен интернет", "Ishlash uchun internet kerak"),
                  t("AI agents call the AI provider you choose, and publishing goes through Instagram. Without a connection you can still read and edit.",
                    "ИИ-агенты обращаются к выбранному вами провайдеру, а публикация идёт через Instagram. Без сети можно читать и редактировать.",
                    "AI agentlar siz tanlagan provayderga murojaat qiladi, nashr esa Instagram orqali o'tadi. Internetsiz o'qish va tahrirlash mumkin."))
        }
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(t("Create your workspace", "Создайте рабочее пространство", "Ish maydoningizni yarating")).font(.title.bold())
            Text(t("A workspace holds one business. It lives only on this phone.",
                   "В рабочем пространстве один бизнес. Оно существует только на этом телефоне.",
                   "Ish maydonida bitta biznes bo'ladi. U faqat shu telefonda mavjud.")).foregroundStyle(.secondary)
            field(t("Your name", "Ваше имя", "Ismingiz"), text: $ownerName)
            field(t("Business or workspace name", "Название бизнеса или пространства", "Biznes yoki ish maydoni nomi"), text: $workspaceName)
            Text(t("Both can be changed later in Settings.", "Оба значения можно изменить позже в настройках.", "Ikkalasini ham keyinroq Sozlamalarda o'zgartirish mumkin.")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(t("Privacy and permissions", "Конфиденциальность и разрешения", "Maxfiylik va ruxsatlar")).font(.title.bold())
            point("key", t("API keys stay in the Keychain", "API-ключи хранятся в Keychain", "API kalitlar Keychain'da qoladi"),
                  t("Only on this device, never in the database or logs.", "Только на этом устройстве, не в базе данных и не в журналах.", "Faqat shu qurilmada, bazada yoki jurnallarda emas."))
            point("photo.on.rectangle", t("Photos: only what you pick", "Фото: только выбранные вами", "Rasmlar: faqat siz tanlaganlari"),
                  t("The app never reads your whole library. You choose the pictures to add.", "Приложение не читает всю вашу медиатеку. Вы сами выбираете фото.", "Ilova butun galereyangizni o'qimaydi. Qo'shiladigan rasmlarni o'zingiz tanlaysiz."))
            point("bell", t("Notifications: asked later", "Уведомления: спросим позже", "Bildirishnomalar: keyin so'raladi"),
                  t("Only if you turn reminders on in Settings.", "Только если вы включите напоминания в настройках.", "Faqat Sozlamalarda eslatmalarni yoqsangiz."))
            point("hand.raised", t("Nothing else is requested now", "Сейчас больше ничего не запрашивается", "Hozircha boshqa narsa so'ralmaydi"),
                  t("Any other permission is asked at the moment a feature needs it, with the reason shown first.",
                    "Любое другое разрешение запрашивается в момент, когда оно нужно функции, с объяснением причины.",
                    "Boshqa har qanday ruxsat funksiya kerak bo'lgan paytda, sababi oldindan ko'rsatilib so'raladi."))
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Nexio.success).accessibilityHidden(true)
            Text(t("You are set", "Всё готово", "Hammasi tayyor")).font(.title.bold())
            Text(t("Next, connect an AI provider and tell the agents about your business. Both are on the Home screen.",
                   "Дальше подключите ИИ-провайдера и расскажите агентам о бизнесе. Обе карточки на главном экране.",
                   "Keyingi qadam: AI provayderni ulang va agentlarga biznesingiz haqida gapirib bering. Ikkalasi ham Bosh sahifada.")).foregroundStyle(.secondary)
        }
    }

    // MARK: Pieces

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(0...lastStep, id: \.self) { i in
                Capsule().fill(i <= step ? Nexio.primary : Nexio.outline(scheme)).frame(height: 4)
            }
        }
        .padding(.horizontal, 24).padding(.top, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("shell_step_of", step + 1, lastStep + 1))
    }

    private var buttons: some View {
        HStack {
            if step > 0 { Button(tr("shell_back")) { move(to: step - 1) }.buttonStyle(.bordered) }
            Spacer()
            Button(step == lastStep ? t("Get started", "Начать", "Boshlash") : tr("shell_next")) {
                if step == lastStep { Task { await finish() } } else { move(to: step + 1) }
            }
            .buttonStyle(.nexioProminent)
        }
    }

    private func point(_ icon: String, _ title: String, _ text: String) -> some View {
        AdaptiveStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(Nexio.primary).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.medium))
            TextField("…", text: text).nexioField().accessibilityLabel(label)
        }
    }

    // MARK: State

    private func load() async {
        guard !loaded else { return }
        step = min(Int((try? await app.settings.get(SettingKeys.onboardingStep)) ?? "") ?? 0, lastStep)
        ownerName = (try? await app.settings.get(SettingKeys.displayName)) ?? ""
        workspaceName = (try? await app.settings.get(SettingKeys.workspaceName)) ?? ""
        loaded = true
    }

    private func move(to new: Int) {
        let leaving = step
        step = new
        Task {
            // What was typed is saved as soon as the owner leaves the step, so nothing is lost on a restart.
            if leaving == 1 { await saveWorkspace() }
            try? await app.settings.set(SettingKeys.onboardingStep, String(new))
        }
    }

    private func saveWorkspace() async {
        try? await app.settings.set(SettingKeys.displayName, ownerName.trimmingCharacters(in: .whitespaces))
        try? await app.settings.set(SettingKeys.workspaceName, workspaceName.trimmingCharacters(in: .whitespaces))
        // The business name is the first Brand Profile answer, so it is not asked twice.
        let name = workspaceName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            var profile = (try? await app.brand.get()) ?? BrandProfile()
            if profile.businessName.isEmpty { profile.businessName = name; try? await app.brand.save(profile) }
        }
    }

    private func finish() async {
        await saveWorkspace()
        try? await app.settings.set(SettingKeys.onboardingDone, "1")
        try? await app.activity.log(t("Workspace created", "Рабочее пространство создано", "Ish maydoni yaratildi"))
        app.onboardingDone = true
    }
}

extension SettingKeys {
    static let onboardingStep = "onboarding_step"
    static let onboardingDone = "onboarding_done"
    static let workspaceName = "workspace_name"
}
