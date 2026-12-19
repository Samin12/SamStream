// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A single menu across AVKit's embedded options and the current source's
/// server tracks. Native indices are meaningful only for this AVPlayerItem.
struct CaptionChoice: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case native(Int)
        case server(SubtitleTrack)
    }
    let source: Source
    let title: String
    let language: String?
    let forced: Bool
    let suggested: Bool
    let generated: Bool
    var id: String {
        switch source {
        case .native(let index): return "av:\(index)"
        case .server(let track): return track.id
        }
    }

    init(_ track: SubtitleTrack) {
        source = .server(track)
        title = track.name
        language = track.language
        forced = track.isForced
        suggested = track.isDefault
        generated = false
    }

    init(index: Int, title: String, language: String?, forced: Bool, suggested: Bool, generated: Bool = false) {
        source = .native(index)
        self.title = title
        self.language = language
        self.forced = forced
        self.suggested = suggested
        self.generated = generated
    }

    static let languageKey = "playback.captionLanguage"
    static let autoplayKey = "playback.nextEpisode"
    static let languages = [
        "en", "ar", "bn", "de", "es", "fr", "hi", "it", "ja", "ko", "pt", "tr", "ur", "zh"
    ]

    /// Keep server order for ties. Prefer a complete translation, then a
    /// signs-only track if that's all the profile offers in the selected language.
    static func ordered(_ choices: [Self], language: String) -> [Self] {
        let preferred = code(language) ?? "en"
        let scored: [(track: Self, score: Int)] = choices.map { ($0, $0.rank(preferred)) }
        let sorted = scored.sorted { lhs, rhs in lhs.score > rhs.score }
        return sorted.map { $0.track }
    }

    private static func code(_ text: String?) -> String? {
        guard let text else { return nil }
        let word = String(text.lowercased().prefix { $0.isLetter })
        if word == "eng" || word == "english" { return "en" }
        guard word.count == 2 || word.count == 3, word != "und" else { return nil }
        return Locale.Language(identifier: word).languageCode?.identifier(.alpha2) ?? word
    }

    private func rank(_ preferred: String) -> Int {
        let label = title.lowercased()
        let tokens = label.split { !$0.isLetter }.map(String.init)
        let preferredName = Locale(identifier: "en").localizedString(forLanguageCode: preferred)?.lowercased()
        let exact = Self.code(language) == preferred || tokens.contains(preferredName ?? preferred)
            || tokens.first.flatMap(Self.code) == preferred
        var score = exact ? 100 : (Self.code(language) == "en" ? 35 : 0)
        if suggested { score += 16 }
        if forced || tokens.contains("forced") || tokens.contains("signs") { score -= 72 }
        if tokens.contains("commentary") { score -= 125 }
        if case .native = source { score += 4 }
        // Apple can offer a synthetic "Transcribed" option even for a file
        // with no dialogue. Use it only as a fallback to actual subtitle tracks.
        if generated { score -= 250 }
        return score
    }
}
