// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum MediaKind: String, Hashable, Sendable, CaseIterable {
    case movie, series, season, episode, collection

    var title: String {
        switch self {
        case .movie: "Movie"
        case .series: "TV show"
        case .season: "Season"
        case .episode: "Episode"
        case .collection: "Collection"
        }
    }
}

enum ArtKind: String, Hashable, Sendable {
    case poster, backdrop, thumbnail, logo
}

struct MediaItem: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var kind: MediaKind
    var overview: String = ""
    var year: Int? = nil
    var rating: Double? = nil
    var certification: String? = nil
    var genres: [String] = []
    var cast: [String] = []
    var duration: Double = 0  // Seconds
    var position: Double = 0
    var favorite: Bool = false
    var played: Bool = false
    var seriesID: String? = nil
    var seriesName: String? = nil
    var seasonID: String? = nil
    var seasonNumber: Int? = nil
    var episodeNumber: Int? = nil
    var posterID: String? = nil
    var backdropID: String? = nil
    var posterTag: String? = nil
    var backdropTag: String? = nil
    var thumbnailTag: String? = nil
    var trailer: URL? = nil
    var logoTag: String? = nil
    var logoID: String? = nil
    var isVirtual = false
    var imdbID: String? = nil
    var tmdbID: String? = nil

    /// A title can arrive under different opaque IDs in Favorites, Discover
    /// and Search. Join only on a shared, non-conflicting provider identity.
    func matches(_ other: MediaItem) -> Bool {
        guard kind == other.kind else { return false }
        if id == other.id { return true }
        guard kind == .movie || kind == .series else { return false }
        if let left = imdbID, let right = other.imdbID, left.lowercased() != right.lowercased() { return false }
        if let left = tmdbID, let right = other.tmdbID, left != right { return false }
        if let imdb = imdbID?.lowercased(), imdb.hasPrefix("tt"), imdb.count > 2,
           imdb.dropFirst(2).allSatisfy(\.isNumber), imdb == other.imdbID?.lowercased() { return true }
        return tmdbID.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) && $0 == other.tmdbID } ?? false
    }

    var fraction: Double { duration > 0 ? min(max(0, position / duration), 1) : 0 }
    var playable: Bool { !isVirtual && (kind == .movie || kind == .episode) }
    var episodeLabel: String? {
        guard kind == .episode else { return nil }
        return [seasonNumber.map { "S\($0)" }, episodeNumber.map { "E\($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct Library: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var kind: MediaKind? = nil  // nil for mixed movie and TV catalogs
    var genreRequired = false
    var isCollectionView = false
    var genreID: String? = nil
    var unwatchedOnly = false
}

struct CatalogGenre: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var isUS = false
    var isNone: Bool { name.lowercased() == "none" }
}

struct MediaPage: Sendable {
    var items: [MediaItem]
    var nextOffset: Int? = nil
}

struct MediaVersion: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var detail: String = ""
    var container: String? = nil
    var quality: String? = nil
    var recommended: Bool = false
    var preferred = false
    /// Normalized language hints, never delivery URLs or raw track payloads.
    var audioLanguages: [String] = []
    var subtitleLanguages: [String] = []

    /// Compute these labels on demand. A playback probe can replace stale
    /// language hints without changing the format, size or saved identity.
    var displayDetail: String {
        func label(_ kind: String, _ codes: [String]) -> String {
            let names = codes.filter { $0 != "und" }.compactMap { Locale.current.localizedString(forLanguageCode: $0) }
            return names.isEmpty ? "" : "\(kind) \(names.joined(separator: ", "))"
        }
        return [detail, label("Audio", audioLanguages), label("Subtitles", subtitleLanguages)]
            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

struct SubtitleTrack: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var url: URL
    var format: String
    var language: String? = nil
    var isForced = false
    var isDefault = false
}

struct ResolvedStream: Sendable {
    var url: URL
    var sourceID: String
    var playSessionID: String
    var subtitles: [SubtitleTrack] = []
    var duration: Double = 0
    var playMethod: String = "DirectPlay"
    var audioLanguages: [String] = []
    var subtitleLanguages: [String] = []
}

struct PlaybackRequest: Identifiable, Sendable {
    let id = UUID()
    var item: MediaItem
    var previewURL: URL? = nil
    var startOver = false
    var chooseVersion = false
    var isPreview: Bool { previewURL != nil }
}

struct PlaybackUpdate: Sendable {
    enum Event: Sendable { case started, progress, stopped }
    var event: Event
    var itemID: String
    var sourceID: String
    var playSessionID: String
    var position: Double
    var duration: Double
    var paused: Bool
    var playMethod: String = "DirectPlay"
    var finished: Bool = false
    enum Reason: String, Sendable {
        case time = "TimeUpdate", pause = "Pause", resume = "Unpause", seek = "Seek", subtitle = "SubtitleTrackChange"
    }
    var reason: Reason = .time
}

protocol MediaService: Sendable {
    func libraries() async throws -> [Library]
    func genres(in library: Library) async throws -> [CatalogGenre]
    func browse(_ library: Library, offset: Int, limit: Int) async throws -> MediaPage
    func resume() async throws -> [MediaItem]
    func nextUp(seriesID: String?) async throws -> [MediaItem]
    func favorites() async throws -> [MediaItem]
    func setFavorite(itemID: String, favorite: Bool) async throws
    func search(_ term: String) async throws -> [MediaItem]
    func item(id: String) async throws -> MediaItem
    func seasons(seriesID: String) async throws -> [MediaItem]
    func episodes(seriesID: String, seasonID: String) async throws -> [MediaItem]
    func similar(itemID: String) async throws -> [MediaItem]
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) async throws -> Data
    func versions(itemID: String, refresh: Bool) async throws -> [MediaVersion]
    func rememberVersion(item: MediaItem, version: MediaVersion) async
    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream
    func subtitle(_ track: SubtitleTrack) async throws -> Data
    func report(_ update: PlaybackUpdate) async throws
}

extension MediaService {
    func genres(in library: Library) async throws -> [CatalogGenre] { [] }
    func rememberVersion(item: MediaItem, version: MediaVersion) async {}
}
