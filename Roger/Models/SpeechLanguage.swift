import FluidAudio
import Foundation
import NaturalLanguage

/// The languages the speech model knows, and the rule for naming one to it.
///
/// The list comes from FluidAudio, so the pickers follow the model. Names come
/// from `Locale` and need no upkeep.
enum SpeechLanguage {
    struct Entry: Hashable {
        let code: String
        let displayName: String
    }

    /// All languages the speech model supports, sorted by display name.
    static let all: [Entry] = CohereAsrConfig.Language.allCases
        .map { Entry(code: $0.rawValue, displayName: displayName(for: $0.rawValue)) }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

    /// The model detects the language well from about 4 seconds of speech on.
    /// Shorter recordings are more accurate when it is told the language.
    static let detectionSeconds = 4.0

    static func displayName(for code: String) -> String {
        (Locale.current.localizedString(forLanguageCode: code) ?? code).capitalized
    }

    /// How an AI prompt names the language of a text.
    static func promptName(for code: String?) -> String {
        code.map(displayName(for:)) ?? "the original language"
    }

    /// What Roger knows about the language of a recording.
    struct Choice: Equatable, Sendable {
        /// Set in the preset: always used.
        var pinned: String?
        /// The language the user mostly speaks: only a hint.
        var main: String?

        static let automatic = Choice()

        /// The language to name to the model, nil to let it detect.
        func named(forSeconds seconds: Double) -> String? {
            pinned ?? (seconds < detectionSeconds ? main : nil)
        }
    }

    /// The language of a transcript. The model does not report what it heard,
    /// and a named main language can be wrong, so this reads the text.
    static func detect(in text: String, main: String?) -> String? {
        guard !text.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        let known = all.flatMap { languages(for: $0.code) }
        recognizer.languageConstraints = known
        if let main {
            // Short texts are often ambiguous. The main language is likelier then.
            let likely = languages(for: main)
            recognizer.languageHints = Dictionary(uniqueKeysWithValues: known.map { ($0, likely.contains($0) ? 0.5 : 0.05) })
        }
        recognizer.processString(text)
        return recognizer.dominantLanguage.flatMap { supported(String($0.rawValue.prefix(2))) }
    }

    /// The system tells the two Chinese scripts apart, the model does not.
    private static func languages(for code: String) -> [NLLanguage] {
        code == "zh" ? [.simplifiedChinese, .traditionalChinese] : [NLLanguage(code)]
    }

    /// `code` when the speech model knows it, nil (automatic) otherwise.
    static func supported(_ code: String?) -> String? {
        code.flatMap(CohereAsrConfig.Language.init(rawValue:))?.rawValue
    }
}
