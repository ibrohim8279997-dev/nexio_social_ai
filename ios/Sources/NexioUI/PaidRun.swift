import Foundation
import NexioDomain

/// The "this costs money" question shared by every action that calls an AI provider.
@MainActor
enum PaidRun {
    /// The text for the confirmation dialog, or nil when the owner turned the question off in Settings.
    /// The cost of a run is not known beforehand, so the dialog shows what has been spent this month, not a guess.
    static func notice(_ app: AppContainer) async -> String? {
        let ask = ((try? await app.settings.get(SettingKeys.confirmPaidRuns)) ?? "1") != "0"
        guard ask else { return nil }
        let clock = NexioClock.system
        let spent = (try? await app.expenses.spentSince(clock.monthStartMillis())) ?? 0
        var text = t("This sends your task and business details to your AI provider, which charges for it. The cost is not known until the run finishes.",
                     "Задача и данные бизнеса будут отправлены вашему ИИ-провайдеру, а он берёт плату. Стоимость известна только после выполнения.",
                     "Topshiriq va biznes ma'lumotlari AI provayderingizga yuboriladi va u buning uchun haq oladi. Narxi ish tugagandan keyingina ma'lum bo'ladi.")
        text += "\n" + t("Spent this month: \(app.displayCurrency.format(spent))", "Потрачено в этом месяце: \(app.displayCurrency.format(spent))", "Shu oyda sarflangan: \(app.displayCurrency.format(spent))")
        var budget = try? await app.expenses.budgetFor(clock.currentYearMonth().description)
        if budget == nil { budget = try? await app.expenses.budgetFor(MonthlyBudget.defaultKey) }
        if let budget, budget.budget > 0 {
            let amount = app.displayCurrency.format(budget.budget, recordedIn: budget.currency)
            text += t(" of \(amount) budget", " из бюджета \(amount)", ", byudjet \(amount)")
        }
        return text
    }
}
