// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct TitleView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    @Environment(\.contentHeight) private var height
    @Environment(\.foldBand) private var fold
    @Environment(\.openURL) private var openURL
    let seed: MediaItem
    @State private var details: MediaItem?
    @State private var seasons: [MediaItem] = []
    @State private var episodes: [MediaItem] = []
    @State private var loadedSeasonID: String?
    @State private var next: MediaItem?
    @State private var similar: [MediaItem] = []
    @State private var detailsState: LoadState = .idle
    @State private var seasonState: LoadState = .idle
    @State private var episodeState: LoadState = .idle
    @State private var retryKey = 0
    @State private var episodeRetry = 0

    private var item: MediaItem {
        guard var result = details else { return seed }
        result.trailer = result.trailer ?? seed.trailer
        result.imdbID = result.imdbID ?? seed.imdbID
        result.tmdbID = result.tmdbID ?? seed.tmdbID
        if result.logoTag == nil {
            result.logoTag = seed.logoTag
            result.logoID = seed.logoID
        }
        // Some episode detail responses omit context included in the season list.
        if result.kind == .episode {
            result.seriesID = result.seriesID ?? seed.seriesID
            result.seriesName = result.seriesName ?? seed.seriesName
            result.seasonID = result.seasonID ?? seed.seasonID
            result.seasonNumber = result.seasonNumber ?? seed.seasonNumber
            result.episodeNumber = result.episodeNumber ?? seed.episodeNumber
        }
        return result
    }
    private var heading: MediaItem {
        var title = item
        // A series logo in place of the episode title would hide its name.
        if title.kind == .episode && title.logoID != title.id { title.logoTag = nil }
        return title
    }
    private var gutter: CGFloat { Film.margin(width) }
    private var centered: Bool { width < 640 }
    private var continuation: MediaItem? {
        model.continueWatching.first { $0.seriesID == seed.id && $0.kind == .episode && $0.playable && $0.resumable }
    }
    private var currentSeason: MediaItem? {
        if let selected = model.selectedSeason[seed.id],
           let season = seasons.first(where: { $0.id == selected }) { return season }
        for candidate in [continuation, next].compactMap({ $0 }) {
            if let season = seasons.first(where: { $0.id == candidate.seasonID }) { return season }
            if let number = candidate.seasonNumber,
               let season = seasons.first(where: { $0.seasonNumber == number }) { return season }
        }
        let regular = seasons.filter { ($0.seasonNumber ?? 1) > 0 && !$0.isVirtual }
        return regular.first { !$0.played } ?? regular.first ?? seasons.first
    }

    private var playable: MediaItem? {
        if item.playable { return withProgress(item) }
        guard item.kind == .series else { return nil }
        guard let season = currentSeason else { return continuation ?? next }
        // Never offer the previous season's Play action while switching seasons.
        guard loadedSeasonID == season.id, episodeState == .ready else {
            return [continuation, next].compactMap { $0 }.first { $0.seasonID == season.id }
        }
        let available = episodes.filter(\.playable)
        if let resume = continuation, let episode = available.first(where: { $0.id == resume.id && !$0.played }) {
            return withProgress(episode)
        }
        return available.first(where: \.resumable)
            ?? available.first { $0.id == next?.id && !$0.played }
            ?? available.first { !$0.played } ?? available.first
    }

    // The resume feed can contain newer progress than a cached metadata response.
    private func withProgress(_ video: MediaItem) -> MediaItem {
        guard video.playable, let latest = model.continueWatching.first(where: {
            $0.matches(video) && $0.playable && $0.resumable
        }) else { return video }
        var updated = video
        updated.played = latest.played
        updated.position = latest.position
        if updated.duration == 0 { updated.duration = latest.duration }
        return updated
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                feature
                if case .failed(let message) = detailsState {
                    Notice(message: message) { retryKey += 1 }.padding(.horizontal, gutter)
                }
                if item.kind == .series { seasonSection }
                if !item.cast.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Starring").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(verbatim: item.cast.joined(separator: ", ")).foregroundStyle(.white.opacity(0.8))
                    }.padding(.horizontal, gutter)
                }
                if !similar.isEmpty { Rail(title: "More Like This", items: similar) }
            }
            .padding(.bottom, 45)
        }
        .background(BackdropWash(item: item))
        #if os(iOS)
        .ignoresSafeArea(.container, edges: fold == nil ? .top : [])
        .navigationTitle("").inlineTitle()
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        #else
        .navigationTitle(item.seriesName ?? item.name)
        #endif
        .task(id: "\(seed.id)-\(model.updateID)-\(retryKey)") { await load() }
        .task(id: "\(seed.id)-\(item.kind.rawValue)-\(model.updateID)-\(retryKey)") {
            if item.kind == .series { await loadSeasons() }
        }
        .task(id: "\(seed.id)-\(currentSeason?.id ?? "")-\(model.updateID)-\(episodeRetry)") {
            if item.kind == .series, let season = currentSeason { await loadEpisodes(season) }
        }
    }

    private var feature: some View {
        HStack(alignment: .bottom, spacing: 28) {
            if width >= 780 && fold == nil && item.kind != .episode {
                Artwork(item: item, kind: .poster, width: 460)
                    .aspectRatio(2.0 / 3, contentMode: .fit).frame(width: min(222, width * 0.2))
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.1)))
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
            }
            VStack(alignment: centered ? .center : .leading, spacing: 14) {
                if let series = item.seriesName, let id = item.seriesID {
                    Button {
                        if let seasonID = item.seasonID { model.selectedSeason[id] = seasonID }
                        if case .title(let previous) = model.path.dropLast().last, previous.id == id {
                            model.path.removeLast()
                        } else { model.open(MediaItem(id: id, name: series, kind: .series)) }
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: series)
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        }.font(.subheadline.weight(.semibold)).foregroundStyle(Film.highlight)
                    }.buttonStyle(.plain)
                }
                TitleLogo(item: heading, maxHeight: centered ? 96 : 122, centered: centered)
                    .accessibilityAddTraits(.isHeader)
                TitleMetadata(item: item, centered: centered)
                if !item.overview.isEmpty {
                    Synopsis(text: item.overview)
                } else if detailsState.pending { ProgressView().controlSize(.small) }
                playbackActions
            }
            .frame(maxWidth: 710, alignment: centered ? .center : .leading)
        }
        .padding(.horizontal, gutter)
        .padding(.top, fold != nil ? 14 : centered ? min(height * 0.39, width * 0.92) : 112)
        .frame(maxWidth: .infinity, minHeight: fold == nil && !centered ? min(525, width * 0.5) : 0,
               alignment: centered ? .bottom : .bottomLeading)
        .background(alignment: .top) {
            if fold == nil {
                Artwork(item: item, kind: item.kind == .episode ? .thumbnail : .backdrop, width: 1600)
                    .frame(height: centered ? min(height * 0.56, width * 1.26) : min(680, width * 0.63))
                    .overlay {
                        if !centered {
                            LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.55), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                        }
                    }
                    .overlay(LinearGradient(colors: [.black.opacity(0.26), .clear, .black.opacity(0.64)],
                                            startPoint: .top, endPoint: .bottom))
                    .mask(LinearGradient(stops: [.init(color: .white, location: 0.53),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var playbackActions: some View {
        if centered {
            primaryActions
            HStack(alignment: .top, spacing: 0) { secondaryActions }
                .frame(maxWidth: 390)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { primaryActions; secondaryActions }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 10) {
                    primaryActions
                    HStack(spacing: 10) { secondaryActions }
                }
            }
        }
    }

    private var primaryActions: some View {
        HStack(spacing: 10) {
            if let video = playable {
                Button { model.play(video) } label: {
                    Label(video.playTitle, systemImage: "play.fill").lineLimit(1).minimumScaleFactor(0.75)
                }
                .buttonStyle(FilmButton(kind: .bright, fullWidth: centered, height: 48))
                .accessibilityIdentifier("detail.play")
                if video.resumable {
                    Button { model.play(video, fromBeginning: true) } label: {
                        RoundIcon(symbol: "arrow.counterclockwise", size: 46)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Play from beginning")
                    .accessibilityIdentifier("detail.restart").help("Play from beginning")
                }
            } else if item.isVirtual {
                Text("Not yet available").font(.subheadline).foregroundStyle(Film.secondary)
            } else if item.kind == .series && (seasonState.pending || (currentSeason != nil && episodeState.pending)) {
                ProgressView().controlSize(.small).frame(height: 48)
            }
        }
    }

    @ViewBuilder private var secondaryActions: some View {
        if let trailer = item.trailer, JellyfinClient.isSecure(trailer) || (model.isDemo && trailer.isFileURL) {
            detailAction("Trailer", symbol: "movieclapper") { preview(trailer) }
                .accessibilityLabel("Preview").accessibilityIdentifier("detail.preview")
                .help("Play trailer")
        }
        if [.movie, .series].contains(item.kind) {
            if centered {
                let saved = model.isFavorite(item)
                detailAction(saved ? "Favorited" : "Favorite", symbol: saved ? "heart.fill" : "heart",
                             selected: saved, busy: model.changingFavorites.contains(item.id)) {
                    Task { await model.toggleFavorite(item) }
                }
                .accessibilityLabel(saved ? "Remove from favorites" : "Add to favorites")
                .accessibilityIdentifier("favorite.toggle")
            } else { HeartButton(item: item) }
        }
        if let video = playable, video.playable {
            detailAction("Versions", symbol: "rectangle.stack") { model.play(video, chooseVersion: true) }
                .accessibilityIdentifier("detail.versions")
                .help("Choose a version of \(video.name)")
        }
    }

    private func detailAction(_ title: String, symbol: String, selected: Bool = false,
                              busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if centered {
                VStack(spacing: 5) {
                    RoundIcon(symbol: symbol, selected: selected, size: 44)
                        .opacity(busy ? 0 : 1)
                        .overlay { if busy { ProgressView().controlSize(.small) } }
                    Text(title).font(.caption).foregroundStyle(Film.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity).contentShape(.rect)
            } else {
                Label(title, systemImage: symbol).labelStyle(.titleAndIcon).lineLimit(1)
                    .padding(.horizontal, 10).frame(minHeight: 46).contentShape(.rect)
            }
        }
        .buttonStyle(.plain).disabled(busy)
    }

    private func preview(_ url: URL) {
        if (url.isFileURL && model.isDemo) || (JellyfinClient.isSecure(url) &&
            ["mp4", "m4v", "mov", "m3u8"].contains(url.pathExtension.lowercased())) {
            model.playing = PlaybackRequest(item: item, previewURL: url)
        } else if JellyfinClient.isSecure(url) {
            openURL(url)
        }
    }

    @ViewBuilder private var seasonSection: some View {
        Text("Episodes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, gutter)
        if let active = currentSeason {
            SeasonPicker(seasons: seasons, series: item, active: active)
                .padding(.top, -15)
        }
        VStack(alignment: .leading, spacing: 16) {
            if case .failed(let message) = seasonState {
                Notice(message: message) { retryKey += 1 }
            } else if seasonState == .ready && seasons.isEmpty {
                Notice(message: "No seasons are available yet.") { retryKey += 1 }
            } else if loadedSeasonID != currentSeason?.id || episodeState.pending {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(18)
            } else if case .failed(let message) = episodeState {
                Notice(message: message) { episodeRetry += 1 }
            } else if episodes.isEmpty {
                Notice(message: "No episodes are available in this season.") { episodeRetry += 1 }
            } else {
                let count = episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes"
                let year = currentSeason?.year.map { "\($0)  ·  " } ?? ""
                Text(verbatim: year + count).font(.subheadline).foregroundStyle(Film.secondary)
                let columns = width >= 930 ? 2 : 1
                let layout = Array(repeating: GridItem(.flexible(), spacing: 32, alignment: .topLeading), count: columns)
                LazyVGrid(columns: layout, spacing: 18) {
                    ForEach(episodes) { episode in
                        EpisodeLine(episode: withProgress(episode), cellWidth: (width - 2 * gutter) / CGFloat(columns))
                    }
                }
            }
        }
        .padding(.horizontal, gutter).padding(.top, -12)
    }

    private func load() async {
        detailsState = .loading
        async let recommendations = try? model.service.similar(itemID: seed.id)
        do {
            let result = try await model.service.item(id: seed.id)
            try Task.checkCancellation()
            // A catalog may advertise a BoxSet as a film or show. Correct just
            // the route we loaded so Back still leads directly to the catalog.
            if result.kind == .collection {
                guard case .title(let current) = model.path.last, current.id == seed.id else { return }
                let library = Library(id: result.id, name: result.name, kind: .collection)
                model.path[model.path.count - 1] = .collection(library)
                return
            }
            details = result
            detailsState = .ready
        } catch { if !Task.isCancelled { detailsState = .failed(displayMessage(error)) } }
        let titles = await recommendations ?? []
        if !Task.isCancelled { similar = titles.filter { $0.id != seed.id } }
    }

    private func loadSeasons() async {
        seasonState = .loading
        async let target = try? model.service.nextUp(seriesID: seed.id)
        do {
            let seasonList = try await model.service.seasons(seriesID: seed.id)
            try Task.checkCancellation()
            seasons = seasonList
            seasonState = .ready
            let nextEpisode = await target?.first { $0.kind == .episode && $0.playable }
            try Task.checkCancellation()
            next = nextEpisode
        } catch { if !Task.isCancelled { seasonState = .failed(displayMessage(error)) } }
    }

    private func loadEpisodes(_ season: MediaItem) async {
        episodeState = .loading
        loadedSeasonID = season.id
        do {
            let result = try await model.service.episodes(seriesID: seed.id, seasonID: season.id)
            try Task.checkCancellation()
            guard currentSeason?.id == season.id else { return }
            episodes = result
            episodeState = .ready
        } catch {
            if !Task.isCancelled && currentSeason?.id == season.id { episodeState = .failed(displayMessage(error)) }
        }
    }
}

private extension MediaItem {
    var playTitle: String {
        let action = resumable ? "Resume" : "Play"
        if kind == .episode, let seasonNumber, let episodeNumber {
            return action + String(format: " S%02ldE%02ld", seasonNumber, episodeNumber)
        }
        return resumable ? "Resume from " + PlayerClock.label(position) : action
    }
}

private struct TitleMetadata: View {
    let item: MediaItem
    let centered: Bool
    var body: some View {
        let facts = [item.episodeLabel, item.year.map(String.init), item.certification, item.lengthText]
            .compactMap { $0 }.filter { !$0.isEmpty }
        HStack(spacing: 9) {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, value in
                if index > 0 { Text("•").foregroundStyle(.tertiary).accessibilityHidden(true) }
                if value == item.certification {
                    Text(verbatim: value).font(.caption.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.3)))
                } else { Text(verbatim: value) }
            }
            if let rating = item.rating, rating > 0, rating <= 10 {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
                    Text(rating, format: .number.precision(.fractionLength(1)))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Rating \(rating, specifier: "%.1f") out of 10")
            }
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.77).foregroundStyle(.white.opacity(0.82))
        if !item.genres.isEmpty {
            ViewThatFits(in: .horizontal) {
                genres.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { genres }.scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        }
    }

    private var genres: some View {
        HStack(spacing: 6) {
            ForEach(Array(item.genres.enumerated()), id: \.offset) { _, genre in
                Text(verbatim: genre).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.93))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.white.opacity(0.05), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
            }
        }
    }
}

private struct Synopsis: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(verbatim: text).lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                .background {
                    Text(verbatim: text).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || fullHeight > visibleHeight + 1 {
                Button(expanded ? "Show less" : "More") { expanded.toggle() }
                    .buttonStyle(.plain).font(.subheadline.weight(.medium)).foregroundStyle(Film.highlight)
            }
        }
        .font(.body).lineSpacing(4).foregroundStyle(.white.opacity(0.81))
    }
}

private struct SeasonPicker: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.contentWidth) private var width
    let seasons: [MediaItem]
    let series: MediaItem
    let active: MediaItem

    var body: some View {
        // As on the web, avoid repeating the series poster when a library has no season art.
        let posters = width >= 640 && seasons.contains { $0.posterTag != nil && $0.posterTag != series.posterTag }
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: posters ? 14 : 8) {
                    ForEach(seasons) { season in
                        let selected = active.id == season.id
                        Button { model.selectedSeason[series.id] = season.id } label: {
                            if posters {
                                VStack(alignment: .leading, spacing: 8) {
                                    Artwork(item: season.posterTag != nil ? season : series, kind: .poster, width: 300)
                                        .aspectRatio(2.0 / 3, contentMode: .fit)
                                        .clipShape(.rect(cornerRadius: 8)).opacity(selected ? 1 : 0.55)
                                        .overlay(alignment: .topTrailing) {
                                            if season.played { WatchedBadge() }
                                        }
                                    Text(verbatim: season.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                        .foregroundStyle(selected ? .white : Film.secondary)
                                    Capsule().fill(selected ? Film.accent : .clear).frame(width: 24, height: 2)
                                }.frame(width: 108)
                            } else {
                                HStack(spacing: 5) {
                                    Text(verbatim: season.name)
                                    if season.played { Image(systemName: "checkmark") }
                                }
                                .font(.subheadline.weight(.semibold)).foregroundStyle(selected ? Film.ink : .white)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(selected ? Color.white : .white.opacity(0.1), in: Capsule())
                                .frame(minHeight: 44).contentShape(.rect)
                            }
                        }
                        .buttonStyle(.plain).id(season.id)
                        .accessibilityLabel(season.name).accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("series.season.\(season.id)")
                    }
                }
                .padding(.horizontal, Film.margin(width))
            }
            .scrollIndicators(.hidden).accessibilityIdentifier("series.season")
            .onChange(of: active.id, initial: true) { _, id in proxy.scrollTo(id, anchor: .center) }
        }
    }
}

private struct WatchedBadge: View {
    var body: some View {
        Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(Film.ink)
            .frame(width: 20, height: 20).background(Film.accent, in: Circle()).padding(6)
    }
}

private struct EpisodeLine: View {
    @Environment(LibraryModel.self) private var model
    let episode: MediaItem
    let cellWidth: CGFloat
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Button { episode.playable ? model.play(episode) : model.open(episode) } label: {
                Artwork(item: episode, kind: .thumbnail, width: 580)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .frame(width: min(232, max(95, cellWidth * 0.34)))
                    .overlay {
                        if hovering && episode.playable {
                            Image(systemName: "play.fill").font(.subheadline.bold())
                                .padding(11).background(.black.opacity(0.55), in: Circle())
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if episode.played { WatchedBadge() }
                    }
                    .overlay(alignment: .bottom) {
                        if episode.resumable && episode.fraction > 0 {
                            GeometryReader { geo in Film.accent.frame(width: geo.size.width * episode.fraction) }
                                .frame(height: 4).background(.black.opacity(0.33))
                        }
                    }
                    .clipShape(.rect(cornerRadius: 8))
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityLabel(episode.playable ? "Play \(episode.name)" : "Details for \(episode.name)")
            .accessibilityIdentifier("episode.play.\(episode.id)")
            Button { model.open(episode) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    let number = episode.episodeNumber.map { "\($0). " } ?? ""
                    Text(verbatim: number + episode.name).font(.headline).lineLimit(2)
                    if episode.isVirtual {
                        Text("Not yet available").font(.caption).foregroundStyle(Film.secondary)
                    } else if let subtitle = episode.lengthText {
                        let remaining = episode.duration - episode.position
                        if episode.resumable && remaining >= 60 {
                            Text("\(Int(ceil(remaining / 60))) min left").font(.caption).foregroundStyle(Film.secondary)
                        } else { Text(subtitle).font(.caption).foregroundStyle(Film.secondary) }
                    }
                    if !episode.overview.isEmpty {
                        Text(verbatim: episode.overview).font(.callout).lineLimit(2).foregroundStyle(.white.opacity(0.73))
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        .contextMenu {
            if episode.playable {
                Button(episode.playTitle, systemImage: "play.fill") { model.play(episode) }
                Button("Versions", systemImage: "rectangle.stack") { model.play(episode, chooseVersion: true) }
                    .accessibilityIdentifier("episode.versions.\(episode.id)")
            }
            if episode.playable && episode.resumable {
                Button("Play from beginning", systemImage: "arrow.counterclockwise") {
                    model.play(episode, fromBeginning: true)
                }
            }
            Button("Episode details", systemImage: "info.circle") { model.open(episode) }
        }
    }
}
