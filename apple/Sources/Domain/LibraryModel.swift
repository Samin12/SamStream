// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

enum SectionID: String, CaseIterable, Identifiable {
    case home = "Home", movies = "Movies", series = "TV Shows", saved = "Favorites", search = "Search", collections = "Collections"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .movies: "film.fill"
        case .collections: "square.stack.fill"
        case .series: "tv.fill"
        case .saved: "heart.fill"
        case .search: "magnifyingglass"
        }
    }
    var filter: MediaKind? {
        switch self {
        case .movies: .movie
        case .collections: .collection
        case .series: .series
        default: nil
        }
    }
}

enum Route: Hashable {
    case title(MediaItem)
    case collection(Library)
    case progress
}

enum LoadState: Equatable {
    case idle, loading, ready, failed(String)
    var pending: Bool { self == .idle || self == .loading }
}

struct CatalogRow {
    var state: LoadState = .idle
    var items: [MediaItem] = []
    var nextOffset: Int?
    var loadingMore = false
    var nextError: String?
    var needsExplicitPage = false
}

@MainActor @Observable
final class LibraryModel {
    let service: any MediaService
    let isDemo: Bool
    var tab: SectionID = .home
    var path: [Route] = []
    var playing: PlaybackRequest?
    var showingAccount = false
    var searchTerm = ""
    var searchResults: [MediaItem] = []
    var searchState: LoadState = .idle
    var libraries: [Library] = []
    var rows: [Library: CatalogRow] = [:]
    var libraryState: LoadState = .idle
    var continueWatching: [MediaItem] = []
    var continueState: LoadState = .idle
    var favorites: [MediaItem] = []
    var favoritesState: LoadState = .idle
    var changingFavorites = Set<String>()
    var errorNotice: String?
    var updateID = 0
    var heroIndex = 0
    var unwatchedOnly = false
    var genreSelections: [Library: CatalogGenre] = [:]
    var chosenLibrary: [SectionID: Library] = [:]
    var selectedSeason: [String: String] = [:]

    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var syncID = 0
    @ObservationIgnored private var favoritesID = 0
    @ObservationIgnored private var searchID = 0
    @ObservationIgnored private var rowRequests: [Library: UUID] = [:]

    init(service: any MediaService, isDemo: Bool) {
        self.service = service
        self.isDemo = isDemo
    }

    // The web client alternates the first movie and TV rows. Keep item identities
    // stable when catalogs overlap or a profile only has one type of media.
    var featuredItems: [MediaItem] {
        let loaded = libraries.compactMap { rows[$0]?.items }
        let films = loaded.lazy.map { $0.filter { $0.kind == .movie } }.first { !$0.isEmpty } ?? []
        let shows = loaded.lazy.map { $0.filter { $0.kind == .series } }.first { !$0.isEmpty } ?? []
        var seen = Set<String>()
        var result = [MediaItem]()
        for index in 0..<min(10, max(films.count, shows.count)) {
            for list in [films, shows] where index < list.count {
                if seen.insert(list[index].id).inserted { result.append(list[index]) }
                if result.count == 10 { return result }
            }
        }
        return result
    }

    var featured: MediaItem? {
        let choices = featuredItems
        guard !choices.isEmpty else { return nil }
        return choices[min(max(0, heroIndex), choices.count - 1)]
    }

    func select(_ section: SectionID) {
        path.removeAll()
        tab = section
    }

    func open(_ item: MediaItem) {
        if item.kind == .collection {
            path.append(.collection(Library(id: item.id, name: item.name, kind: .collection)))
        } else { path.append(.title(item)) }
    }

    func play(_ item: MediaItem, fromBeginning: Bool = false, chooseVersion: Bool = false) {
        guard item.playable else { open(item); return }
        var active = item
        if let latest = continueWatching.first(where: { $0.matches(item) }) {
            active.position = latest.position
            active.played = latest.played
        }
        playing = PlaybackRequest(item: active, startOver: fromBeginning, chooseVersion: chooseVersion)
    }

    func advanced(to item: MediaItem) {
        if let seriesID = item.seriesID, let seasonID = item.seasonID {
            selectedSeason[seriesID] = seasonID
        }
        if case .title(let previous) = path.last, previous.kind == .episode,
           previous.seriesID == item.seriesID {
            path[path.count - 1] = .title(item)
        }
    }

    func closedPlayer() {
        let wasPreview = playing?.isPreview == true
        playing = nil
        guard !wasPreview else { return }
        updateID += 1
        Task { await refreshProgress() }
    }

    func lateProgress() {
        guard playing == nil else { return }
        updateID += 1
        Task { await refreshProgress() }
    }

    func loadIfNeeded() async {
        guard libraryState == .idle else { return }
        await reload()
    }

    func foreground() async {
        guard playing == nil, !libraryState.pending, Date().timeIntervalSince(lastRefresh) > 20 else { return }
        if case .failed = libraryState { await reload(); return }
        lastRefresh = Date()
        updateID += 1
        async let history: Void = refreshProgress()
        async let saved: Void = refreshFavorites()
        _ = await (history, saved)
    }

    func reload() async {
        generation += 1
        let load = generation
        lastRefresh = Date()
        libraryState = .loading
        async let history: Void = refreshProgress()
        async let saved: Void = refreshFavorites()
        do {
            let result = try await service.libraries()
            guard load == generation else { return }
            libraries = result
            rowRequests.removeAll()
            rows.removeAll()
            chosenLibrary = chosenLibrary.filter { catalogs(for: $0.key).contains($0.value) }
            libraryState = .ready
            // Prefetch a small first screen. Further rows load only as they scroll into view.
            await withTaskGroup(of: Void.self) { group in
                var firstScreen = Array(result.prefix(2))
                for kind in [MediaKind.movie, .series] {
                    if let row = result.first(where: { $0.kind == kind }), !firstScreen.contains(row) {
                        firstScreen.append(row)
                    }
                }
                for library in firstScreen {
                    group.addTask { await self.loadRow(library) }
                }
            }
        } catch {
            if load == generation {
                libraryState = Task.isCancelled ? .idle : .failed(displayMessage(error))
            }
        }
        _ = await (history, saved)
    }

    func loadRow(_ library: Library, retry: Bool = false) async {
        let row = rows[library] ?? CatalogRow()
        guard retry || row.state == .idle else { return }
        let request = UUID()
        rowRequests[library] = request
        rows[library] = CatalogRow(state: .loading)
        do {
            let page = try await service.browse(library, offset: 0, limit: 20)
            guard rowRequests[library] == request else { return }
            rows[library] = CatalogRow(state: .ready, items: page.items, nextOffset: page.nextOffset)
        } catch {
            guard rowRequests[library] == request else { return }
            rows[library] = CatalogRow(state: Task.isCancelled ? .idle : .failed(displayMessage(error)))
        }
    }

    func loadMore(_ library: Library) async {
        guard let row = rows[library], !row.loadingMore, let offset = row.nextOffset else { return }
        rows[library]?.loadingMore = true
        rows[library]?.nextError = nil
        let request = rowRequests[library]
        defer { if rowRequests[library] == request { rows[library]?.loadingMore = false } }
        do {
            let page = try await service.browse(library, offset: offset, limit: 48)
            guard rowRequests[library] == request else { return }
            var seen = Set(row.items.map(\.id))
            let additions = page.items.filter { seen.insert($0.id).inserted }
            rows[library]?.items.append(contentsOf: additions)
            rows[library]?.nextOffset = page.nextOffset.flatMap { $0 > offset ? $0 : nil }
            rows[library]?.needsExplicitPage = additions.isEmpty
        } catch {
            if !Task.isCancelled && rowRequests[library] == request { rows[library]?.nextError = displayMessage(error) }
        }
    }

    func refreshProgress() async {
        syncID += 1
        let request = syncID
        continueState = .loading
        async let upNext = try? service.nextUp(seriesID: nil)
        do {
            let history = try await service.resume()
            let upcoming = await upNext ?? []
            guard syncID == request else { return }
            var seen = Set<String>()
            continueWatching = (history + upcoming).filter { $0.playable && seen.insert($0.seriesID ?? $0.id).inserted }
            continueState = .ready
        } catch {
            if syncID == request { continueState = Task.isCancelled ? .idle : .failed(displayMessage(error)) }
        }
    }

    func refreshFavorites() async {
        guard changingFavorites.isEmpty else { return }
        favoritesID += 1
        let request = favoritesID
        favoritesState = .loading
        do {
            let response = try await service.favorites()
            guard request == favoritesID else { return }
            favorites = response
            favoritesState = .ready
        } catch {
            if favoritesID == request { favoritesState = Task.isCancelled ? .idle : .failed(displayMessage(error)) }
        }
    }

    func isFavorite(_ item: MediaItem) -> Bool {
        if favoritesState != .ready && favorites.isEmpty { return item.favorite }
        return favorites.contains { $0.matches(item) }
    }

    func toggleFavorite(_ item: MediaItem) async {
        guard changingFavorites.insert(item.id).inserted else { return }
        let newValue = !isFavorite(item)
        favoritesID += 1 // Ignore a list request that started before the edit.
        let wasIncomplete = favoritesState != .ready
        do {
            try await service.setFavorite(itemID: item.id, favorite: newValue)
            favorites.removeAll { $0.matches(item) }
            if newValue {
                var saved = item
                saved.favorite = true
                favorites.insert(saved, at: 0)
            }
        } catch {
            errorNotice = displayMessage(error)
        }
        changingFavorites.remove(item.id)
        if wasIncomplete { await refreshFavorites() }
    }

    func search() async {
        searchID += 1
        let request = searchID
        let query = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        searchResults.removeAll()
        guard query.count >= 2 else { searchState = .idle; return }
        searchState = .loading
        do {
            try await Task.sleep(for: .milliseconds(230))
            let results = try await service.search(query)
            try Task.checkCancellation()
            guard request == searchID else { return }
            searchResults = results
            searchState = .ready
        } catch {
            guard request == searchID else { return }
            searchState = Task.isCancelled ? .idle : .failed(displayMessage(error))
        }
    }

    func catalogs(for section: SectionID) -> [Library] {
        guard let filter = section.filter else { return libraries }
        return libraries.filter { $0.kind == filter || ($0.kind == nil && filter != .collection) }.map { source in
            var list = source
            list.kind = filter
            return list
        }
    }
}
