// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

/// Suspend one specific response until the test releases it. This lets an older
/// request return after a newer one, even when its original task was cancelled.
private actor Replies<Value: Sendable> {
    enum Step: Sendable {
        case value(Value), delayed(Value), failure(ServiceError)
    }

    private var steps: [Step]
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []
    var waiting: Bool { pending != nil }

    init(_ steps: Step...) { self.steps = steps }

    func next(_ label: String = "") async throws -> Value {
        calls.append(label)
        guard !steps.isEmpty else {
            XCTFail("Unexpected fixture request: \(label)")
            throw ServiceError.malformed
        }
        switch steps.removeFirst() {
        case .value(let result): return result
        case .failure(let error): throw error
        case .delayed(let result):
            await withCheckedContinuation { pending = $0 }
            return result
        }
    }

    func release() {
        pending?.resume()
        pending = nil
    }
}

private struct LibraryFixture: MediaService {
    var views = Replies<[Library]>(.value([]))
    var pages = Replies<MediaPage>()
    var history = Replies<[MediaItem]>(.value([]))
    var upcoming = Replies<[MediaItem]>(.value([]))
    var saved = Replies<[MediaItem]>(.value([]))
    var writes = Replies<Void>()
    var results = Replies<[MediaItem]>()

    func libraries() async throws -> [Library] { try await views.next() }
    func browse(_ library: Library, offset: Int, limit: Int) async throws -> MediaPage {
        try await pages.next("\(library.id):\(offset):\(limit)")
    }
    func resume() async throws -> [MediaItem] { try await history.next() }
    func nextUp(seriesID: String?) async throws -> [MediaItem] { try await upcoming.next(seriesID ?? "all") }
    func favorites() async throws -> [MediaItem] { try await saved.next() }
    func setFavorite(itemID: String, favorite: Bool) async throws {
        try await writes.next("\(itemID):\(favorite)")
    }
    func search(_ term: String) async throws -> [MediaItem] { try await results.next(term) }

    // This fixture contains no real playback URLs or media.
    func item(id: String) async throws -> MediaItem { throw ServiceError.unavailable }
    func seasons(seriesID: String) async throws -> [MediaItem] { throw ServiceError.unavailable }
    func episodes(seriesID: String, seasonID: String) async throws -> [MediaItem] { throw ServiceError.unavailable }
    func similar(itemID: String) async throws -> [MediaItem] { throw ServiceError.unavailable }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) async throws -> Data { throw ServiceError.missingArt }
    func versions(itemID: String, refresh: Bool) async throws -> [MediaVersion] { throw ServiceError.noStream }
    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream { throw ServiceError.noStream }
    func subtitle(_ track: SubtitleTrack) async throws -> Data { throw ServiceError.unavailable }
    func report(_ update: PlaybackUpdate) async throws { throw ServiceError.unavailable }
}

@MainActor
final class LibraryModelTests: XCTestCase {
    private let movies = Library(id: "film", name: "Movies", kind: .movie)
    private let mixed = Library(id: "all", name: "All")
    private let first = MediaItem(id: "a", name: "First", kind: .movie)
    private let second = MediaItem(id: "b", name: "Second", kind: .movie)
    private let episode = MediaItem(id: "e1", name: "Pilot", kind: .episode, duration: 120, position: 45, seriesID: "series")

    private func until(_ condition: @MainActor () async -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Expected state never arrived", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testLoadIfNeededCoalescesRequestsAndFetchesOnlyInitialRows() async throws {
        let views = [movies, mixed, Library(id: "tv", name: "Shows", kind: .series),
                     Library(id: "later", name: "Later", kind: .movie)]
        let page = MediaPage(items: [first])
        let service = LibraryFixture(views: Replies(.delayed(views)),
                                     pages: Replies(.value(page), .value(page), .value(page), .value(page)))
        let model = LibraryModel(service: service, isDemo: false)
        let load = Task { await model.loadIfNeeded() }
        try await until { await service.views.waiting }
        XCTAssertEqual(model.libraryState, .loading)
        await model.loadIfNeeded()
        await service.views.release()
        await load.value
        await model.loadIfNeeded()
        let calls = await service.views.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(model.libraryState, .ready)
        XCTAssertEqual(Set(model.rows.keys), Set(views.prefix(3)))
        XCTAssertEqual(model.catalogs(for: .movies).map(\.id), ["film", "all", "later"])
        XCTAssertTrue(model.catalogs(for: .series).allSatisfy { $0.kind == .series })
        await model.loadRow(views[3])
        XCTAssertEqual(model.rows[views[3]]?.items, [first])
    }

    func testFeaturedSelectionAlternatesTypesAndStaysInBoundsAfterReload() async {
        let model = LibraryModel(service: LibraryFixture(), isDemo: false)
        let series = MediaItem(id: "show", name: "Show", kind: .series)
        let films = (1...15).map { MediaItem(id: "extra-\($0)", name: "Extra", kind: .movie) }
        model.libraries = [movies, mixed]
        model.rows[movies] = CatalogRow(state: .ready, items: [first, second] + films)
        model.rows[mixed] = CatalogRow(state: .ready, items: [first, series, episode, series])
        XCTAssertEqual(model.featuredItems.prefix(3).map(\.id), ["a", "show", "b"])
        XCTAssertEqual(model.featuredItems.count, 10)
        XCTAssertEqual(Set(model.featuredItems.map(\.id)).count, 10)
        model.heroIndex = 9
        model.rows[movies] = nil
        XCTAssertEqual(model.featured, series)
        model.rows.removeAll()
        XCTAssertNil(model.featured)
    }

    func testReloadPreservesSpecializedMixedSelectionButDropsRemovedCatalog() async throws {
        let service = LibraryFixture(views: Replies(.value([mixed])), pages: Replies(.value(MediaPage(items: [first]))))
        let model = LibraryModel(service: service, isDemo: false)
        model.libraries = [movies, mixed]
        let selected = try XCTUnwrap(model.catalogs(for: .movies).last)
        XCTAssertEqual(selected.id, mixed.id)
        XCTAssertEqual(selected.kind, .movie)
        model.chosenLibrary = [.movies: selected, .series: Library(id: "gone", name: "Removed", kind: .series)]
        await model.reload()
        XCTAssertEqual(model.chosenLibrary[.movies], selected)
        XCTAssertNil(model.chosenLibrary[.series])
    }

    func testAdvancingCursorSurvivesFilteredAndDuplicateOnlyPages() async {
        let service = LibraryFixture(pages: Replies(
            .value(MediaPage(items: [], nextOffset: 7)),
            .value(MediaPage(items: [first], nextOffset: 14)),
            .value(MediaPage(items: [first], nextOffset: 21)),
            .value(MediaPage(items: [second]))))
        let model = LibraryModel(service: service, isDemo: false)
        await model.loadRow(movies)
        XCTAssertEqual(model.rows[movies]?.nextOffset, 7)
        await model.loadMore(movies)
        await model.loadMore(movies)
        XCTAssertEqual(model.rows[movies]?.items, [first])
        XCTAssertEqual(model.rows[movies]?.nextOffset, 21)
        XCTAssertEqual(model.rows[movies]?.needsExplicitPage, true)
        await model.loadMore(movies)
        XCTAssertEqual(model.rows[movies]?.needsExplicitPage, false)
        XCTAssertEqual(model.rows[movies]?.items, [first, second])
        XCTAssertNil(model.rows[movies]?.nextOffset)
    }

    func testNewerReloadWinsEvenWhenOldServerReplyArrivesLast() async throws {
        let service = LibraryFixture(views: Replies(.delayed([movies]), .value([mixed])),
                                     pages: Replies(.value(MediaPage(items: [second]))),
                                     history: Replies(.value([]), .value([])),
                                     upcoming: Replies(.value([]), .value([])),
                                     saved: Replies(.value([]), .value([])))
        let model = LibraryModel(service: service, isDemo: false)
        let initial = Task { await model.reload() }
        try await until { await service.views.waiting }
        await model.reload()
        await service.views.release()
        await initial.value
        XCTAssertEqual(model.libraries, [mixed])
        XCTAssertEqual(model.rows[mixed]?.items, [second])
        XCTAssertNil(model.rows[movies])
    }

    func testFailedCatalogAndPageRetryKeepRawOffsetsAndUniqueTitles() async {
        let service = LibraryFixture(pages: Replies(
            .failure(.offline), .value(MediaPage(items: [first], nextOffset: 17)),
            .failure(.http(503)), .value(MediaPage(items: [first, second, second], nextOffset: 17))))
        let model = LibraryModel(service: service, isDemo: false)
        await model.loadRow(movies)
        XCTAssertEqual(model.rows[movies]?.state, .failed(ServiceError.offline.localizedDescription))
        await model.loadRow(movies, retry: true)
        await model.loadMore(movies)
        XCTAssertEqual(model.rows[movies]?.nextError, ServiceError.http(503).localizedDescription)
        XCTAssertEqual(model.rows[movies]?.items, [first])
        XCTAssertEqual(model.rows[movies]?.nextOffset, 17)
        XCTAssertEqual(model.rows[movies]?.loadingMore, false)
        await model.loadMore(movies)
        XCTAssertEqual(model.rows[movies]?.items, [first, second])
        XCTAssertNil(model.rows[movies]?.nextError)
        XCTAssertNil(model.rows[movies]?.nextOffset, "A non-advancing cursor must stop pagination")
        let calls = await service.pages.calls
        XCTAssertEqual(calls, ["film:0:20", "film:0:20", "film:17:48", "film:17:48"])
    }

    func testRetrySupersedesAnOutstandingPageWithoutAppendingStaleTitles() async throws {
        let service = LibraryFixture(pages: Replies(
            .value(MediaPage(items: [first], nextOffset: 20)), .delayed(MediaPage(items: [second])),
            .value(MediaPage(items: [episode], nextOffset: 40))))
        let model = LibraryModel(service: service, isDemo: false)
        await model.loadRow(movies)
        let nextPage = Task { await model.loadMore(movies) }
        try await until { await service.pages.waiting }
        await model.loadMore(movies)
        await model.loadRow(movies, retry: true)
        await service.pages.release()
        await nextPage.value
        XCTAssertEqual(model.rows[movies]?.items, [episode])
        XCTAssertEqual(model.rows[movies]?.nextOffset, 40)
        XCTAssertEqual(model.rows[movies]?.loadingMore, false)
    }

    func testSearchIgnoresLateResultsAndShortQueriesResetResults() async throws {
        let service = LibraryFixture(results: Replies(.delayed([first]), .value([second])))
        let model = LibraryModel(service: service, isDemo: false)
        model.searchTerm = " first "
        let old = Task { await model.search() }
        try await until { await service.results.waiting }
        model.searchTerm = "second"
        await model.search()
        await service.results.release()
        await old.value
        XCTAssertEqual(model.searchState, .ready)
        XCTAssertEqual(model.searchResults, [second])
        model.searchTerm = " a "
        await model.search()
        XCTAssertEqual(model.searchState, .idle)
        XCTAssertTrue(model.searchResults.isEmpty)
        let queries = await service.results.calls
        XCTAssertEqual(queries, ["first", "second"])
    }

    func testSearchCancellationDiscardsInFlightResponseWithoutAnError() async throws {
        let service = LibraryFixture(results: Replies(.delayed([first])))
        let model = LibraryModel(service: service, isDemo: false)
        model.searchTerm = "first"
        let search = Task { await model.search() }
        try await until { await service.results.waiting }
        search.cancel()
        await service.results.release()
        await search.value
        XCTAssertEqual(model.searchState, .idle)
        XCTAssertTrue(model.searchResults.isEmpty)
    }

    func testStaleFavoritesRefreshCannotUndoSuccessfulEdit() async throws {
        var saved = first
        saved.favorite = true
        let service = LibraryFixture(saved: Replies(.delayed([]), .value([saved])), writes: Replies(.value(())))
        let model = LibraryModel(service: service, isDemo: false)
        let initial = Task { await model.refreshFavorites() }
        try await until { await service.saved.waiting }
        await model.toggleFavorite(first)
        await service.saved.release()
        await initial.value
        XCTAssertEqual(model.favoritesState, .ready)
        XCTAssertTrue(model.isFavorite(first))
        XCTAssertEqual(model.favorites, [saved])
        let writes = await service.writes.calls
        XCTAssertEqual(writes, ["a:true"])
    }

    func testSingleFavoriteMutationInFlightAndErrorLeavesSavedListIntact() async throws {
        let service = LibraryFixture(saved: Replies(.value([first])),
                                     writes: Replies(.delayed(()), .failure(.offline)))
        let model = LibraryModel(service: service, isDemo: false)
        await model.refreshFavorites()
        let edit = Task { await model.toggleFavorite(second) }
        try await until { await service.writes.waiting }
        await model.toggleFavorite(second)
        await model.refreshFavorites()
        await service.writes.release()
        await edit.value
        await model.toggleFavorite(first)
        let writes = await service.writes.calls
        XCTAssertEqual(writes, ["b:true", "a:false"])
        XCTAssertEqual(model.favorites.map(\.id), ["b", "a"])
        XCTAssertTrue(model.changingFavorites.isEmpty)
        XCTAssertEqual(model.errorNotice, ServiceError.offline.localizedDescription)
    }

    func testProgressFromAnOlderRefreshDoesNotReplaceANewerResumePoint() async throws {
        var recent = episode
        recent.position += 20
        let service = LibraryFixture(history: Replies(.delayed([episode]), .value([recent])),
                                     upcoming: Replies(.value([]), .value([])))
        let model = LibraryModel(service: service, isDemo: false)
        let old = Task { await model.refreshProgress() }
        try await until { await service.history.waiting }
        await model.refreshProgress()
        await service.history.release()
        await old.value
        XCTAssertEqual(model.continueWatching, [recent])
        XCTAssertEqual(model.continueState, .ready)
    }

    func testProgressPrioritizesResumeAndMergesOneEpisodePerShow() async {
        let next = MediaItem(id: "e2", name: "Next", kind: .episode, seriesID: "series")
        let other = MediaItem(id: "e3", name: "Return", kind: .episode, seriesID: "another")
        let service = LibraryFixture(history: Replies(.value([episode, first]), .value([second]), .failure(.offline)),
                                     upcoming: Replies(.value([next, first, other]), .failure(.unavailable), .value([])))
        let model = LibraryModel(service: service, isDemo: false)
        await model.refreshProgress()
        XCTAssertEqual(model.continueWatching, [episode, first, other])
        await model.refreshProgress()
        XCTAssertEqual(model.continueState, .ready)
        XCTAssertEqual(model.continueWatching, [second])
        await model.refreshProgress()
        XCTAssertEqual(model.continueState, .failed(ServiceError.offline.localizedDescription))
        XCTAssertEqual(model.continueWatching, [second])
    }

    func testPlaybackUsesLatestPositionAndRefreshesProgressOnlyForContent() async throws {
        let service = LibraryFixture(history: Replies(.value([second])))
        let model = LibraryModel(service: service, isDemo: false)
        model.playing = PlaybackRequest(item: first, previewURL: URL(string: "https://example.invalid/preview.mp4"))
        model.closedPlayer()
        XCTAssertNil(model.playing)
        XCTAssertEqual(model.updateID, 0)
        model.continueWatching = [episode]
        var old = episode
        old.position = 1
        old.played = true
        model.play(old, fromBeginning: true)
        XCTAssertEqual(model.playing?.item.position, episode.position)
        XCTAssertEqual(model.playing?.item.played, false)
        XCTAssertEqual(model.playing?.startOver, true)
        model.closedPlayer()
        XCTAssertNil(model.playing)
        XCTAssertEqual(model.updateID, 1)
        try await until { model.continueState == .ready }
        XCTAssertEqual(model.continueWatching, [second])
        let calls = await service.history.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testNonPlayableRoutesAndTabChangesPreserveSelectedSeason() async {
        let model = LibraryModel(service: LibraryFixture(), isDemo: false)
        let series = MediaItem(id: "series", name: "TV", kind: .series)
        let box = MediaItem(id: "box", name: "Box", kind: .collection)
        var virtual = episode
        virtual.isVirtual = true
        model.selectedSeason[series.id] = "season2"
        model.play(series)
        model.play(box)
        model.play(virtual)
        XCTAssertNil(model.playing)
        XCTAssertEqual(model.path, [.title(series), .collection(Library(id: "box", name: "Box", kind: .collection)),
                                    .title(virtual)])
        model.select(.search)
        XCTAssertEqual(model.tab, .search)
        XCTAssertTrue(model.path.isEmpty)
        XCTAssertEqual(model.selectedSeason[series.id], "season2")
    }

    func testProviderIDsMatchFavoritesAndResumeAcrossCatalogsWithoutOverwritingTheSource() async throws {
        let original = MediaItem(id: "catalog-one", name: "Film", kind: .movie,
                                 position: 25, favorite: true, imdbID: "tt00123", tmdbID: "932")
        var copy = MediaItem(id: "catalog-two", name: "Another title", kind: .movie, imdbID: "TT00123")
        let writes = Replies<Void>(.value(()))
        let model = LibraryModel(service: LibraryFixture(writes: writes), isDemo: false)
        model.favoritesState = .ready
        model.favorites = [original]
        model.continueWatching = [original]
        XCTAssertTrue(model.isFavorite(copy))
        model.play(copy)
        XCTAssertEqual(model.playing?.item.id, copy.id)
        XCTAssertEqual(model.playing?.item.position, 25)
        copy.tmdbID = "933"
        XCTAssertFalse(model.isFavorite(copy), "Conflicting provider IDs cannot be joined")
        copy.tmdbID = "932"
        copy.imdbID = nil
        copy.kind = .series
        XCTAssertFalse(model.isFavorite(copy))
        copy.kind = .movie
        await model.toggleFavorite(copy)
        let calls = await writes.calls
        XCTAssertEqual(calls, ["catalog-two:false"])
        XCTAssertFalse(model.isFavorite(original))
        XCTAssertTrue(model.favorites.isEmpty)
    }

    func testContinueWatchingExcludesVirtualNextEpisodes() async {
        var missing = episode
        missing.isVirtual = true
        let model = LibraryModel(service: LibraryFixture(upcoming: Replies(.value([missing]))), isDemo: false)
        await model.refreshProgress()
        XCTAssertTrue(model.continueWatching.isEmpty)
    }
}
