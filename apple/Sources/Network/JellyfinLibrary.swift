// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// The wire structs deliberately use the server's capitalisation. Only fields
// needed by the app make it past decoding into MediaItem.
private struct ItemList: Decodable {
    let Items: [Item]
    let TotalRecordCount: Int?
    let StartIndex: Int?

    func media(includeActivity: Bool) -> [MediaItem] {
        var seen = Set<String>()
        return Items.compactMap { $0.media(includeActivity: includeActivity) }.filter { seen.insert($0.id).inserted }
    }

    func nextOffset(from offset: Int) -> Int? {
        // Advance by the raw count even when a folder or duplicate was skipped.
        guard !Items.isEmpty, let total = TotalRecordCount, offset < total,
              Items.count < total - offset else { return nil }
        return offset + Items.count
    }
}

private struct Item: Decodable {
    struct Extras: Decodable { let genreRequired: Bool? }
    struct Person: Decodable { let Name: String?; let `Type`: String? }
    struct Trailer: Decodable { let Url: String? }
    struct WatchState: Decodable {
        let IsFavorite: Bool?
        let Played: Bool?
        let PlaybackPositionTicks: Double?
        let PlayedPercentage: Double?
    }
    struct Images: Decodable { let Primary: String?; let Thumb: String?; let Logo: String? }
    struct Providers: Decodable { let Imdb: String?; let Tmdb: String? }

    let Id: String?
    let Name: String?
    let `Type`: String?
    let Path: String?
    let CollectionType: String?
    let aiostreams: Extras?
    let Overview: String?
    let ProductionYear: Int?
    let CommunityRating: Double?
    let OfficialRating: String?
    let Genres: [String]?
    let People: [Person]?
    let RemoteTrailers: [Trailer]?
    let RunTimeTicks: Double?
    let UserData: WatchState?
    let SeriesId: String?
    let SeriesName: String?
    let SeasonId: String?
    let ParentIndexNumber: Int?
    let IndexNumber: Int?
    let ImageTags: Images?
    let SeriesPrimaryImageTag: String?
    let BackdropImageTags: [String]?
    let ParentBackdropImageTags: [String]?
    let ParentBackdropItemId: String?
    let ParentLogoItemId: String?
    let ParentLogoImageTag: String?
    let LocationType: String?
    let ProviderIds: Providers?

    var library: Library? {
        guard let id = Id, !id.isEmpty, let name = Name, !name.isEmpty else { return nil }
        let kind: MediaKind?
        switch CollectionType?.lowercased() {
        case "movies": kind = .movie
        case "tvshows": kind = .series
        case "boxsets": kind = .collection
        case nil, "", "mixed": kind = nil
        default: return nil
        }
        return Library(id: id, name: name, kind: kind, genreRequired: aiostreams?.genreRequired == true,
                       isCollectionView: kind == .collection)
    }

    /// Never inject catalog IDs. Prefer the US rows offered by the user's own
    /// profile, preserving the server's order within each group.
    var isUSCatalog: Bool {
        let name = ((Name ?? "") + " " + (Path ?? "")).replacingOccurrences(of: "_", with: " ")
        return name.contains("🇺🇸") || name.range(
            of: #"(?i)\b(?:U\.?S\.?A?|United States(?: of America)?)\b"#,
            options: .regularExpression
        ) != nil
    }

    func media(includeActivity: Bool) -> MediaItem? {
        guard let id = Id, !id.isEmpty, let name = Name, !name.isEmpty else { return nil }
        let kind: MediaKind
        switch Type?.lowercased() {
        case "movie": kind = .movie
        case "series": kind = .series
        case "episode": kind = .episode
        case "season": kind = .season
        case "boxset": kind = .collection
        default: return nil
        }
        let trailers = (RemoteTrailers ?? []).compactMap { trailer -> URL? in
            guard let text = trailer.Url, let url = URL(string: text),
                  JellyfinClient.isSecure(url) else { return nil }
            return url
        }
        let nativeTrailer = trailers.first { ["mp4", "mov", "m4v", "m3u8"].contains($0.pathExtension.lowercased()) }
        let primaryFromShow = kind == .episode && SeriesId != nil
        let parentBackdrop = BackdropImageTags?.first == nil && ParentBackdropItemId != nil
        let activity = includeActivity ? UserData : nil
        let position = max(0, activity?.PlaybackPositionTicks ?? 0) / 10_000_000
        var duration = max(0, RunTimeTicks ?? 0) / 10_000_000
        // Some catalog entries omit runtime even though the saved play session
        // provides both elapsed time and the fraction watched.
        if duration == 0, position > 0, let percent = activity?.PlayedPercentage, percent > 0, percent <= 100 {
            let inferred = position * 100 / percent
            if inferred.isFinite { duration = inferred }
        }
        let cast = (People ?? []).filter { $0.Type == nil || $0.Type?.lowercased() == "actor" }.compactMap(\.Name)
        return MediaItem(
            id: id, name: name, kind: kind, overview: Overview ?? "", year: ProductionYear,
            rating: CommunityRating, certification: OfficialRating, genres: Genres ?? [], cast: cast,
            duration: duration, position: position,
            favorite: activity?.IsFavorite ?? false, played: activity?.Played ?? false,
            seriesID: SeriesId, seriesName: SeriesName, seasonID: SeasonId,
            seasonNumber: kind == .season ? IndexNumber : ParentIndexNumber,
            episodeNumber: kind == .episode ? IndexNumber : nil,
            posterID: primaryFromShow ? SeriesId : id, backdropID: parentBackdrop ? ParentBackdropItemId : id,
            posterTag: primaryFromShow ? SeriesPrimaryImageTag : ImageTags?.Primary,
            backdropTag: parentBackdrop ? ParentBackdropImageTags?.first : BackdropImageTags?.first,
            thumbnailTag: kind == .episode ? ImageTags?.Primary : ImageTags?.Thumb,
            trailer: nativeTrailer ?? trailers.first,
            logoTag: ImageTags?.Logo ?? ParentLogoImageTag,
            logoID: ImageTags?.Logo == nil ? ParentLogoItemId : id,
            isVirtual: LocationType == "Virtual",
            imdbID: ProviderIds?.Imdb, tmdbID: ProviderIds?.Tmdb
        )
    }
}

extension JellyfinClient {
    private func items(_ path: [String] = ["Items"], _ fields: [String: String] = [:]) async throws -> ItemList {
        var query = fields
        query["userId"] = try signedIn.userID
        if path.first != "UserViews", path.first != "Genres" {
            query["Fields"] = [fields["Fields"], "ProviderIds"].compactMap { $0 }.joined(separator: ",")
            if !includeServerActivity { query["EnableUserData"] = "false" }
        }
        let data = try await send(path, query: query)
        return try decode(ItemList.self, data)
    }

    func libraries() async throws -> [Library] {
        let views = try await items(["UserViews"])
        var seen = Set<String>()
        var preferred = [Library]()
        var other = [Library]()
        for view in views.Items {
            guard let library = view.library, seen.insert(library.id).inserted else { continue }
            if view.isUSCatalog { preferred.append(library) }
            else { other.append(library) }
        }
        return preferred + other
    }

    func genres(in library: Library) async throws -> [CatalogGenre] {
        let result = try await items(["Genres"], ["ParentId": library.id])
        var seen = Set<String>()
        return result.Items.compactMap { row in
            guard let id = row.Id, !id.isEmpty, let name = row.Name, !name.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return CatalogGenre(id: id, name: name, isUS: row.isUSCatalog)
        }
    }

    func browse(_ library: Library, offset: Int, limit: Int) async throws -> MediaPage {
        let start = max(0, offset)
        var query = [
            "ParentId": library.id, "StartIndex": String(start), "Limit": String(min(max(limit, 1), 100)),
            "Recursive": "true", "EnableTotalRecordCount": "true"
        ]
        switch library.kind {
        case .movie: query["IncludeItemTypes"] = "Movie"
        case .series: query["IncludeItemTypes"] = "Series"
        // A BoxSet node itself holds films and series, unlike a library of BoxSets.
        case .collection: if library.isCollectionView { query["IncludeItemTypes"] = "BoxSet" }
        default: query["IncludeItemTypes"] = "Movie,Series"
        }
        if library.unwatchedOnly { query["Filters"] = "IsUnplayed" }
        if let id = library.genreID {
            query["GenreIds"] = id
        } else if library.genreRequired {
            let choices = try await genres(in: library)
            let selected = choices.first(where: \.isUS) ?? choices.first(where: \.isNone) ?? choices.first
            guard let genre = selected else { return MediaPage(items: []) }
            query["GenreIds"] = genre.id
        }
        let page = try await items(["Items"], query)
        return MediaPage(items: page.media(includeActivity: includeServerActivity), nextOffset: page.nextOffset(from: start))
    }

    func resume() async throws -> [MediaItem] {
        try await items(["UserItems", "Resume"], ["Limit": "24", "MediaTypes": "Video"]).media(includeActivity: includeServerActivity)
    }

    func nextUp(seriesID: String?) async throws -> [MediaItem] {
        var query = ["Limit": "24", "EnableResumable": "false"]
        if let seriesID { query = ["SeriesId": seriesID, "Limit": "1"] }
        return try await items(["Shows", "NextUp"], query).media(includeActivity: includeServerActivity)
    }

    /// Favorites and season pickers need the entire list, even when the server
    /// returns fewer rows than requested. Deduplicate after counting raw rows.
    private func allItems(_ path: [String], query: [String: String], limit: Int) async throws -> [MediaItem] {
        var fields = query
        fields["EnableTotalRecordCount"] = "true"
        fields["Limit"] = String(limit)
        var offset: Int? = 0
        var all = [MediaItem]()
        var seen = Set<String>()
        while let start = offset {
            fields["StartIndex"] = String(start)
            let page = try await items(path, fields)
            // A server ignoring StartIndex must not keep returning its first page.
            if let actual = page.StartIndex, actual != start { break }
            let additions = page.media(includeActivity: includeServerActivity).filter { seen.insert($0.id).inserted }
            if start > 0, page.StartIndex == nil, additions.isEmpty { break }
            all.append(contentsOf: additions)
            offset = page.nextOffset(from: start)
        }
        return all
    }

    func favorites() async throws -> [MediaItem] {
        try await allItems(["Items"], query: [
            "Filters": "IsFavorite", "IncludeItemTypes": "Movie,Series", "Recursive": "true"
        ], limit: 100)
    }

    func setFavorite(itemID: String, favorite: Bool) async throws {
        try await send(
            ["UserFavoriteItems", itemID], method: favorite ? "POST" : "DELETE",
            query: ["userId": signedIn.userID]
        )
    }

    func search(_ term: String) async throws -> [MediaItem] {
        let text = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return [] }
        return try await items(["Items"], [
            "SearchTerm": text, "Recursive": "true", "IncludeItemTypes": "Movie,Series", "Limit": "48"
        ]).media(includeActivity: includeServerActivity)
    }

    func item(id: String) async throws -> MediaItem {
        // The single-item route can resolve every addon on open. The IDs route
        // asks only for detail metadata until the user actually chooses Play.
        let details = try await items(["Items"], [
            "Ids": id, "Fields": "Overview,Genres,People,RemoteTrailers,ProductionLocations,Taglines,Studios"
        ])
        guard let result = details.media(includeActivity: includeServerActivity).first(where: { $0.id == id }) else { throw ServiceError.unavailable }
        return result
    }

    func seasons(seriesID: String) async throws -> [MediaItem] {
        try await items(["Shows", seriesID, "Seasons"]).media(includeActivity: includeServerActivity)
    }

    func episodes(seriesID: String, seasonID: String) async throws -> [MediaItem] {
        try await allItems(["Shows", seriesID, "Episodes"], query: ["SeasonId": seasonID], limit: 1_000)
    }

    func similar(itemID: String) async throws -> [MediaItem] {
        try await items(["Items", itemID, "Similar"], ["Limit": "20"]).media(includeActivity: includeServerActivity)
    }

    func artwork(for item: MediaItem, kind: ArtKind, width: Int) async throws -> Data {
        let id: String
        let imageType: String
        let tag: String?
        switch kind {
        case .poster:
            id = item.posterID ?? item.id
            tag = item.posterTag
            imageType = "Primary"
        case .backdrop:
            id = item.backdropID ?? item.id
            tag = item.backdropTag
            imageType = "Backdrop"
        case .logo:
            guard let logo = item.logoTag, !logo.isEmpty else { throw ServiceError.missingArt }
            id = item.logoID ?? item.id
            imageType = "Logo"
            tag = logo
        case .thumbnail:
            id = item.id
            tag = item.thumbnailTag
            imageType = item.kind == .episode ? "Primary" : "Thumb"
        }
        var path = ["Items", id, "Images", imageType]
        if kind == .backdrop { path.append("0") }
        var query = ["maxWidth": String(min(max(width, 1), 2560))]
        query["tag"] = tag
        do {
            let data = try await send(path, query: query, kind: .artwork, timeout: 18)
            guard !data.isEmpty else { throw ServiceError.missingArt }
            return data
        } catch ServiceError.http(404) { throw ServiceError.missingArt }
    }
}
