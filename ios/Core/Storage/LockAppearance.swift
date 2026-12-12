import Foundation

/// Only these display choices are needed before opening the encrypted profile.
/// Keep wallet records, service configuration and balances behind the lock.
struct LockAppearance: Codable, Equatable {
    let language: String
    let typeface: Typeface
    let theme: Theme

    init(_ preferences: Preferences = Preferences()) {
        language = WalletLanguage(stored: preferences.language).rawValue
        typeface = preferences.typeface
        theme = preferences.theme
    }

    var lockedProfile: Profile {
        var profile = Profile()
        profile.preferences.language = language
        profile.preferences.typeface = typeface
        profile.preferences.theme = theme
        return profile
    }
}
