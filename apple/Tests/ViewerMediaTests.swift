// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

/// Everything in this catalog carries the signed-in viewer's activity. Even
/// reading a personal shelf is observable, so discarding its response cannot
/// make a leaking implementation pass.
private actor ViewerCatalog: MediaService {
    enum PersonalRequest: Equatable {
        case resume, next(String?), favorites, favorite(String, Bool), report(String, Double)
    }

    static let movies = Library(id: "movies", name: "Movies", kind: .movie)
    static let first = MediaVersion(id: "source-marker-1", name: "Cut A", container: "mp4", quality: "720p")
    static let second = MediaVersion(id: "source-marker-2", name: "Cut B", detail: "edition-marker",
                                     container: "mkv", quality: "1080p")
    private(set) var personal: [PersonalRequest] = []
    private(set) var pages: [(library: Library, offset: Int)] = []
    private var choices = [ViewerCatalog.first, ViewerCatalog.second]

    func libraries() -> [Library] { [Self.movies] }
    func item(id: String) -> MediaItem {
        var result = MediaItem(id: id, name: id, kind: .movie, duration: 300, position: 208,
                               favorite: true, played: true)
        result.trailer = URL(string: "https://trailer.invalid/preview?signature=trailer-marker")
        switch id {
        case "film", "alias", "conflict":
            result.imdbID = "tt900001"
            result.tmdbID = id == "conflict" ? "222" : "111"
        case "series":
            result.kind = .series
        case "season", "e1", "e2", "e3":
            result.kind = id == "season" ? .season : .episode
            result.seriesID = "series"
            result.seasonNumber = 1
            if result.kind == .episode {
                result.seasonID = "season"
                result.episodeNumber = Int(id.dropFirst())
            }
        default: break
        }
        return result
    }

    func browse(_ library: Library, offset: Int, limit: Int) -> MediaPage {
        pages.append((library, offset))
        if library.unwatchedOnly { return MediaPage(items: []) }
        switch offset {
        case 0: return MediaPage(items: [item(id: "film")], nextOffset: 7)
        case 7: return MediaPage(items: [], nextOffset: 19)
        case 19: return MediaPage(items: [item(id: "other")], nextOffset: 30)
        default: return MediaPage(items: [])
        }
    }

    func search(_ term: String) -> [MediaItem] { [item(id: "alias"), item(id: "conflict")] }
    func similar(itemID: String) -> [MediaItem] { [item(id: "other")] }
    func seasons(seriesID: String) -> [MediaItem] { [item(id: "season")] }
    func episodes(seriesID: String, seasonID: String) -> [MediaItem] {
        (1...3).map { item(id: "e\($0)") }
    }
    func resume() -> [MediaItem] {
        personal.append(.resume)
        return [item(id: "owner-history")]
    }
    func nextUp(seriesID: String?) -> [MediaItem] {
        personal.append(.next(seriesID))
        return [item(id: "e1")]
    }
    func favorites() -> [MediaItem] {
        personal.append(.favorites)
        return [item(id: "owner-saved")]
    }
    func setFavorite(itemID: String, favorite: Bool) { personal.append(.favorite(itemID, favorite)) }
    func report(_ update: PlaybackUpdate) { personal.append(.report(update.itemID, update.position)) }
    func replaceVersions(_ versions: [MediaVersion]) { choices = versions }
    func versions(itemID: String, refresh: Bool) -> [MediaVersion] { choices }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data { throw ServiceError.missingArt }
    func resolve(itemID: String, versionID: String) throws -> ResolvedStream { throw ServiceError.noStream }
    func subtitle(_ track: SubtitleTrack) throws -> Data { throw ServiceError.unavailable }
}

private struct Viewers {
    let host = ViewerCatalog()
    let store: ViewerStore
    let owner: ViewerProfile
    let guest: ViewerProfile

    init() throws {
        let store = ViewerStore()
        self.store = store
        owner = try XCTUnwrap(store.load().first(where: \.isPrimary))
        guest = try store.add(name: "Green", avatar: 2)
    }

    func client(_ profile: ViewerProfile) -> ViewerMediaService {
        ViewerMediaService(base: host, profile: profile, store: store)
    }

    func assertNoOwnerActivity(file: StaticString = #filePath, line: UInt = #line) async {
        let requests = await host.personal
        XCTAssertEqual(requests, [], file: file, line: line)
    }
}

final class ViewerMediaTests: XCTestCase {
    private func event(_ item: String, at seconds: Double, _ event: PlaybackUpdate.Event = .stopped,
                       finished: Bool = false) -> PlaybackUpdate {
        PlaybackUpdate(event: event, itemID: item, sourceID: "playback-source-marker",
                       playSessionID: "session-marker", position: seconds, duration: 300,
                       paused: event == .stopped, finished: finished)
    }

    func testPrimaryViewerStillUsesServerHistoryFavoritesAndProgress() async throws {
        let viewers = try Viewers()
        let service = viewers.client(viewers.owner)
        let film = try await service.item(id: "film")
        XCTAssertTrue(film.played && film.favorite)
        XCTAssertEqual(film.position, 208)
        let history = try await service.resume()
        let next = try await service.nextUp(seriesID: nil)
        let series = try await service.nextUp(seriesID: "series")
        let favorites = try await service.favorites()
        XCTAssertEqual(history.map(\.id), ["owner-history"])
        XCTAssertEqual(next.map(\.id), ["e1"])
        XCTAssertEqual(series, next)
        XCTAssertEqual(favorites.map(\.id), ["owner-saved"])
        try await service.setFavorite(itemID: film.id, favorite: false)
        try await service.report(event(film.id, at: 75))
        let requests = await viewers.host.personal
        XCTAssertEqual(requests, [.resume, .next(nil), .next("series"), .favorites,
                                  .favorite("film", false), .report("film", 75)])
    }

    func testLocalViewerStripsOwnerStateOnEveryCatalogRouteAndStartsWithEmptyShelves() async throws {
        let viewers = try Viewers()
        let service = viewers.client(viewers.guest)
        var rows = try await service.browse(ViewerCatalog.movies, offset: 0, limit: 1).items
        rows += try await service.search("film")
        rows.append(try await service.item(id: "series"))
        rows += try await service.seasons(seriesID: "series")
        rows += try await service.episodes(seriesID: "series", seasonID: "season")
        rows += try await service.similar(itemID: "film")
        XCTAssertEqual(rows.map(\.id), ["film", "alias", "conflict", "series", "season", "e1", "e2", "e3", "other"])
        for row in rows {
            XCTAssertFalse(row.favorite, row.id)
            XCTAssertFalse(row.played, row.id)
            XCTAssertEqual(row.position, 0, row.id)
        }
        let saved = try await service.favorites()
        let history = try await service.resume()
        let upcoming = try await service.nextUp(seriesID: nil)
        XCTAssertTrue(saved.isEmpty && history.isEmpty && upcoming.isEmpty)
        _ = try await service.nextUp(seriesID: "series")
        await viewers.assertNoOwnerActivity()
    }

    func testFavoritesAndProgressFollowProviderAliasesButNeverConflictingTitlesOrOtherViewers() async throws {
        let viewers = try Viewers()
        let service = viewers.client(viewers.guest)
        let film = try await service.item(id: "film")
        try await service.setFavorite(itemID: film.id, favorite: true)
        try await service.report(event(film.id, at: 0, .started))
        try await service.report(event(film.id, at: 34, .progress))
        try await service.report(event(film.id, at: 71))

        let reopened = viewers.client(viewers.guest)
        let saved = try await reopened.favorites()
        let history = try await reopened.resume()
        XCTAssertEqual(saved.map(\.id), ["film"])
        XCTAssertEqual(history.map(\.position), [71])
        let aliases = try await reopened.search("film")
        XCTAssertEqual(aliases.map(\.favorite), [true, false])
        XCTAssertEqual(aliases.map(\.position), [71, 0])
        try await reopened.setFavorite(itemID: "alias", favorite: false)
        let afterRemoval = try await reopened.favorites()
        let original = try await reopened.item(id: film.id)
        XCTAssertTrue(afterRemoval.isEmpty)
        XCTAssertFalse(original.favorite)
        XCTAssertEqual(original.position, 71)

        let another = viewers.client(try viewers.store.add(name: "Blue", avatar: 3))
        let separate = try await another.item(id: "alias")
        let separateHistory = try await another.resume()
        XCTAssertFalse(separate.favorite)
        XCTAssertEqual(separate.position, 0)
        XCTAssertTrue(separateHistory.isEmpty)
        await viewers.assertNoOwnerActivity()
    }

    func testUnwatchedFilteringSkipsLocallyWatchedAndEmptyPagesAndPreservesServerCursor() async throws {
        let viewers = try Viewers()
        let service = viewers.client(viewers.guest)
        _ = try await service.item(id: "film")
        try await service.report(event("film", at: 300, finished: true))
        var library = ViewerCatalog.movies
        library.genreID = "comedy"
        library.unwatchedOnly = true
        let page = try await service.browse(library, offset: 0, limit: 1)
        XCTAssertEqual(page.items.map(\.id), ["other"])
        XCTAssertEqual(page.nextOffset, 30)
        let pages = await viewers.host.pages
        XCTAssertEqual(pages.map(\.offset), [0, 7, 19])
        library.unwatchedOnly = false
        XCTAssertTrue(pages.allSatisfy { $0.library == library })
        await viewers.assertNoOwnerActivity()
    }

    func testOnlyLatestEpisodeResumesAndCompletionAdvancesLocallyAfterReopening() async throws {
        let viewers = try Viewers()
        let service = viewers.client(viewers.guest)
        _ = try await service.episodes(seriesID: "series", seasonID: "season")
        try await service.report(event("e1", at: 50))
        try await service.report(event("e2", at: 80))
        let history = try await service.resume()
        let inSeries = try await service.nextUp(seriesID: "series")
        XCTAssertEqual(history.map(\.id), ["e2"])
        XCTAssertEqual(inSeries.map(\.position), [80])
        try await service.report(event("e2", at: 300, finished: true))

        let reopened = viewers.client(viewers.guest)
        let completed = try await reopened.item(id: "e2")
        let next = try await reopened.nextUp(seriesID: nil)
        let scoped = try await reopened.nextUp(seriesID: "series")
        let resume = try await reopened.resume()
        XCTAssertTrue(completed.played)
        XCTAssertTrue(resume.isEmpty)
        XCTAssertEqual(next.map(\.id), ["e3"])
        XCTAssertEqual(scoped.map(\.id), ["e3"])
        XCTAssertEqual(scoped.first?.position, 0)
        XCTAssertEqual(scoped.first?.played, false)
        await viewers.assertNoOwnerActivity()
    }

    func testLastPlayedVersionIsSpecificToViewerAndTitleAndRevalidatedOnRefresh() async throws {
        let viewers = try Viewers()
        let owner = viewers.client(viewers.owner)
        let guest = viewers.client(viewers.guest)
        let film = try await guest.item(id: "film")
        await owner.rememberVersion(item: film, version: ViewerCatalog.first)
        await guest.rememberVersion(item: film, version: ViewerCatalog.second)

        func preferred(_ profile: ViewerProfile, item: String = "film") async throws -> [String] {
            let client = viewers.client(profile)
            _ = try await client.item(id: item)
            return try await client.versions(itemID: item, refresh: true).filter(\.preferred).map(\.id)
        }
        let primary = try await preferred(viewers.owner)
        let local = try await preferred(viewers.guest)
        let different = try await preferred(viewers.guest, item: "other")
        XCTAssertEqual(primary, [ViewerCatalog.first.id])
        XCTAssertEqual(local, [ViewerCatalog.second.id])
        XCTAssertEqual(different, [])

        let original = ViewerCatalog.second
        func renewed(_ id: String) -> MediaVersion {
            MediaVersion(id: id, name: original.name, detail: original.detail,
                         container: original.container, quality: original.quality)
        }
        await viewers.host.replaceVersions([ViewerCatalog.first, renewed("renewed")])
        let matched = try await preferred(viewers.guest)
        XCTAssertEqual(matched, ["renewed"])
        await viewers.host.replaceVersions([renewed("one"), renewed("two")])
        let ambiguous = try await preferred(viewers.guest)
        XCTAssertEqual(ambiguous, [])
        await viewers.host.replaceVersions([ViewerCatalog.first])
        let missing = try await preferred(viewers.guest)
        XCTAssertEqual(missing, [])
        await viewers.assertNoOwnerActivity()
    }

    func testActivityDoesNotRetainTrailersSourceIdentifiersLabelsOrSessionData() async throws {
        let viewers = try Viewers()
        for viewer in [viewers.owner, viewers.guest] {
            let service = viewers.client(viewer)
            let film = try await service.item(id: "film")
            await service.rememberVersion(item: film, version: ViewerCatalog.second)
            if !viewer.isPrimary {
                try await service.setFavorite(itemID: film.id, favorite: true)
                try await service.report(event(film.id, at: 50))
            }
            let bytes = try XCTUnwrap(viewers.store.readActivity(for: viewer.id))
            XCTAssertFalse(bytes.isEmpty)
            for marker in ["trailer.invalid", "trailer-marker", "source-marker", "Cut B", "edition-marker", "session-marker"] {
                XCTAssertNil(bytes.range(of: Data(marker.utf8)), marker)
            }
        }
        await viewers.assertNoOwnerActivity()
    }

    func testUnreadableLocalActivityNeverFallsBackToTheSignedInViewer() async throws {
        let viewers = try Viewers()
        let invalid = Data("unreadable fixture".utf8)
        try viewers.store.writeActivity(invalid, for: viewers.guest.id)
        let service = viewers.client(viewers.guest)
        // Errors and empty shelves both preserve the viewer boundary.
        let favorites = try? await service.favorites()
        let history = try? await service.resume()
        let upcoming = try? await service.nextUp(seriesID: nil)
        let film = try? await service.item(id: "film")
        XCTAssertTrue(favorites?.isEmpty ?? true)
        XCTAssertTrue(history?.isEmpty ?? true)
        XCTAssertTrue(upcoming?.isEmpty ?? true)
        XCTAssertFalse(film?.favorite ?? false)
        XCTAssertFalse(film?.played ?? false)
        XCTAssertEqual(film?.position ?? 0, 0)
        try? await service.setFavorite(itemID: "film", favorite: true)
        try? await service.report(event("film", at: 40))
        XCTAssertEqual(try viewers.store.readActivity(for: viewers.guest.id), invalid)
        await viewers.assertNoOwnerActivity()
    }

    func testDelayedStopAfterSwitchingBackDoesNotDiscardNewerFavorites() async throws {
        let viewers = try Viewers()
        let player = viewers.client(viewers.guest)
        _ = try await player.item(id: "film")
        try await player.report(event("film", at: 30, .progress))

        let reopened = viewers.client(viewers.guest)
        _ = try await reopened.item(id: "other")
        try await reopened.setFavorite(itemID: "other", favorite: true)
        try await player.report(event("film", at: 90))
        let restored = viewers.client(viewers.guest)
        let favorites = try await restored.favorites()
        let history = try await restored.resume()
        XCTAssertEqual(favorites.map(\.id), ["other"])
        XCTAssertEqual(history.map(\.position), [90])
        await viewers.assertNoOwnerActivity()
    }

    func testLatePlaybackAfterRemovalCannotRecreateProfileOrAffectReplacementOfSameName() async throws {
        let viewers = try Viewers()
        let old = viewers.client(viewers.guest)
        let film = try await old.item(id: "film")
        try await old.setFavorite(itemID: film.id, favorite: true)
        try await old.report(event(film.id, at: 25, .progress))
        try viewers.store.remove(viewers.guest)
        let replacement = try viewers.store.add(name: viewers.guest.name, avatar: viewers.guest.avatar)
        XCTAssertNotEqual(replacement.id, viewers.guest.id)

        // The player may already have a queued stop for the previous viewer.
        try? await old.report(event(film.id, at: 101))
        await old.rememberVersion(item: film, version: ViewerCatalog.second)
        XCTAssertNil(try? viewers.store.readActivity(for: viewers.guest.id))
        let fresh = viewers.client(replacement)
        let saved = try await fresh.favorites()
        let history = try await fresh.resume()
        let versions = try await fresh.versions(itemID: film.id, refresh: false)
        XCTAssertTrue(saved.isEmpty && history.isEmpty)
        XCTAssertFalse(versions.contains(where: \.preferred))
        await viewers.assertNoOwnerActivity()
    }
}
