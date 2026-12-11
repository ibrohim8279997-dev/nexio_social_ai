import Foundation

public enum BrandSection: CaseIterable, Sendable {
    case business, audience, brand, marketing, content
    public var title: String {
        switch self {
        case .business: localized("Business", "Бизнес", uz: "Biznes")
        case .audience: localized("Audience", "Аудитория", uz: "Auditoriya")
        case .brand: localized("Brand identity", "Фирменный стиль", uz: "Brend uslubi")
        case .marketing: localized("Marketing", "Маркетинг", uz: "Marketing")
        case .content: localized("Content", "Контент", uz: "Kontent")
        }
    }
}

/// One business fact. The interview, the Brand Profile form and the agents' context all read this list.
/// `id` is stable and never translated; section, label and question follow the app language.
public struct BrandField: Sendable {
    public let id: String
    let sectionKey: BrandSection
    public let labelEn: String
    let labelRu: String
    let questionEn: String
    let questionRu: String
    public let path: WritableKeyPath<BrandProfile, String> & Sendable
    public var required = false
    public var singleLine = false

    public var section: String { sectionKey.title }
    public var label: String { localized(labelEn, labelRu, uz: BrandFieldsUz.text[id]?.label ?? labelEn) }
    public var question: String { localized(questionEn, questionRu, uz: BrandFieldsUz.text[id]?.question ?? questionEn) }
    public func read(_ p: BrandProfile) -> String { p[keyPath: path] }
    public func write(_ p: BrandProfile, _ v: String) -> BrandProfile { var c = p; c[keyPath: path] = v; return c }
}

public enum BrandFields {
    private static func f(_ id: String, _ s: BrandSection, _ le: String, _ lr: String, _ qe: String, _ qr: String,
                          _ p: WritableKeyPath<BrandProfile, String> & Sendable, required: Bool = false, singleLine: Bool = false) -> BrandField {
        BrandField(id: id, sectionKey: s, labelEn: le, labelRu: lr, questionEn: qe, questionRu: qr, path: p, required: required, singleLine: singleLine)
    }

    public static let all: [BrandField] = [
        f("name", .business, "Business name", "Название бизнеса", "What is your business called?", "Как называется ваш бизнес?", \.businessName, required: true, singleLine: true),
        f("category", .business, "Business category", "Категория бизнеса", "What category is your business in?", "К какой категории относится ваш бизнес?", \.category, required: true, singleLine: true),
        f("description", .business, "Business description", "Описание бизнеса", "Describe your business in a few sentences.", "Опишите ваш бизнес в нескольких предложениях.", \.description, required: true),
        f("products", .business, "Products", "Товары", "Which products do you sell?", "Какие товары вы продаёте?", \.products),
        f("services", .business, "Services", "Услуги", "Which services do you offer?", "Какие услуги вы предлагаете?", \.services),
        f("audience", .audience, "Target audience", "Целевая аудитория", "Who are your ideal customers?", "Кто ваши идеальные клиенты?", \.targetAudience, required: true),
        f("demographics", .audience, "Customer demographics", "Портрет клиентов", "Any useful demographics, such as age range or city? Leave empty if not relevant.", "Есть полезные данные о клиентах, например возраст или город? Если это не важно, оставьте поле пустым.", \.demographics),
        f("identity", .brand, "Brand identity", "Фирменный стиль", "What should people feel and remember about your brand?", "Что люди должны чувствовать и запоминать о вашем бренде?", \.brandIdentity),
        f("colors", .brand, "Brand colors", "Цвета бренда", "What are your brand colors? Hex codes are best.", "Какие у вашего бренда цвета? Лучше всего указать HEX-коды.", \.brandColors, singleLine: true),
        f("fonts", .brand, "Fonts", "Шрифты", "Which fonts does your brand use?", "Какие шрифты использует ваш бренд?", \.fonts, singleLine: true),
        f("voice", .brand, "Communication style", "Стиль общения", "How should your brand sound? For example warm, expert, playful.", "Как должен звучать ваш бренд? Например, тепло, экспертно, с юмором.", \.brandVoice, required: true),
        f("languages", .brand, "Preferred languages", "Предпочтительные языки", "Which languages should content use?", "На каких языках должен быть контент?", \.languages, required: true, singleLine: true),
        f("goals", .marketing, "Marketing objectives", "Маркетинговые цели", "What should marketing achieve in the next few months?", "Чего должен достичь маркетинг в ближайшие месяцы?", \.marketingGoals, required: true),
        f("competitors", .marketing, "Competitors", "Конкуренты", "Who are your main competitors?", "Кто ваши основные конкуренты?", \.competitors),
        f("budget", .marketing, "Monthly marketing budget", "Месячный маркетинговый бюджет", "What is your monthly marketing budget?", "Каков ваш месячный бюджет на маркетинг?", \.monthlyMarketingBudget, singleLine: true),
        f("platforms", .content, "Social media platforms", "Социальные сети", "Where do you publish today?", "Где вы публикуете контент сейчас?", \.platforms, singleLine: true),
        f("frequency", .content, "Content frequency", "Частота публикаций", "How often do you want to post?", "Как часто вы хотите публиковать посты?", \.contentFrequency, required: true, singleLine: true),
        f("formats", .content, "Content formats", "Форматы контента", "Which formats do you want? For example reels, carousels, image posts.", "Какие форматы вам нужны? Например, reels, карусели, посты с изображениями.", \.contentFormats, singleLine: true),
        f("voiceover", .content, "Voiceover preferences", "Пожелания к озвучке", "What should voiceovers sound like, if you use them?", "Как должна звучать озвучка, если вы её используете?", \.voiceoverPreferences),
        f("visual", .content, "Visual preferences", "Визуальные предпочтения", "What visual style do you prefer?", "Какой визуальный стиль вам ближе?", \.visualPreferences),
    ]

    public static var sections: [String] {
        var seen = Set<String>()
        return all.map(\.section).filter { seen.insert($0).inserted }
    }

    /// Business facts for an agent's system prompt; only answered fields, so nothing is implied.
    public static func context(_ profile: BrandProfile) -> String {
        all.compactMap { f in
            let v = f.read(profile).trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : "\(f.labelEn): \(v)"
        }.joined(separator: "\n")
    }

    public static func missingRequired(_ profile: BrandProfile) -> [BrandField] {
        all.filter { $0.required && $0.read(profile).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Uzbek wording for each field id; a field without an entry falls back to English.
enum BrandFieldsUz {
    static let text: [String: (label: String, question: String)] = [
        "name": ("Biznes nomi", "Biznesingiz qanday nomlanadi?"),
        "category": ("Biznes toifasi", "Biznesingiz qaysi toifaga kiradi?"),
        "description": ("Biznes tavsifi", "Biznesingizni bir necha gapda tasvirlab bering."),
        "products": ("Mahsulotlar", "Qanday mahsulotlar sotasiz?"),
        "services": ("Xizmatlar", "Qanday xizmatlar ko'rsatasiz?"),
        "audience": ("Maqsadli auditoriya", "Ideal mijozlaringiz kimlar?"),
        "demographics": ("Mijozlar portreti", "Foydali ma'lumotlar bormi, masalan yosh yoki shahar? Ahamiyatsiz bo'lsa, bo'sh qoldiring."),
        "identity": ("Brend uslubi", "Odamlar brendingiz haqida nimani his qilishi va eslab qolishi kerak?"),
        "colors": ("Brend ranglari", "Brendingiz ranglari qanday? HEX kodlari eng yaxshisi."),
        "fonts": ("Shriftlar", "Brendingiz qaysi shriftlardan foydalanadi?"),
        "voice": ("Muloqot uslubi", "Brendingiz qanday jaranglashi kerak? Masalan, samimiy, ekspert, hazilkash."),
        "languages": ("Afzal tillar", "Kontent qaysi tillarda bo'lishi kerak?"),
        "goals": ("Marketing maqsadlari", "Yaqin oylarda marketing nimaga erishishi kerak?"),
        "competitors": ("Raqobatchilar", "Asosiy raqobatchilaringiz kimlar?"),
        "budget": ("Oylik marketing byudjeti", "Oylik marketing byudjetingiz qancha?"),
        "platforms": ("Ijtimoiy tarmoqlar", "Hozir qayerda kontent joylaysiz?"),
        "frequency": ("Nashr chastotasi", "Qanchalik tez-tez post joylamoqchisiz?"),
        "formats": ("Kontent formatlari", "Qaysi formatlar kerak? Masalan, reels, karusel, rasmli postlar."),
        "voiceover": ("Ovozli izoh xohishlari", "Ovozli izohdan foydalansangiz, u qanday jaranglashi kerak?"),
        "visual": ("Vizual afzalliklar", "Qanday vizual uslub sizga yaqin?"),
    ]
}
