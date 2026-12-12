import Foundation

/// Keep Android's persisted tags, including the legacy Indonesian code.
/// Resource directories use the spelling expected by Apple platforms.
enum WalletLanguage: String, CaseIterable {
    case english = "en"
    case spanish = "es"
    case portuguese = "pt-BR"
    case russian = "ru"
    case french = "fr"
    case german = "de"
    case japanese = "ja"
    case chinese = "zh-CN"
    case indonesian = "in"

    init(stored: String) {
        switch stored.lowercased().replacingOccurrences(of: "_", with: "-") {
        case "zh-hans", "zh-cn": self = .chinese
        case "in", "id": self = .indonesian
        case "pt-br": self = .portuguese
        default: self = WalletLanguage(rawValue: stored.lowercased()) ?? .english
        }
    }

    var name: String {
        switch self {
        case .english: "English"
        case .spanish: "Español"
        case .portuguese: "Português (Brasil)"
        case .russian: "Русский"
        case .french: "Français"
        case .german: "Deutsch"
        case .japanese: "日本語"
        case .chinese: "简体中文"
        case .indonesian: "Bahasa Indonesia"
        }
    }

    var resource: String {
        switch self {
        case .chinese: "zh-Hans"
        case .indonesian: "id"
        default: rawValue
        }
    }

    var bundle: Bundle? {
        // SwiftPM may lowercase region and script suffixes in resource paths.
        let module = Bundle.module
        let code = module.localizations.first { $0.caseInsensitiveCompare(resource) == .orderedSame } ?? resource
        return module.url(forResource: code, withExtension: "lproj").flatMap(Bundle.init(url:))
    }

    var locale: Locale { Locale(identifier: resource) }
}

extension Preferences {
    var locale: Locale { WalletLanguage(stored: language).locale }

    func dateExample(_ style: DateStyle) -> String {
        // A day above 12 makes day-first and month-first formats unambiguous.
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(year: 2026, month: 3, day: 28, hour: 12)
        guard let example = calendar.date(from: components) else { return style.pattern }
        var preview = self
        preview.dateStyle = style
        return preview.displayDate(example)
    }

    func displayDate(_ date: Date, time: Bool = false) -> String {
        let format = DateFormatter()
        format.locale = locale
        format.calendar = Calendar(identifier: .gregorian)
        if dateStyle == .long {
            format.dateStyle = .long
        } else {
            format.dateFormat = dateStyle.pattern
        }
        let day = format.string(from: date)
        if !time { return day }
        let clock = date.formatted(.dateTime.hour().minute().locale(locale))
        return day + " · " + clock
    }

    /// The input is a ratio. UI localization must never change wire amounts.
    func displayPercent(_ ratio: Double) -> String {
        ratio.formatted(.percent.precision(.fractionLength(0...6)).locale(locale))
    }
}
