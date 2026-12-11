import Foundation
import NexioDomain

/// Languages the app ships a `Localizable.strings` for. Anything else falls back to English.
private let shippedLanguages: Set<String> = ["en", "ru", "uz"]

private func lookup(_ key: String, in code: String) -> String? {
    guard let bundle = Bundle.module.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) else { return nil }
    let missing = "\u{0}missing"
    let value = bundle.localizedString(forKey: key, value: missing, table: nil)
    return value == missing ? nil : value
}

/// Looks a UI string up by its Android resource name, in the app language (English, Russian or Uzbek).
/// A key missing from the chosen language shows the English text, never the raw key.
/// The en/ru .strings files are generated from the Android resources by `tools/gen_strings.py`;
/// `uz.lproj` is maintained by hand.
func tr(_ key: String, _ args: CVarArg...) -> String {
    let code = shippedLanguages.contains(AppLanguage.code) ? AppLanguage.code : "en"
    let format = lookup(key, in: code) ?? lookup(key, in: "en") ?? key
    return args.isEmpty ? format : String(format: format, arguments: args)
}

/// Inline text in all three languages, for UI that has no Android resource key.
func t(_ en: String, _ ru: String, _ uz: String) -> String {
    switch AppLanguage.code {
    case "ru": ru
    case "uz": uz
    default: en
    }
}

func money(_ amount: Double, _ currency: String = "USD") -> String {
    amount.formatted(.currency(code: currency).precision(.fractionLength(2...4)))
}
