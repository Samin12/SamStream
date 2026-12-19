// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct CatalogBrowser: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    let section: SectionID

    var body: some View {
        let catalogs = model.catalogs(for: section)
        let kinds = [SectionID.movies, .series, .collections].filter { $0 != .collections || !model.catalogs(for: $0).isEmpty }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 4) {
                ForEach(kinds) { kind in
                    pill(kind == .series ? "Shows" : kind.rawValue, active: kind == section) { model.select(kind) }
                }
            }
            .padding(4).background(Film.panel.opacity(0.6), in: Capsule()).padding(.horizontal, Film.margin(width))
            if let first = catalogs.first {
                let active = model.chosenLibrary[section].flatMap { catalogs.contains($0) ? $0 : nil } ?? first
                FilteredCatalog(section: section, library: active, catalogs: catalogs).id(active)
            } else if model.libraryState.pending { SkeletonRow() }
            else if case .failed(let message) = model.libraryState {
                Notice(message: message) { Task { await model.reload() } }
            } else {
                BlankPage(icon: section.symbol, title: "No \(section.rawValue.lowercased()) here",
                          explanation: "This profile hasn’t shared a matching catalog. Try searching for a title.",
                          action: "Search") { model.select(.search) }
            }
        }
    }
}

@MainActor private func pill(_ title: String, active: Bool, select: @escaping () -> Void) -> some View {
    Button(action: select) {
        Text(title).font(.subheadline.weight(.medium))
            .foregroundStyle(active ? Film.ink : Film.foreground)
            .padding(.horizontal, 15).frame(minHeight: 32)
            .background(active ? .white : .clear, in: Capsule())
            .contentShape(.capsule)
    }
    .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
}

private struct FilteredCatalog: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    let section: SectionID
    let library: Library
    let catalogs: [Library]
    @State private var genres: [CatalogGenre] = []
    @State private var genreError: String?
    @State private var retry = 0

    private var genre: CatalogGenre? {
        if let selected = model.genreSelections[library], genres.contains(selected) { return selected }
        guard library.genreRequired else { return nil }
        return genres.first(where: \.isUS) ?? genres.first(where: \.isNone) ?? genres.first
    }

    private var filtered: Library {
        var selection = library
        selection.genreID = genre?.id
        selection.unwatchedOnly = model.unwatchedOnly
        return selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { menus }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) { menus }
            }
            .padding(.horizontal, Film.margin(width))
            HStack(spacing: 4) {
                pill("All", active: !model.unwatchedOnly) { model.unwatchedOnly = false }
                pill("Unwatched", active: model.unwatchedOnly) { model.unwatchedOnly = true }
            }
            .padding(4).background(Film.panel.opacity(0.6), in: Capsule())
            .padding(.horizontal, Film.margin(width)).padding(.bottom, 6)
            if let genreError {
                Notice(message: genreError) { retry += 1 }
            }
            CollectionBody(library: filtered).id(filtered)
        }
        .task(id: retry) {
            genreError = nil
            do {
                let result = try await model.service.genres(in: library)
                guard !Task.isCancelled else { return }
                genres = result
            } catch {
                if !Task.isCancelled { genreError = "Couldn’t load the filters for this catalog." }
            }
        }
    }

    @ViewBuilder private var menus: some View {
        Menu {
            ForEach(catalogs) { catalog in
                Button { model.chosenLibrary[section] = catalog } label: {
                    if catalog == library { Label(catalog.name, systemImage: "checkmark") }
                    else { Text(verbatim: catalog.name) }
                }
            }
        } label: { menuLabel(library.name) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("Catalog, \(library.name)").disabled(catalogs.count < 2)
        if !genres.isEmpty {
            let caption = genre.flatMap { $0.isNone ? nil : $0.name } ?? "All genres"
            Menu {
                if !library.genreRequired || genres.contains(where: \.isNone) {
                    Button("All genres") {
                        model.genreSelections[library] = library.genreRequired ? genres.first(where: \.isNone) : nil
                    }
                }
                ForEach(genres.filter { !$0.isNone }) { option in
                    Button { model.genreSelections[library] = option } label: {
                        if option == genre { Label(option.name, systemImage: "checkmark") }
                        else { Text(verbatim: option.name) }
                    }
                }
            } label: { menuLabel(caption) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Filter, \(caption)")
        }
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 15) {
            Text(verbatim: text).font(.subheadline).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .foregroundStyle(Film.foreground).padding(.horizontal, 15)
        .frame(minWidth: 158, maxWidth: width < 560 ? .infinity : 346, minHeight: 41)
        .background(.white.opacity(0.025), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.13)))
    }
}

struct CollectionPage: View {
    let library: Library
    var body: some View {
        ScrollView { CollectionBody(library: library).padding(.vertical, 20) }
            .background(Film.ink.ignoresSafeArea())
            .navigationTitle(library.name).inlineTitle()
    }
}

private struct CollectionBody: View {
    @Environment(LibraryModel.self) private var model
    let library: Library
    var body: some View {
        let row = model.rows[library] ?? CatalogRow()
        LazyVStack(spacing: 22) {
            switch row.state {
            case .idle, .loading: SkeletonRow()
            case .failed(let message):
                Notice(message: message) { Task { await model.loadRow(library, retry: true) } }
            case .ready:
                if row.items.isEmpty && row.nextOffset == nil {
                    BlankPage(icon: "rectangle.stack", title: "No titles found",
                              explanation: "This catalog is empty right now.", action: "Reload") {
                        Task { await model.loadRow(library, retry: true) }
                    }
                } else {
                    MediaGrid(items: row.items)
                    if let message = row.nextError {
                        Notice(message: message) { Task { await model.loadMore(library) } }
                    } else if let offset = row.nextOffset {
                        if row.needsExplicitPage || row.items.isEmpty {
                            Button(row.loadingMore ? "Loading…" : "Load more") { Task { await model.loadMore(library) } }
                                .buttonStyle(FilmButton(kind: .dark)).disabled(row.loadingMore)
                        } else {
                            ProgressView().tint(.white).padding().task(id: offset) { await model.loadMore(library) }
                        }
                    }
                }
            }
        }
        .task(id: row.state == .idle) {
            if row.state == .idle { Task { await model.loadRow(library) } }
        }
    }
}

struct SavedView: View {
    @Environment(LibraryModel.self) private var model
    var body: some View {
        if !model.favorites.isEmpty { MediaGrid(items: model.favorites) }
        if case .failed(let message) = model.favoritesState {
            Notice(message: message) { Task { await model.refreshFavorites() } }
        } else if model.favorites.isEmpty {
            if model.favoritesState.pending { SkeletonRow() }
            else {
                BlankPage(icon: "heart", title: "Save something to watch later",
                          explanation: "Tap the heart on a movie or series to keep it here.",
                          action: "Browse movies") { model.select(.movies) }
            }
        }
    }
}

struct HistoryPage: View {
    @Environment(LibraryModel.self) private var model
    var body: some View {
        ScrollView {
            if !model.continueWatching.isEmpty {
                MediaGrid(items: model.continueWatching).padding(.vertical, 20)
            } else {
                BlankPage(icon: "play.circle", title: "You’re all caught up",
                          explanation: "Movies and episodes in progress will appear here.")
            }
        }
        .refreshable { await model.refreshProgress() }
        .background(Film.ink.ignoresSafeArea()).navigationTitle("Continue Watching").inlineTitle()
    }
}

struct SearchView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    @FocusState private var focused: Bool
    var body: some View {
        @Bindable var state = model
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Film.secondary)
            TextField("Movies and TV shows", text: $state.searchTerm)
                .textFieldStyle(.plain).font(.body).autocorrectionDisabled().focused($focused)
                .submitLabel(.search).onSubmit { focused = false }
                .accessibilityIdentifier("search.field")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if !model.searchTerm.isEmpty {
                Button { model.searchTerm = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Film.secondary)
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 18).frame(height: 52)
        .background(Film.panel, in: .rect(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(focused ? Film.accent : Film.divider))
        .padding(.horizontal, Film.margin(width))
        .onAppear { focused = model.searchTerm.isEmpty }
        .task(id: model.searchTerm) { await model.search() }
        switch model.searchState {
        case .idle:
            if !model.searchTerm.isEmpty {
                Text("Enter at least two characters.").font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, Film.margin(width))
            } else if let picks = model.libraries.first.flatMap({ model.rows[$0]?.items }), !picks.isEmpty {
                Rail(title: "Explore your library", items: picks)
            }
        case .loading:
            ProgressView("Searching…").tint(.white).frame(maxWidth: .infinity).padding(32)
        case .failed(let message):
            Notice(message: message) { Task { await model.search() } }
        case .ready:
            if model.searchResults.isEmpty {
                BlankPage(icon: "magnifyingglass", title: "No matches",
                          explanation: "Try a shorter title or check the spelling.")
            } else {
                MediaGrid(items: model.searchResults)
            }
        }
    }
}
