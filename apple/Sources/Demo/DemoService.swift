// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// An in-memory profile for exploring SamStream without a server.
/// Never opens a network session, reads an account or writes to the Keychain.
actor DemoService: MediaService {
    private let catalog: DemoCatalog
    private var items: [String: MediaItem]
    private var recent: [String] = []

    init() {
        let catalog = DemoCatalog()
        self.catalog = catalog
        let all = catalog.movies + catalog.shows + catalog.seasons + catalog.episodes
        items = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

        // Synthetic starting examples, reset every time demo mode is entered.
        items["night"]?.position = 8
        items["worlds-s1-e1"]?.position = 18
        items["flare"]?.favorite = true
        items["lunar"]?.favorite = true
        items["flare"]?.position = 6
        items["mars"]?.position = 11
        items["pole"]?.position = 3
        recent = ["night", "worlds-s1-e1", "flare", "mars", "pole"]
    }

    func libraries() -> [Library] {
        [
            Library(id: "movies", name: "Movies · US", kind: .movie),
            Library(id: "shows", name: "TV Shows · US", kind: .series)
        ]
    }

    func genres(in library: Library) -> [CatalogGenre] {
        let source = library.kind == .movie ? catalog.movies : catalog.shows
        return Set(source.flatMap(\.genres)).sorted().map { CatalogGenre(id: $0, name: $0) }
    }

    func browse(_ library: Library, offset: Int, limit: Int) throws -> MediaPage {
        let originals: [MediaItem]
        switch library.id {
        case "movies": originals = catalog.movies
        case "shows": originals = catalog.shows
        default: throw ServiceError.unavailable
        }
        let filtered = originals.compactMap { items[$0.id] }.filter { item in
            let inGenre = library.genreID.map { item.genres.contains($0) } ?? true
            return inGenre && (!library.unwatchedOnly || !item.played)
        }
        let start = min(max(0, offset), filtered.count)
        let page = Array(filtered.dropFirst(start).prefix(max(0, limit)))
        let end = start + page.count
        return MediaPage(items: page, nextOffset: end < filtered.count && !page.isEmpty ? end : nil)
    }

    func resume() -> [MediaItem] {
        recent.compactMap { items[$0] }.filter { !$0.played && $0.position > 0 }
    }

    func nextUp(seriesID: String?) -> [MediaItem] {
        let startedSeries = Set(recent.compactMap { items[$0]?.seriesID })
        return catalog.shows.compactMap { series in
            guard seriesID.map({ $0 == series.id }) ?? startedSeries.contains(series.id) else { return nil }
            return catalog.episodes.lazy
                .filter { $0.seriesID == series.id }
                .compactMap { self.items[$0.id] }
                .first { !$0.played }
        }
    }

    func favorites() -> [MediaItem] {
        (catalog.movies + catalog.shows + catalog.episodes)
            .compactMap { items[$0.id] }.filter(\.favorite)
    }

    func setFavorite(itemID: String, favorite: Bool) throws {
        guard items[itemID] != nil else { throw ServiceError.unavailable }
        items[itemID]?.favorite = favorite
    }

    func search(_ term: String) -> [MediaItem] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let titles = (catalog.movies + catalog.shows).compactMap { items[$0.id] }
        let matches = titles.filter { $0.name.localizedStandardContains(query) }
        return matches + titles.filter { item in
            !item.name.localizedStandardContains(query) &&
                (item.overview.localizedStandardContains(query) ||
                 item.genres.contains { $0.localizedStandardContains(query) })
        }
    }

    func item(id: String) throws -> MediaItem {
        guard let value = items[id] else { throw ServiceError.unavailable }
        return value
    }

    func seasons(seriesID: String) -> [MediaItem] {
        catalog.seasons.filter { $0.seriesID == seriesID }
    }

    func episodes(seriesID: String, seasonID: String) -> [MediaItem] {
        catalog.episodes.filter { $0.seriesID == seriesID && $0.seasonID == seasonID }
            .compactMap { items[$0.id] }
    }

    func similar(itemID: String) throws -> [MediaItem] {
        let source = try item(id: itemID)
        let originals = source.kind == .movie ? catalog.movies : catalog.shows
        return originals.filter { $0.id != itemID && $0.id != source.seriesID }.compactMap { items[$0.id] }
    }

    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data {
        guard kind != .logo, let record = items[item.id],
              let id = kind == .poster ? record.posterID : record.backdropID,
              let url = DemoCatalog.file(id + (kind == .poster ? "-poster" : "-backdrop"), "jpg")
        else { throw ServiceError.missingArt }
        return try Data(contentsOf: url)
    }

    func versions(itemID: String, refresh: Bool) throws -> [MediaVersion] {
        guard let clip = catalog.clips[itemID] else { throw ServiceError.noStream }
        var choices = [
            MediaVersion(id: "hd", name: "High definition", detail: "H.264 · Stereo · Offline",
                         container: "mp4", quality: "720p", recommended: true),
            MediaVersion(id: "sd", name: "Standard definition", detail: "H.264 · Mono · Offline",
                         container: "mp4", quality: "360p")
        ]
        if let detail = clip.matroskaDetail {
            choices.append(MediaVersion(id: "mkv", name: "Matroska (MKV)", detail: detail,
                                        container: "mkv", quality: "720p"))
        }
        return choices
    }

    func resolve(itemID: String, versionID: String) throws -> ResolvedStream {
        guard let clip = catalog.clips[itemID],
              let version = try versions(itemID: itemID, refresh: false).first(where: { $0.id == versionID }),
              let container = version.container,
              let video = DemoCatalog.file(clip.id + "-" + version.id, container) else {
            throw ServiceError.noStream
        }
        // MKV samples exercise the player's embedded track discovery exclusively.
        var tracks: [SubtitleTrack] = []
        if container == "mp4", let url = DemoCatalog.file(clip.id, "vtt") {
            tracks.append(SubtitleTrack(id: clip.id, name: "English · Descriptive", url: url, format: "vtt", language: "en"))
        }
        return ResolvedStream(url: video, sourceID: versionID, playSessionID: UUID().uuidString,
                              subtitles: tracks, duration: clip.seconds)
    }

    func subtitle(_ track: SubtitleTrack) throws -> Data {
        guard let clip = catalog.clips[track.id], let url = DemoCatalog.file(clip.id, "vtt"),
              url == track.url else { throw ServiceError.unsafeURL }
        return try Data(contentsOf: url)
    }

    func report(_ update: PlaybackUpdate) throws {
        guard var current = items[update.itemID], current.playable else { throw ServiceError.unavailable }
        guard update.position.isFinite else { throw ServiceError.malformed }
        let finished = update.finished || update.position >= current.duration
        current.played = finished
        current.position = finished ? 0 : max(0, update.position)
        items[current.id] = current
        recent.removeAll { $0 == current.id }
        recent.insert(current.id, at: 0)
    }
}
