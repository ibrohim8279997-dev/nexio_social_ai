import Foundation
import NexioDomain

/// The currency amounts are shown in. Everything is recorded in USD; showing another currency multiplies by a rate
/// the owner types in. The app never looks rates up, so the source is always "manual" and the date is when it was entered.
struct DisplayCurrency: Equatable, Sendable {
    var code = "USD"
    /// Units of `code` for 1 USD.
    var rate = 1.0
    /// Epoch millis when the owner set the rate; nil for USD.
    var rateDate: Int64?

    static let presets = ["USD", "EUR", "GBP", "RUB", "UZS", "KZT", "TRY", "AED"]
    static let codeKey = "display_currency", rateKey = "display_fx_rate", dateKey = "display_fx_date"

    var isConverted: Bool { code != "USD" }

    func format(_ usd: Double) -> String { money(usd * rate, code) }

    /// Budgets keep their own currency; only USD ones are converted for display.
    func format(_ amount: Double, recordedIn currency: String) -> String {
        currency == "USD" ? format(amount) : money(amount, currency)
    }

    /// "1 USD = 12 500 UZS (manual rate, set 10 Nov 2026)", or nil when showing USD.
    var rateNote: String? {
        guard isConverted, let rateDate else { return nil }
        let day = Date(timeIntervalSince1970: Double(rateDate) / 1000).formatted(date: .abbreviated, time: .omitted)
        let r = rate.formatted(.number.precision(.fractionLength(0...4)))
        return t("1 USD = \(r) \(code) (manual rate, set \(day))", "1 USD = \(r) \(code) (ручной курс от \(day))", "1 USD = \(r) \(code) (qo'lda kiritilgan kurs, \(day))")
    }

    static func load(from settings: any SettingsRepository) async -> DisplayCurrency {
        var c = DisplayCurrency()
        guard let code = try? await settings.get(codeKey), presets.contains(code), code != "USD",
              let rateText = try? await settings.get(rateKey), let rate = Double(rateText), rate > 0 else { return c }
        c.code = code; c.rate = rate
        if let d = try? await settings.get(dateKey) { c.rateDate = Int64(d) }
        return c
    }

    func save(to settings: any SettingsRepository) async throws {
        try await settings.set(Self.codeKey, code)
        try await settings.set(Self.rateKey, String(rate))
        try await settings.set(Self.dateKey, rateDate.map(String.init) ?? "")
    }
}
