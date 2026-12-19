// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct HeartButton: View {
    @Environment(LibraryModel.self) private var model
    let item: MediaItem
    var size: CGFloat = 46
    var body: some View {
        let saved = model.isFavorite(item)
        Button { Task { await model.toggleFavorite(item) } } label: {
            if model.changingFavorites.contains(item.id) {
                ProgressView().controlSize(.small).frame(width: size, height: size)
            } else {
                RoundIcon(symbol: saved ? "heart.fill" : "heart", selected: saved, size: size)
            }
        }
        .buttonStyle(.plain)
        .disabled(model.changingFavorites.contains(item.id))
        .accessibilityLabel(saved ? "Remove from favorites" : "Add to favorites")
        .accessibilityIdentifier("favorite.toggle")
        .help(saved ? "Remove from favorites" : "Add to favorites")
    }
}

struct MediaCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItem
    var horizontal = false
    @State private var hovering = false

    var body: some View {
        Button {
            if horizontal && item.playable { model.play(item) }
            else { model.open(item) }
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                Artwork(item: item, kind: horizontal ? .thumbnail : .poster, width: horizontal ? 720 : 460)
                    .aspectRatio(horizontal ? 16.0/9.0 : 2.0/3.0, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        if horizontal && item.fraction > 0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Color.white.opacity(0.26)
                                    Film.brand.frame(width: geo.size.width * item.fraction)
                                }
                            }
                            .frame(height: 4)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if model.isFavorite(item) {
                            Image(systemName: "heart.fill").font(.caption2.bold()).foregroundStyle(Film.accent)
                                .padding(7).background(.black.opacity(0.67), in: Circle()).padding(8)
                        }
                    }
                    .overlay {
                        if hovering && !reduceMotion {
                            Color.black.opacity(0.22)
                            RoundIcon(symbol: horizontal && item.playable ? "play.fill" : "arrow.up.right", size: 40)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(hovering ? 0.36 : 0.11), lineWidth: 0.8))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: item.seriesName ?? item.name).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Film.foreground).lineLimit(1)
                        if let remaining {
                            Spacer(minLength: 4)
                            Text(remaining).font(.system(size: 11)).foregroundStyle(.white.opacity(0.58)).lineLimit(1)
                        }
                    }
                    Text(verbatim: caption).font(.caption).foregroundStyle(Film.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.16), value: hovering)
        .accessibilityIdentifier("card.\(item.id)")
        .accessibilityLabel([item.seriesName ?? item.name, caption, remaining].compactMap { $0 }.joined(separator: ", "))
        .contextMenu {
            if item.playable {
                Button(item.resumable ? "Resume" : "Play", systemImage: "play.fill") { model.play(item) }
                Button("Versions", systemImage: "rectangle.stack") { model.play(item, chooseVersion: true) }
            }
            Button("Details", systemImage: "info.circle") { model.open(item) }
            if item.kind == .movie || item.kind == .series {
                Button(model.isFavorite(item) ? "Remove from favorites" : "Add to favorites",
                       systemImage: model.isFavorite(item) ? "heart.slash" : "heart") {
                    Task { await model.toggleFavorite(item) }
                }
            }
        }
    }

    private var caption: String {
        if item.kind == .episode { return [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: "  ") }
        return item.year.map(String.init) ?? item.genres.last ?? item.kind.title
    }

    private var remaining: String? {
        guard horizontal, item.resumable, item.duration > item.position, item.duration < 1e9 else { return nil }
        let seconds = Int(item.duration - item.position)
        if seconds < 60 { return "\(seconds)s left" }
        let minutes = (seconds + 59) / 60
        return minutes < 60 ? "\(minutes)m left" : "\(minutes / 60)h \(minutes % 60)m left"
    }
}

struct Rail: View {
    @Environment(\.contentWidth) private var width
    let title: String
    let items: [MediaItem]
    var horizontal = false
    var showAll: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leadingID: String?
    private var inset: CGFloat { Film.margin(width) }
    private var spacing: CGFloat { width < 560 ? 11 : 14 }
    private var pageSize: Int { max(1, Int((width - inset * 2 + spacing) / (cardWidth + spacing))) }
    private var startIndex: Int { items.firstIndex(where: { $0.id == leadingID }) ?? 0 }
    private var lastIndex: Int { max(0, items.count - pageSize) }
    private var cardWidth: CGFloat {
        if horizontal { return min(336, max(201, width * (width < 560 ? 0.61 : width < 920 ? 0.33 : 0.235))) }
        return min(198, max(122, width * (width < 560 ? 0.33 : 0.20)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: width < 560 ? 18 : 20, weight: .semibold)).foregroundStyle(Film.foreground).tracking(-0.45).lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let showAll {
                    Button(action: showAll) {
                        HStack(spacing: 6) {
                            if horizontal { Image(systemName: "clock.arrow.circlepath").font(.caption) }
                            Text(horizontal ? "Activity" : "See all")
                            if !horizontal { Image(systemName: "chevron.right").font(.caption2.bold()) }
                        }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Film.foreground)
                        .padding(.horizontal, horizontal ? 13 : 4).frame(minHeight: 32)
                        .background(.white.opacity(horizontal ? 0.09 : 0), in: Capsule()).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel(horizontal ? "Activity" : "See all \(title)")
                }
                if width >= 650 && items.count > pageSize {
                    arrow(-1)
                    arrow(1)
                }
            }.padding(.horizontal, inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(items) { item in
                        MediaCard(item: item, horizontal: horizontal).frame(width: cardWidth)
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $leadingID, anchor: .leading)
            .scrollIndicators(.hidden)
        }
    }

    private func arrow(_ direction: Int) -> some View {
        let disabled = direction < 0 ? startIndex == 0 : startIndex >= lastIndex
        return Button {
            let target = max(0, min(lastIndex, startIndex + direction * pageSize))
            guard items.indices.contains(target) else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) { leadingID = items[target].id }
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30).background(.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.48 : 1)
        .accessibilityLabel((direction < 0 ? "Previous titles in " : "Next titles in ") + title)
    }
}

struct MediaGrid: View {
    @Environment(\.contentWidth) private var width
    var items: [MediaItem]
    private var columns: [GridItem] {
        let size = width < 520 ? max(94, (width - 72) / 3) : (width < 820 ? 133.0 : 163.0)
        return [GridItem(.adaptive(minimum: size), spacing: width < 520 ? 11 : 17, alignment: .top)]
    }
    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
            ForEach(items) { item in MediaCard(item: item) }
        }
        .padding(.horizontal, Film.margin(width))
    }
}

struct SkeletonRow: View {
    @Environment(\.contentWidth) private var width
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Capsule().fill(.white.opacity(0.09)).frame(width: 159, height: 19)
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.054)).aspectRatio(2.0/3.0, contentMode: .fit)
                }
            }
        }
        .padding(.horizontal, Film.margin(width))
        .accessibilityHidden(true)
    }
}
