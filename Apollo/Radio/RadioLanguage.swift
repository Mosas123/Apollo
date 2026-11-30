import Foundation

/// Per-song language rules. A Spanish salsa station should not drift into
/// English songs just because their energy matches. Language only ever
/// argues against a song: speaking the seed's language is too common to
/// confirm anything on its own.
enum RadioLanguagePolicy {
    static let matchBonus = 0.03
    static let mismatchPenalty = 0.1
    /// Stored for songs without usable lyrics, so they are not looked up again.
    static let unknown = "und"

    /// Base language code: "es-419" and "ES" both become "es".
    static func normalize(_ code: String?) -> String? {
        guard let code else { return nil }
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        guard !base.isEmpty, base != unknown, base != "zxx", base != "mul" else { return nil }
        return base
    }

    /// nil when either language is unknown.
    static func matches(_ language: String?, _ target: String?) -> Bool? {
        guard let language = normalize(language), let target = normalize(target) else { return nil }
        return language == target
    }

    static func adjustment(language: String?, target: String?) -> Double {
        switch matches(language, target) {
        case true?: return matchBonus
        case false?: return -mismatchPenalty
        case nil: return 0
        }
    }
}
