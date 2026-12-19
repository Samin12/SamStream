// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// AIOStreams uses English names, Jellyfin uses ISO 639-2 and the two decoders
/// can return either language names or BCP 47 tags. Never infer the language
/// of the dialogue from the filename, UI locale or presence of subtitles.
enum PlaybackLanguage {
    private static let names: [String: String] = {
        var values: [String: String] = [
            "fre": "fr", "ger": "de", "chi": "zh", "dut": "nl", "cze": "cs",
            "gre": "el", "rum": "ro", "per": "fa", "tib": "bo", "wel": "cy"
        ]
        let english = Locale(identifier: "en")
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let code = language.identifier(.alpha2), code.count == 2,
                  let name = english.localizedString(forLanguageCode: code) else { continue }
            values[name.lowercased()] = code
        }
        return values
    }()

    static func code(_ tag: String?, title: String = "") -> String? {
        if let tag {
            let value = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let named = names[value] { return named }
            let primary = String(value.prefix { $0.isLetter })
            if let code = names[primary] ?? shortCode(primary) { return code }
        }
        let words = title.lowercased().split { !$0.isLetter }.map(String.init)
        // "Track 2 - [English]", "ENG - SDH" or an unlabelled stream.
        // Limit short tags to the leading field so codec names aren't languages.
        for word in words {
            if let code = names[word] { return code }
        }
        return words.first.flatMap(shortCode)
    }

    private static func shortCode(_ value: String) -> String? {
        guard (2...3).contains(value.count),
              let result = Locale.LanguageCode(value).identifier(.alpha2), result.count == 2 else { return nil }
        return result
    }

    static func commentary(_ title: String) -> Bool {
        title.localizedCaseInsensitiveContains("commentary")
    }

    static func forced(_ title: String) -> Bool {
        title.range(of: #"(?i)\b(?:forced|signs?|songs?)\b"#, options: .regularExpression) != nil
    }

    /// Choose ordinary dialogue before an audio-description mix or commentary.
    /// Selection is by actual track, never by the order of a language hint list.
    static func audioIndex(in tracks: [AudioTrack], language: String) -> Int? {
        let target = code(language) ?? "en"
        let matching = tracks.indices.filter {
            tracks[$0].language == target && !commentary(tracks[$0].title)
        }
        return matching.first(where: { !tracks[$0].descriptive }) ?? matching.first
    }

    static func confidence(_ languages: [String], for preferred: String) -> Int {
        if languages.contains(preferred) { return 2 }
        return languages.isEmpty || languages.contains("und") ? 1 : 0
    }

    /// Stable sort preserves the configured server order within each group.
    /// A user's saved version wins over a native-format hint, but not over a
    /// known match for their audio and caption preferences.
    static func ordered(_ versions: [MediaVersion], audio: String, subtitles: String) -> [MediaVersion] {
        let dialogue = code(audio) ?? "en"
        let captions = code(subtitles) ?? "en"
        func priority(_ version: MediaVersion) -> (Int, Bool, Bool, Bool) {
            (confidence(version.audioLanguages, for: dialogue), version.subtitleLanguages.contains(captions),
             version.preferred, version.recommended)
        }
        return versions.sorted {
            let left = priority($0), right = priority($1)
            if left.0 != right.0 { return left.0 > right.0 }
            if left.1 != right.1 { return left.1 }
            if left.2 != right.2 { return left.2 }
            return left.3 && !right.3
        }
    }
}

struct AudioTrack: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let language: String?
    let descriptive: Bool

    init(id: String, title: String, language: String?, descriptive: Bool = false) {
        self.id = id
        self.title = title
        self.language = PlaybackLanguage.code(language, title: title)
        self.descriptive = descriptive ||
            title.range(of: #"(?i)\b(?:audio description|descriptive|described|AD)\b"#, options: .regularExpression) != nil
    }
}
