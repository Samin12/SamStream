// SPDX-License-Identifier: AGPL-3.0-only
import CryptoKit
import Foundation

/// A service belongs to one viewer for its entire lifetime, including any
/// final playback reports still in flight when the library changes viewers.
actor ViewerMediaService: MediaService {
    private let base: any MediaService
    private let profile: ViewerProfile
    private let store: ViewerStore
    private var catalog: [String: MediaItem] = [:]
    private var cacheOrder: [String] = []
    private var oldest = 0

    init(base: any MediaService, profile: ViewerProfile, store: ViewerStore) {
        self.base = base
        self.profile = profile
        self.store = store
    }

    func libraries() async throws -> [Library] { try await base.libraries() }
    func genres(in library: Library) async throws -> [CatalogGenre] { try await base.genres(in: library) }

    func browse(_ library: Library, offset: Int, limit: Int) async throws -> MediaPage {
        if profile.isPrimary {
            let page = try await base.browse(library, offset: offset, limit: limit)
            for item in page.items where item.playable { cache(item) }
            return page
        }
        var source = library
        // A server-side IsUnplayed filter would hide the owner's watched titles.
        source.unwatchedOnly = false
        var start = max(0, offset)
        while true {
            try Task.checkCancellation()
            let page = try await base.browse(source, offset: start, limit: limit)
            let items = try overlay(page.items).filter { !library.unwatchedOnly || !$0.played }
            guard let next = page.nextOffset, next > start else { return MediaPage(items: items) }
            if !items.isEmpty { return MediaPage(items: items, nextOffset: next) }
            start = next
        }
    }

    func search(_ term: String) async throws -> [MediaItem] { try overlay(await base.search(term)) }

    func item(id: String) async throws -> MediaItem {
        try overlay([await base.item(id: id)])[0]
    }

    func similar(itemID: String) async throws -> [MediaItem] { try overlay(await base.similar(itemID: itemID)) }
    func seasons(seriesID: String) async throws -> [MediaItem] { try overlay(await base.seasons(seriesID: seriesID)) }
    func episodes(seriesID: String, seasonID: String) async throws -> [MediaItem] {
        try overlay(await base.episodes(seriesID: seriesID, seasonID: seasonID))
    }

    func artwork(for item: MediaItem, kind: ArtKind, width: Int) async throws -> Data {
        try await base.artwork(for: item, kind: kind, width: width)
    }

    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream {
        try await base.resolve(itemID: itemID, versionID: versionID)
    }

    func subtitle(_ track: SubtitleTrack) async throws -> Data { try await base.subtitle(track) }

    func versions(itemID: String, refresh: Bool) async throws -> [MediaVersion] {
        var versions = try await base.versions(itemID: itemID, refresh: refresh)
        // A missing or unreadable preference must never block a live listing.
        let records = try? read()
        let entry = records?[key(itemID)] ?? catalog[itemID].flatMap { records?.match($0) }
        let preferred = entry?.version?.match(in: versions)
        for index in versions.indices { versions[index].preferred = index == preferred }
        return versions
    }

    func rememberVersion(item: MediaItem, version: MediaVersion) async {
        guard item.playable, !version.id.isEmpty else { return }
        cache(item)
        // Only called once usable video has actually started. Opening the picker,
        // resolving an unplayable link or watching a trailer makes no selection.
        try? change(item) { $0.version = VersionChoice(version) }
    }

    func favorites() async throws -> [MediaItem] {
        if profile.isPrimary { return try overlay(await base.favorites()) }
        return try read().values.filter { $0.saved != nil }
            .sorted { ($0.saved ?? .distantPast) > ($1.saved ?? .distantPast) }.map(\.media)
    }

    func setFavorite(itemID: String, favorite: Bool) async throws {
        if profile.isPrimary { return try await base.setFavorite(itemID: itemID, favorite: favorite) }
        let item = try await metadata(for: itemID)
        try change(item) { $0.saved = favorite ? Date() : nil }
    }

    func report(_ update: PlaybackUpdate) async throws {
        if profile.isPrimary { return try await base.report(update) }
        guard update.position.isFinite, update.duration.isFinite else { throw ServiceError.malformed }
        let item = try await metadata(for: update.itemID)
        guard item.playable else { throw ServiceError.unavailable }
        try change(item) { entry in
            if update.duration > 0 { entry.duration = update.duration }
            entry.played = update.finished || (entry.duration > 0 && update.position >= entry.duration)
            entry.position = entry.played ? 0 : max(0, update.position)
            entry.viewed = Date()
        }
    }

    func resume() async throws -> [MediaItem] {
        if profile.isPrimary { return try overlay(await base.resume()) }
        return try recent().filter { !$0.played && $0.position > 0 }
    }

    func nextUp(seriesID: String?) async throws -> [MediaItem] {
        if profile.isPrimary { return try overlay(await base.nextUp(seriesID: seriesID)) }
        let episodes = try recent().filter { $0.kind == .episode && $0.seriesID != nil }
        if let seriesID {
            guard let current = episodes.first(where: { $0.seriesID == seriesID }) else { return [] }
            if !current.played { return [current] }
            return try await following(current).map { [$0] } ?? []
        }

        // Resume supplies in-progress episodes separately. Limit concurrent season
        // requests, retain recency order and tolerate one unavailable series.
        let completed = Array(episodes.filter(\.played).prefix(24))
        var results: [MediaItem] = []
        for first in stride(from: 0, to: completed.count, by: 4) {
            try Task.checkCancellation()
            let group = completed[first..<min(first + 4, completed.count)]
            let batch = await withTaskGroup(of: (Int, MediaItem?).self) { tasks in
                for (index, episode) in group.enumerated() {
                    tasks.addTask { (index, try? await self.following(episode)) }
                }
                var items = [MediaItem?](repeating: nil, count: group.count)
                for await (index, item) in tasks { items[index] = item }
                return items.compactMap { $0 }
            }
            results += batch
        }
        try Task.checkCancellation()
        return results
    }

    private func following(_ episode: MediaItem) async throws -> MediaItem? {
        try await NextEpisode.after(episode, service: self, skipPlayed: true)
    }

    private func recent() throws -> [MediaItem] {
        var seen = Set<String>()
        // Deduplicate before filtering out finished videos. Finishing a later
        // episode shouldn't resurrect an abandoned earlier one on Home.
        return try read().values.filter { $0.viewed != nil }
            .sorted { ($0.viewed ?? .distantPast) > ($1.viewed ?? .distantPast) }
            .map(\.media).filter { seen.insert($0.seriesID ?? $0.id).inserted }
    }

    private func overlay(_ items: [MediaItem]) throws -> [MediaItem] {
        if profile.isPrimary {
            // Keep provider identities for version lookup across different catalogs.
            for item in items where item.playable { cache(item) }
            return items
        }
        let records = try read()
        return items.map { source in
            let local = records.match(source)
            var item = source
            item.played = local?.played ?? false
            item.position = local?.position ?? 0
            item.favorite = local?.saved != nil
            if let duration = local?.duration, duration > 0 { item.duration = duration }
            cache(item)
            return item
        }
    }

    private func cache(_ item: MediaItem) {
        if catalog[item.id] == nil {
            if cacheOrder.count < 1_024 {
                cacheOrder.append(item.id)
            } else {
                catalog[cacheOrder[oldest]] = nil
                cacheOrder[oldest] = item.id
                oldest = (oldest + 1) % cacheOrder.count
            }
        }
        var metadata = item
        metadata.trailer = nil
        metadata.overview = ""
        metadata.cast = []
        metadata.genres = []
        catalog[item.id] = metadata
    }

    private func metadata(for id: String) async throws -> MediaItem {
        if let item = catalog[id] { return item }
        if let saved = try read()[id] { return saved.media }
        let item = try await self.item(id: id)
        guard item.id == id else { throw ServiceError.unavailable }
        return item
    }

    // A previous player may finish asynchronously after this viewer reopens.
    // Serialize just the read, update and save across service instances.
    private static let writes = NSLock()
    private var snapshot: (bytes: Data, records: Records)?
    private func read() throws -> Records {
        guard let bytes = try store.readActivity(for: profile.id) else { return [:] }
        if let snapshot, snapshot.bytes == bytes { return snapshot.records }
        let records = try JSONDecoder().decode(Records.self, from: bytes)
        snapshot = (bytes, records)
        return records
    }

    private func key(_ id: String) -> String { profile.isPrimary ? digest(id) : id }

    private func change(_ item: MediaItem, apply: (inout Entry) -> Void) throws {
        try Self.writes.withLock {
            var records = try read()
            let id = key(item.id)
            let previous = records[id] ?? records.match(item)
            var record = try Entry(item: item, id: id, primary: profile.isPrimary, previous: previous)
            apply(&record)
            if let old = previous?.id, old != id { records[old] = nil }
            records[id] = record.saved == nil && record.viewed == nil && record.version == nil ? nil : record
            let bytes = try JSONEncoder().encode(records)
            try store.writeActivity(bytes, for: profile.id)
            snapshot = (bytes, records)
        }
    }
}

private typealias Records = [String: Entry]

private extension Dictionary where Key == String, Value == Entry {
    func match(_ item: MediaItem) -> Entry? {
        guard !isEmpty else { return nil }
        if let exact = self[item.id] { return exact }
        if let slot = Entry.episodeKey(item) {
            return values.first { entry in
                guard entry.slot == slot else { return false }
                if let a = entry.imdbID, let b = item.imdbID, a.lowercased() != b.lowercased() { return false }
                if let a = entry.tmdbID, let b = item.tmdbID, a != b { return false }
                return true
            }
        }
        guard item.kind == .movie || item.kind == .series,
              item.imdbID != nil || item.tmdbID != nil else { return nil }
        return values.first { $0.media.matches(item) }
    }
}

/// A deliberately small shelf snapshot. No trailer URLs, response bodies,
/// subtitle paths, media source identifiers or playback sessions are encoded.
private struct Entry: Codable {
    let id: String
    let kind: String
    var name: String?
    var year: Int?
    var imdbID: String?
    var tmdbID: String?
    var slot: String?
    var seriesID: String?
    var seriesName: String?
    var seasonID: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var saved: Date?
    var viewed: Date?
    var duration = 0.0
    var position = 0.0
    var played = false
    var version: VersionChoice?

    init(item: MediaItem, id: String, primary: Bool, previous: Entry?) throws {
        self.id = id
        kind = item.kind.rawValue
        version = previous?.version
        imdbID = Self.identifier(item.imdbID) ?? previous?.imdbID
        tmdbID = Self.identifier(item.tmdbID) ?? previous?.tmdbID
        slot = Self.episodeKey(item) ?? previous?.slot
        // The primary viewer's shelf and playback state live on the server.
        if primary { return }
        guard Self.identifier(id) != nil else { throw ServiceError.unsafeURL }
        name = Self.title(item.name) ?? previous?.name
        year = item.year ?? previous?.year
        seriesID = Self.identifier(item.seriesID) ?? previous?.seriesID
        seriesName = Self.title(item.seriesName) ?? previous?.seriesName
        seasonID = Self.identifier(item.seasonID) ?? previous?.seasonID
        seasonNumber = item.seasonNumber ?? previous?.seasonNumber
        episodeNumber = item.episodeNumber ?? previous?.episodeNumber
        saved = previous?.saved
        viewed = previous?.viewed
        duration = previous?.duration ?? (item.duration.isFinite ? max(0, item.duration) : 0)
        position = previous?.position ?? 0
        played = previous?.played ?? false
    }

    var media: MediaItem {
        let type = MediaKind(rawValue: kind) ?? .collection
        return MediaItem(id: id, name: name ?? type.title, kind: type, year: year, duration: duration,
                         position: position, favorite: saved != nil, played: played,
                         seriesID: seriesID, seriesName: seriesName, seasonID: seasonID,
                         seasonNumber: seasonNumber, episodeNumber: episodeNumber, posterID: seriesID ?? id,
                         imdbID: imdbID, tmdbID: tmdbID)
    }

    /// An episode may use its series' provider IDs. Never join by those alone.
    static func episodeKey(_ item: MediaItem) -> String? {
        guard item.kind == .episode, let series = item.seriesID, !series.isEmpty,
              let season = item.seasonNumber, let episode = item.episodeNumber else { return nil }
        return digest("\(series)\u{1f}\(season)\u{1f}\(episode)")
    }

    private static func identifier(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value != ".", value != "..", value.utf8.count <= 256,
              value.allSatisfy({ $0.isLetter || $0.isNumber || "-_.:".contains($0) }) else { return nil }
        return value
    }

    private static func title(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              !value.hasPrefix("/"), !value.hasPrefix("~/"), !value.contains("://"), !value.contains("\\"),
              value.range(of: #"(?i)(magnet:|(?:api[_-]?key|token|password)\s*[:=])"#,
                          options: .regularExpression) == nil
        else { return nil }
        return String(value.prefix(240))
    }
}

private func digest(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
}

/// Revalidate against fresh listings. Rotating IDs may still describe a unique
/// matching encode. Don't guess when multiple candidates share a label.
private struct VersionChoice: Codable {
    let id: String
    let signature: String
    let detail: String

    init(_ version: MediaVersion) {
        func normalize(_ text: String) -> String {
            text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        id = digest(version.id)
        signature = digest([version.name, version.quality ?? "", version.container ?? ""]
            .map(normalize).joined(separator: "\u{1f}"))
        detail = digest(normalize(version.detail))
    }

    func match(in versions: [MediaVersion]) -> Int? {
        let fresh = versions.map(VersionChoice.init)
        if let exact = fresh.firstIndex(where: { $0.id == id }) { return exact }
        let similar = fresh.indices.filter { fresh[$0].signature == signature }
        if similar.count == 1 { return similar.first }
        let detailed = similar.filter { fresh[$0].detail == detail }
        return detailed.count == 1 ? detailed.first : nil
    }
}
