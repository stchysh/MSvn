import Foundation

nonisolated enum MSvnLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    static let preferenceKey = "interfaceLanguage"

    init(preference: String?) {
        self = preference.flatMap(Self.init(rawValue:)) ?? .english
    }

    var locale: Locale { Locale(identifier: rawValue) }

    func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}

nonisolated enum MSvnLocalization {
    @TaskLocal static var operationLanguage: MSvnLanguage?

    static var language: MSvnLanguage {
        operationLanguage ?? MSvnLanguage(preference: UserDefaults.standard.string(forKey: MSvnLanguage.preferenceKey))
    }

    static func text(_ resource: LocalizedStringResource) -> String {
        language.text(resource)
    }

    static func diagnostic(_ message: String) -> String {
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return message }
        return bundle.localizedString(forKey: message, value: message, table: nil)
    }

    static func diagnostic(_ bytes: [CChar]) -> String {
        diagnostic(String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

#if os(macOS)
import CoreFoundation

nonisolated struct MSvnSharedLanguage: Sendable {
    let domain: String

    static var installed: Self? {
        guard let domain = Bundle.main.object(forInfoDictionaryKey: "MSvnLanguagePreferenceDomain") as? String,
              !domain.isEmpty else { return nil }
        return Self(domain: domain)
    }

    func read() -> MSvnLanguage {
        // Refresh the dedicated domain so an already running Finder sees changes made in Settings.
        CFPreferencesAppSynchronize(domain as CFString)
        let value = CFPreferencesCopyAppValue(MSvnLanguage.preferenceKey as CFString, domain as CFString) as? String
        return MSvnLanguage(preference: value)
    }

    func write(_ language: MSvnLanguage) -> Bool {
        CFPreferencesSetAppValue(MSvnLanguage.preferenceKey as CFString, language.rawValue as CFString, domain as CFString)
        return CFPreferencesAppSynchronize(domain as CFString)
    }
}
#endif
