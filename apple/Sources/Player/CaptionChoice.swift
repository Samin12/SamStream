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
        forced = track.isForced || PlaybackLanguage.forced(track.name)
        suggested = track.isDefault
        generated = false
    }

    init(index: Int, title: String, language: String?, forced: Bool, suggested: Bool, generated: Bool = false) {
        source = .native(index)
        self.title = title
        self.language = language
        self.forced = forced || PlaybackLanguage.forced(title)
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
        let preferred = PlaybackLanguage.code(language) ?? "en"
        let scored: [(track: Self, score: Int)] = choices.map { ($0, $0.rank(preferred)) }
        let sorted = scored.sorted { lhs, rhs in lhs.score > rhs.score }
        return sorted.map { $0.track }
    }

    /// Leave other languages and commentary in the menu for explicit selection.
    func automatic(for preferred: String) -> Bool {
        guard !PlaybackLanguage.commentary(title) else { return false }
        let code = PlaybackLanguage.code(language, title: title)
        return code == preferred || (code == nil && generated)
    }

    private func rank(_ preferred: String) -> Int {
        var score = automatic(for: preferred) ? 100 : 0
        if suggested { score += 16 }
        if forced { score -= 72 }
        if PlaybackLanguage.commentary(title) { score -= 125 }
        if case .native = source { score += 4 }
        // Apple can offer a synthetic "Transcribed" option even for a file
        // with no dialogue. Use it only as a fallback to actual subtitle tracks.
        if generated { score -= 250 }
        return score
    }
}
