// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct LandingContent: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.compactLayout) private var compact
    @Environment(\.contentWidth) private var width
    @Environment(\.foldBand) private var foldBand

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 23) {
                if model.tab != .home { header }
                switch model.tab {
                case .home: HomeSections()
                case .movies, .series, .collections: CatalogBrowser(section: model.tab)
                case .saved: SavedView()
                case .search: SearchView()
                }
            }
            .padding(.top, model.tab == .home && foldBand != nil ? 14 : 0)
            .padding(.bottom, compact ? 94 : 42)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(model.tab)
        .refreshable { await model.reload() }
        .scrollDismissesKeyboard(.interactively)
        .background {
            if model.tab == .home, let item = model.featured, foldBand == nil {
                BackdropWash(item: item)
            } else { Film.ink.ignoresSafeArea() }
        }
        .ignoresSafeArea(.container, edges: model.tab == .home && foldBand == nil && model.featured != nil ? .top : [])
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.tab.filter != nil ? "Discover" : model.tab.rawValue)
                .font(.largeTitle.bold()).tracking(-1.1).foregroundStyle(Film.foreground)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !compact {
                Button { Task { await model.reload() } } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.medium)).frame(width: 38, height: 38)
                }
                .buttonStyle(.plain).foregroundStyle(Film.secondary).disabled(model.libraryState.pending)
                .accessibilityLabel("Refresh library").help("Refresh library")
            }
        }
        .padding(.horizontal, Film.margin(width))
        .padding(.top, foldBand != nil ? 5 : (compact ? 14 : 22))
        .padding(.bottom, -7)
    }
}

private struct HomeSections: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    @Environment(\.foldBand) private var foldBand

    var body: some View {
        Group {
            if foldBand == nil {
                let choices = model.featuredItems
                if !choices.isEmpty {
                    Spotlight(items: choices)
                } else if model.libraryState.pending || model.libraries.prefix(3).contains(where: { model.rows[$0]?.state.pending ?? true }) {
                    Film.ink.frame(height: min(460, width * 0.86)).overlay { ProgressView().tint(.white) }
                }
            }
            if !model.continueWatching.isEmpty {
                Rail(title: "Continue watching", items: model.continueWatching, horizontal: true) {
                    model.path.append(.progress)
                }
            }
            if case .failed(let message) = model.continueState {
                Notice(message: "Continue Watching · " + message) { Task { await model.refreshProgress() } }
                    .padding(.horizontal, Film.margin(width))
            }
            if case .failed(let message) = model.libraryState {
                Notice(message: message) { Task { await model.reload() } }.padding(.horizontal, Film.margin(width))
            } else if model.libraryState == .ready && model.libraries.isEmpty {
                BlankPage(icon: "rectangle.stack", title: "No movie or TV catalogs",
                          explanation: "Check that you chose the right profile. You can still try Search.",
                          action: "Search") { model.select(.search) }
            } else if model.libraryState.pending && model.libraries.isEmpty { SkeletonRow() }
            ForEach(model.libraries) { library in
                CatalogRail(library: library)
            }
        }
    }
}

private struct CatalogRail: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    let library: Library
    var body: some View {
        Group {
            if let row = model.rows[library], case .failed(let message) = row.state {
                Notice(message: library.name + " · " + message) { Task { await model.loadRow(library, retry: true) } }
                    .padding(.horizontal, Film.margin(width))
            } else if let row = model.rows[library], row.state == .ready {
                if !row.items.isEmpty {
                    Rail(title: library.name, items: row.items) { model.path.append(.collection(library)) }
                } else {
                    Notice(message: "\(library.name) returned no titles.", actionTitle: "Refresh") {
                        Task { await model.loadRow(library, retry: true) }
                    }
                }
            } else { SkeletonRow() }
        }
        .task(id: model.rows[library]?.state == .idle || model.rows[library] == nil) {
            // Transfer this fetch to the model so a quick tab change won't abort an in-flight home row.
            if model.rows[library] == nil || model.rows[library]?.state == .idle {
                Task { await model.loadRow(library) }
            }
        }
    }
}

/// The backdrop, metadata and paging controls follow the AIOStreams home hero.
private struct Spotlight: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    @Environment(\.contentHeight) private var height
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var detailed: MediaItem?
    @State private var hovering = false
    var items: [MediaItem]

    private var small: Bool { width < 570 }
    private var index: Int { min(max(0, model.heroIndex), items.count - 1) }
    private var heroHeight: CGFloat {
        if small { return min(660, max(405, height * 0.76)) }
        return min(755, max(350, min(height * 0.645, width * 0.66)))
    }

    var body: some View {
        let seed = items[index]
        let item = detailed?.id == seed.id ? detailed ?? seed : seed
        VStack(spacing: 0) {
            Spacer(minLength: small ? 90 : 60)
            VStack(alignment: small ? .center : .leading, spacing: small ? 12 : 16) {
                Button { model.open(item) } label: {
                    TitleLogo(item: item, maxHeight: small ? 100 : 116, centered: small)
                }
                .buttonStyle(.plain).accessibilityIdentifier("hero.title")
                metadata(item)
                if !item.overview.isEmpty {
                    Text(verbatim: item.overview).font(small ? .subheadline : .body)
                        .lineSpacing(small ? 2 : 4).lineLimit(small ? 2 : 3)
                        .foregroundStyle(.white.opacity(0.81))
                        .multilineTextAlignment(small ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions(item)
                if small && items.count > 1 { indicator }
            }
            .frame(maxWidth: small ? .infinity : min(680, max(387, width * 0.54)),
                   alignment: small ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: small ? .center : .leading)
            .padding(.horizontal, Film.margin(width)).padding(.bottom, small ? 0 : 28)
        }
        .frame(minHeight: heroHeight)
        .background {
            ZStack {
                Artwork(item: item, kind: .backdrop, width: 1600)
                    .overlay {
                        if !small {
                            LinearGradient(colors: [.black.opacity(0.61), .black.opacity(0.34), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                    }
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.14), location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: .black.opacity(small ? 0.49 : 0.30), location: 0.70),
                    .init(color: .black.opacity(0.74), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .mask(
                LinearGradient(stops: [
                    .init(color: .black, location: 0.68), .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            )
            .contentShape(.rect)
            .onTapGesture { model.open(item) }
        }
        .overlay(alignment: .bottomTrailing) {
            if !small && items.count > 1 {
                indicator.padding(.trailing, Film.margin(width)).padding(.bottom, 20)
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 36).onEnded { gesture in
            let delta = gesture.translation
            if abs(delta.width) > abs(delta.height) * 1.4 { step(delta.width < 0 ? 1 : -1) }
        })
        .onHover { hovering = $0 }
        .task(id: seed.id) {
            if !model.isDemo, seed.overview.isEmpty || seed.logoTag == nil {
                let result = try? await model.service.item(id: seed.id)
                if !Task.isCancelled, let result, result.id == seed.id { detailed = result }
            }
        }
        .task(id: seed.id + String(shouldRotate)) {
            guard shouldRotate else { return }
            do { try await Task.sleep(for: .seconds(9)) } catch { return }
            if shouldRotate { step(1) }
        }
    }

    private var shouldRotate: Bool {
        !reduceMotion && !voiceOver && !hovering && scenePhase == .active && model.path.isEmpty &&
        model.playing == nil && !model.showingAccount && items.count > 1
    }

    private func metadata(_ item: MediaItem) -> some View {
        HStack(spacing: 10) {
            if let year = item.year { Text(String(year)) }
            if let rating = item.rating, rating > 0 {
                if item.year != nil { Text("·").foregroundStyle(.secondary) }
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    Text(rating, format: .number.precision(.fractionLength(1)))
                }
            }
            if item.year != nil || (item.rating ?? 0) > 0 { Text("·").foregroundStyle(.secondary) }
            Text(item.genres.isEmpty ? item.kind.title : item.genres.prefix(3).joined(separator: ", "))
            if item.year == nil, let length = item.lengthText { Text("·"); Text(length) }
        }
        .lineLimit(1).minimumScaleFactor(0.8).font(.subheadline.weight(.medium))
        .foregroundStyle(Film.foreground)
    }

    private func actions(_ item: MediaItem) -> some View {
        HStack(spacing: 10) {
            Button { model.play(item) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "play.fill")
                    Text(item.kind == .series ? "Episodes" : (item.resumable ? "Resume" : "Play"))
                }.frame(minWidth: small ? 108 : 52)
            }
            .buttonStyle(FilmButton(kind: .bright, height: 44)).accessibilityIdentifier("hero.play")
            Button { model.open(item) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "info.circle").font(.system(size: 18))
                    if !small { Text("More info").font(.body.weight(.medium)) }
                }
                .foregroundStyle(Film.foreground)
                .padding(.horizontal, small ? 0 : 20)
                .frame(minWidth: 44, minHeight: 44)
                .background(.black.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.15))).contentShape(Capsule())
            }
            .buttonStyle(.plain).accessibilityIdentifier("hero.details").accessibilityLabel("More info")
        }
        .padding(.top, 2)
    }

    private var indicator: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                Button { step(i - index) } label: {
                    Capsule().fill(i == index ? Color.white : Color.white.opacity(0.41))
                        .frame(width: i == index ? 23 : 6, height: 6)
                        .padding(.horizontal, 4).frame(height: 32).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Show \(items[i].name)")
                .accessibilityAddTraits(i == index ? .isSelected : [])
            }
        }
    }

    private func step(_ delta: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.27)) {
            model.heroIndex = (index + delta + items.count) % items.count
        }
    }
}
