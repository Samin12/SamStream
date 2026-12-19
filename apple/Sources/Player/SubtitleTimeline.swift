// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Plain text from a server-provided WebVTT or SubRip track. No HTML rendering,
/// external fonts or scripts. Searching the timeline also works after a seek.
struct SubtitleTimeline: Sendable {
    private struct Cue: Sendable {
        let start: Double
        let end: Double
        let text: String
        var latestEnd: Double = 0
    }

    private var cues: [Cue] = []

    init?(data: Data) {
        guard !data.isEmpty, data.count <= 4 * 1_024 * 1_024 else { return nil }
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { return nil }
        let normalized = text
            .replacingOccurrences(of: "\u{feff}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var block: [Substring] = []
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) {
                if let cue = Self.parse(block) { cues.append(cue) }
                block.removeAll(keepingCapacity: true)
            } else {
                block.append(line)
            }
        }
        if let cue = Self.parse(block) { cues.append(cue) }
        guard !cues.isEmpty else { return nil }
        cues.sort { $0.start < $1.start }
        // Prefix maxima let us stop scanning backward even when cues overlap.
        var latest: Double = 0
        for index in cues.indices {
            latest = max(latest, cues[index].end)
            cues[index].latestEnd = latest
        }
    }

    func text(at time: Double) -> String? {
        guard time.isFinite, time >= 0 else { return nil }
        var low = 0, high = cues.count
        while low < high {
            let mid = low + (high - low) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        var lines: [String] = []
        while low > 0 && cues[low - 1].latestEnd > time && lines.count < 4 {
            low -= 1
            if cues[low].end > time { lines.append(cues[low].text) }
        }
        return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
    }

    private static func parse(_ block: [Substring]) -> Cue? {
        guard let first = block.first, first != "NOTE", !first.hasPrefix("NOTE "),
              first != "STYLE", first != "REGION" else { return nil }
        let index = first.contains("-->") ? 0 : 1  // optional numeric or text cue identifier
        guard block.count >= index + 2 else { return nil }
        let timing = block[index].components(separatedBy: "-->")
        guard timing.count == 2,
              let start = seconds(timing[0].trimmingCharacters(in: .whitespaces)),
              let token = timing[1].split(whereSeparator: \.isWhitespace).first,
              let end = seconds(String(token)), end > start else { return nil }
        let text = block.dropFirst(index + 1).prefix(12).joined(separator: "\n")
        // Strip WebVTT voice/style spans, inline timestamps and SubRip overrides.
        let plain = String(text.prefix(2_048))
            .replacingOccurrences(of: #"<[^<>\n]+>|\{\\[^}\n]+\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : Cue(start: start, end: end, text: plain)
    }

    private static func seconds(_ time: String) -> Double? {
        let parts = time.split(omittingEmptySubsequences: false) { $0 == "," || $0 == "." }
        guard parts.count == 2, (1...3).contains(parts[1].count),
              parts[1].allSatisfy(\.isNumber), let fraction = Double("0." + parts[1]) else { return nil }
        let fields = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count),
              fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let minutes = Int(fields[fields.count - 2]), minutes < 60,
              let seconds = Int(fields[fields.count - 1]), seconds < 60,
              let hours = fields.count == 3 ? Int(fields[0]) : 0, hours < 1_000 else { return nil }
        return Double(hours * 3_600 + minutes * 60 + seconds) + fraction
    }
}
