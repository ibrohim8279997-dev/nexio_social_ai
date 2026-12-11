import Foundation

/// A plain-words next step for the provider errors owners hit most. The provider's own message is always kept; this only adds to it.
public enum ErrorHints {
    public static func hint(for message: String) -> String? {
        let m = message.lowercased()
        if m.contains("rate limit") || m.contains("quota") || m.contains("resource_exhausted") || m.contains("429") || m.contains("too many requests") {
            return localized(
                "The provider is refusing because the limit for this model on your key is used up, or your plan does not include it (video models often have no free tier). Waiting a minute helps only for short bursts. Check the limits and billing in the provider's console, or pick another video model.",
                "Провайдер отказывает: лимит этой модели для вашего ключа исчерпан или не входит в ваш тариф (у видеомоделей часто нет бесплатного уровня). Ожидание помогает только при коротких всплесках. Проверьте лимиты и оплату в консоли провайдера или выберите другую видеомодель.",
                uz: "Provayder rad etmoqda: kalitingizdagi bu model limiti tugagan yoki tarifingizga kirmaydi (video modellarda ko'pincha bepul daraja bo'lmaydi). Kutish faqat qisqa to'lqinlarda yordam beradi. Provayder konsolida limit va to'lovni tekshiring yoki boshqa video modelni tanlang.")
        }
        if m.contains("api key") || m.contains("unauthorized") || m.contains("permission_denied") || m.contains("401") || m.contains("403") {
            return localized("The provider did not accept the key or it has no access to this model. Check the key in API Manager and that the model is allowed for it.",
                             "Провайдер не принял ключ или у него нет доступа к этой модели. Проверьте ключ в API Manager и доступ модели.",
                             uz: "Provayder kalitni qabul qilmadi yoki unda bu modelga ruxsat yo'q. API Manager'da kalitni va modelga ruxsatni tekshiring.")
        }
        if m.contains("not found") || m.contains("404") {
            return localized("The provider says this model or address does not exist. The model may have been retired: run Test connection and pick a current one.",
                             "Провайдер сообщает, что такой модели или адреса нет. Модель могла быть снята: нажмите «Проверить соединение» и выберите актуальную.",
                             uz: "Provayder bunday model yoki manzil yo'q deydi. Model olib tashlangan bo'lishi mumkin: «Ulanishni tekshirish»ni bosib, joriy modelni tanlang.")
        }
        return nil
    }

    /// The provider's message with the hint underneath, when there is one.
    public static func explained(_ message: String) -> String {
        guard let h = hint(for: message) else { return message }
        return message + "\n" + h
    }
}
