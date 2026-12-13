import Foundation

/// The look of a generated video, picked before it is made. Each style is one of the sample ads: the director writes the shots in that
/// style and the phone writes the titles in its colours.
public enum VideoStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case bluePower = "1", lifestyle = "2", handsOn = "3", infoBlue = "4", minimal = "5"

    public var id: String { rawValue }
    public static let `default`: VideoStyle = .bluePower

    /// Name of the sample picture in the app's resources (a strip of frames of the sample ad).
    public var sampleImage: String { "VideoStyle\(rawValue)" }

    public var title: String {
        switch self {
        case .bluePower: localized("Bold 3D tech ad", "Яркая 3D-реклама техники", uz: "Kuchli 3D texno-reklama")
        case .lifestyle: localized("Brand lifestyle", "Бренд и жизнь", uz: "Hayotiy brend-rolik")
        case .handsOn: localized("Hands-on demo", "Демонстрация в руках", uz: "Qo'lda sinov (obzor)")
        case .infoBlue: localized("Features and price", "Фишки и цена", uz: "Xususiyatlar va narx")
        case .minimal: localized("Clean minimal studio", "Чистая минималистичная студия", uz: "Toza minimal studiya")
        }
    }

    public var summary: String {
        switch self {
        case .bluePower: localized("Deep blue, glowing cut-away views, big yellow headlines. For vacuum cleaners, appliances, gadgets with technology inside.",
                                   "Глубокий синий, светящиеся разрезы, крупные жёлтые заголовки. Для пылесосов, бытовой техники, гаджетов с технологией внутри.",
                                   uz: "To'q ko'k fon, yarqiroq ichki kesim ko'rinishlari, katta sariq sarlavhalar. Changyutgich, maishiy texnika, ichida texnologiyasi bor gadjetlar uchun.")
        case .lifestyle: localized("Real people and places, warm light, subtitles. For phones and everyday devices.",
                                   "Живые люди и места, тёплый свет, субтитры. Для телефонов и повседневных устройств.",
                                   uz: "Haqiqiy odamlar va joylar, issiq yorug'lik, subtitrlar. Telefon va kundalik qurilmalar uchun.")
        case .handsOn: localized("Close hands-on shots on a bright background, one feature at a time. For watches and wearables.",
                                 "Крупные кадры в руках на светлом фоне, по одной функции. Для часов и носимых устройств.",
                                 uz: "Yorug' fonda qo'lda yaqin kadrlar, har safar bitta funksiya. Soat va taqiladigan qurilmalar uchun.")
        case .infoBlue: localized("Blue infographic look: the product, short feature labels, price at the end. For headphones and gadgets with a price hook.",
                                  "Синяя инфографика: товар, короткие подписи функций, цена в конце. Для наушников и гаджетов с ценой в финале.",
                                  uz: "Ko'k infografika: mahsulot, qisqa xususiyat yozuvlari, oxirida narx. Quloqchin va narxi bilan sotiladigan gadjetlar uchun.")
        case .minimal: localized("Light grey studio, the product alone, exploded views, small black labels. For premium audio and design products.",
                                 "Светло-серая студия, только товар, взрыв-схемы, мелкие чёрные подписи. Для премиум-аудио и дизайнерских товаров.",
                                 uz: "Och kulrang studiya, faqat mahsulot, qismlarga ajratilgan ko'rinishlar, mayda qora yozuvlar. Premium audio va dizayn mahsulotlari uchun.")
        }
    }

    /// What the director is told about the look of the film (English; it goes into the shot-list task).
    public var direction: String {
        switch self {
        case .bluePower:
            """
            STYLE OF THIS FILM: bold 3D tech ad. Deep cobalt-blue gradient backdrops with orange and gold accents. Hyper-real, render-quality hero shots of the \
            product, glowing cut-away and x-ray style views of the technology inside (airflow, motors, filters, water, light streaks, particles), macro close-ups \
            of the working parts, and one or two natural shots of a person using it at home. Strong contrast, glossy reflections, dynamic camera moves.
            """
        case .lifestyle:
            """
            STYLE OF THIS FILM: brand lifestyle ad. Real people in real places (homes, city streets, evenings with lit windows, cafés), warm natural or \
            golden-hour light, handheld-feeling but smooth moves, shallow depth of field, a phone or device in use. Between those, a few clean macro close-ups \
            of the product's details in soft pastel studio light (rain drops, glass, metal edges). The mood is friendly, modern and aspirational.
            """
        case .handsOn:
            """
            STYLE OF THIS FILM: hands-on demo. Bright, clean, high-key light with white or soft-grey backgrounds and some natural indoor shots. Close shots of \
            hands wearing, folding, tapping and using the product; macro slides along its edges and buttons; the screen or feature working in the frame. One \
            feature per shot, each easy to read in two seconds. Friendly and informative, like a good product reviewer's footage.
            """
        case .infoBlue:
            """
            STYLE OF THIS FILM: features-and-price explainer. A deep royal-blue studio backdrop with a soft spotlight, the product floating or standing as a clean \
            cut-out hero, shown in several colours or angles, with plenty of empty space around it for labels. Quick product turns, macro on each feature, a \
            person wearing or using it in one or two shots. The final shot is the product lineup, calm and centred, ready for a price tag.
            """
        case .minimal:
            """
            STYLE OF THIS FILM: clean minimal studio. A seamless light-grey studio backdrop with soft shadows, almost no colour except the product's own. The \
            product alone and flawless: slow reveals, a precise exploded view where its parts float apart and show the technology, a size comparison with a \
            familiar object, a fold or unfold, soft particles or light rings for sound or signal. One close shot of a person wearing it in warm natural light. \
            Calm, premium and spacious.
            """
        }
    }

    /// The infographic styles also carry short spec labels and a price label.
    public var usesLabels: Bool { self == .infoBlue || self == .bluePower }

    /// How the titles are drawn: the headline colour, the accent colour of the key word, and whether the headline is in capitals.
    public var titleLook: (text: String, accent: String?, uppercase: Bool, chip: String) {
        switch self {
        case .bluePower: ("#FFFFFF", "#FFC21A", true, "#0A1F4D")
        case .lifestyle: ("#FFFFFF", "#FFC21A", false, "#0A1F4D")
        case .handsOn: ("#FFFFFF", "#FFC21A", false, "#0A1F4D")
        case .infoBlue: ("#FFFFFF", "#FF3B30", true, "#0A1F4D")
        case .minimal: ("#111111", nil, false, "#111111")
        }
    }
}
