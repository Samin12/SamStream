// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum ServerAddress {
    /// The public community instance listed by AIOStreams. It contains no profile identifier.
    static let community = "https://aiostreamsfortheweebsstable.midnightignite.me/jellyfin"

    static func parse(_ input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              !trimmed.contains("\\"), !trimmed.contains("%"),
              var parts = URLComponents(string: trimmed.contains("://") ? trimmed : "https://" + trimmed),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw ServiceError.invalidServer }
        var segments = parts.path.split(separator: "/").map(String.init)
        guard !segments.contains(where: { $0 == "." || $0 == ".." || $0.contains(":") }),
              !segments.contains(where: { ["stremio", "configure", "manifest.json"].contains($0.lowercased()) })
        else { throw ServiceError.invalidServer }
        // Accept a URL copied from the matching web app but never take a token from it.
        if segments.last?.lowercased() == "index.html", segments.dropLast().last?.lowercased() == "web" {
            segments.removeLast()
        }
        if segments.last?.lowercased() == "web" { segments.removeLast() }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.path = segments.isEmpty ? "/jellyfin" : "/" + segments.joined(separator: "/")
        guard let url = parts.url else { throw ServiceError.invalidServer }
        return url
    }
}

func displayMessage(_ error: Error) -> String {
    if let error = error as? ViewerError { return error.localizedDescription }
    if let error = error as? ServiceError { return error.localizedDescription }
    if let error = error as? SessionStorageError { return error.localizedDescription }
    return "Something went wrong. Please try again."
}

enum SessionStorageError: LocalizedError {
    case read, save, clear
    var errorDescription: String? {
        switch self {
        case .read: "Can’t read your session. Unlock your device and try again."
        case .save: "Couldn’t save your session to Keychain. Check that your device is unlocked."
        case .clear: "Couldn’t remove your session from Keychain. Unlock your device and try again."
        }
    }
}
