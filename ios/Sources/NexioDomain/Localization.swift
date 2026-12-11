import Foundation

public enum Brand {
    public static let product = "NEXIO SOCIAL AI"
    public static let company = "NEXIO LAB"
    public static let slogan = "FUTURE STARTS HERE."
}

/// The in-app language choice. `nil` follows the phone, as the Android app does.
public enum AppLanguage {
    nonisolated(unsafe) public static var override: String?

    public static var code: String {
        override ?? Locale.current.language.languageCode?.identifier ?? "en"
    }
}

public func localized(_ en: String, _ ru: String) -> String {
    AppLanguage.code == "ru" ? ru : en
}

/// English, Russian and Uzbek. Anything not translated to Uzbek yet shows English, never a blank.
public func localized(_ en: String, _ ru: String, uz: String) -> String {
    switch AppLanguage.code {
    case "ru": ru
    case "uz": uz
    default: en
    }
}

extension Msg {
    public func callAsFunction(_ args: CVarArg...) -> String {
        let text = localized(pair.en, pair.ru, uz: uz ?? pair.en)
        return args.isEmpty ? text : String(format: text, arguments: args)
    }
}
