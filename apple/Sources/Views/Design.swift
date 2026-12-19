// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import ImageIO

/// The neutral ramp and violet brand colors follow packages/ui/theme.css.
enum Film {
    static let ink = Color(white: 7/255)
    static let panel = Color(white: 28/255)
    static let accent = Color(red: 159/255, green: 146/255, blue: 1)
    static let brand = Color(red: 97/255, green: 82/255, blue: 223/255)
    static let highlight = Color(red: 212/255, green: 208/255, blue: 1)
    static let foreground = Color(white: 209/255)
    static let secondary = Color(white: 0.67)
    static let divider = Color.white.opacity(0.10)
    static func margin(_ width: CGFloat) -> CGFloat { width < 640 ? 16 : (width < 900 ? 20 : 26) }
}

struct Wordmark: View {
    var size: CGFloat = 23
    var body: some View {
        HStack(spacing: size * 0.17) {
            Image("BrandMark").resizable().scaledToFit()
                .frame(width: size * 1.43, height: size * 1.43)
            Text("SamStream").font(.system(size: size, weight: .bold, design: .rounded))
                .tracking(-size * 0.038).foregroundStyle(.white)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SamStream")
    }
}

struct FilmButton: ButtonStyle {
    enum Kind { case primary, bright, glass, dark }
    var kind: Kind = .glass
    var fullWidth = false
    var height: CGFloat = 46
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(kind == .bright ? Film.ink : .white)
            .padding(.horizontal, 20)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background {
                switch kind {
                case .bright: Capsule().fill(Color.white)
                case .primary: Capsule().fill(Film.brand)
                case .glass: Capsule().fill(.thinMaterial).overlay(Capsule().fill(.white.opacity(0.035)))
                case .dark: Capsule().fill(Film.panel)
                }
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.13), lineWidth: 0.75))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(!isEnabled ? 0.48 : (configuration.isPressed ? 0.8 : 1))
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct RoundIcon: View {
    var symbol: String
    var selected = false
    var size: CGFloat = 43

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(selected ? Film.accent : .white)
            .frame(width: size, height: size)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 0.75))
            .contentShape(Circle())
    }
}

struct Eyebrow: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.bold)).tracking(1.65).foregroundStyle(Film.highlight)
    }
}

struct Notice: View {
    var message: String
    var actionTitle = "Try again"
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Text(message).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button(actionTitle, systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(FilmButton(kind: .dark, height: 42))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }
}

struct BlankPage: View {
    var icon: String
    var title: String
    var explanation: String
    var action: String? = nil
    var perform: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 17) {
            Image(systemName: icon).font(.system(size: 37, weight: .light))
                .foregroundStyle(Film.highlight).frame(width: 82, height: 82)
                .background(Film.accent.opacity(0.09), in: Circle())
            Text(title).font(.title2.bold())
            Text(explanation).font(.body).foregroundStyle(.secondary).frame(maxWidth: 362)
            if let action, let perform {
                Button(action, action: perform).buttonStyle(FilmButton(kind: .bright)).padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension MediaItem {
    var lengthText: String? {
        guard duration.isFinite, duration > 0, duration < 1e9 else { return nil }
        let total = Int(duration)
        if total < 60 { return "\(total) sec" }
        if total >= 3600 { return "\(total / 3600)h \(total / 60 % 60)m" }
        return "\(total / 60) min"
    }
    var byline: String {
        let chips = [year.map(String.init), certification, lengthText, genres.first].compactMap { $0 }.filter { !$0.isEmpty }
        return chips.isEmpty ? kind.title : chips.joined(separator: "  ·  ")
    }
    var resumable: Bool { !played && position > 0 }
}

/// Images are decoded off the main actor and only retained for this signed-in
/// library. Neither the request URLs nor the resulting pixels are cached on disk.
actor ArtworkCache {
    private let cache = NSCache<NSString, CGImage>()
    private var active: [String: Task<CGImage?, Never>] = [:]
    private let service: any MediaService
    init(_ service: any MediaService) {
        self.service = service
        cache.totalCostLimit = 76 * 1024 * 1024
        cache.countLimit = 160
    }

    func image(_ item: MediaItem, kind: ArtKind, width: Int) async -> CGImage? {
        let tag = (kind == .logo ? item.logoTag : (kind == .poster ? item.posterTag : (kind == .thumbnail ? item.thumbnailTag : item.backdropTag))) ?? ""
        let key = "\(kind.rawValue)|\(width)|\(tag)|\(item.id)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let task = active[key] { return await task.value }
        let job = Task.detached(priority: .userInitiated) { [service] () -> CGImage? in
            var kinds = [kind]
            if kind == .thumbnail { kinds.append(.backdrop) }
            if kind == .thumbnail || kind == .backdrop { kinds.append(.poster) }
            for variant in kinds {
                guard !Task.isCancelled else { break }
                guard let bytes = try? await service.artwork(for: item, kind: variant, width: width),
                      let bitmap = decode(bytes, limit: kind == .poster ? width * 3 / 2 : width) else { continue }
                return bitmap
            }
            return nil
        }
        active[key] = job
        let result = await job.value
        active[key] = nil
        if let result { cache.setObject(result, forKey: key as NSString, cost: result.bytesPerRow * result.height) }
        return result
    }
}

private func decode(_ bytes: Data, limit: Int) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: limit,
        kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
}

struct Artwork: View {
    @Environment(\.artworkCache) private var cache
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var item: MediaItem
    var kind: ArtKind
    var width: Int
    @State private var bitmap: CGImage?
    @State private var ready = false

    var body: some View {
        Rectangle().fill(Film.panel).overlay {
            if let bitmap {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFill().transition(.opacity)
            } else {
                LinearGradient(colors: [Film.panel, Color(red: 0.17, green: 0.12, blue: 0.15)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        if ready {
                            VStack(spacing: 10) {
                                Image(systemName: item.kind == .movie ? "film" : "tv").font(.title)
                                if kind == .poster {
                                    Text(verbatim: item.name).font(.headline).multilineTextAlignment(.center)
                                        .lineLimit(4).padding(.horizontal, 12)
                                }
                            }.foregroundStyle(.white.opacity(0.68))
                        }
                    }
            }
        }
        .clipped().accessibilityHidden(true)
        .task(id: "\(item.id)|\(kind.rawValue)|\(width)|\(item.posterTag ?? "")|\(item.backdropTag ?? "")") {
            bitmap = nil
            ready = false
            let decoded = await cache?.image(item, kind: kind, width: width)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                bitmap = decoded
                ready = true
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var artworkCache: ArtworkCache? = nil
    @Entry var contentWidth: CGFloat = 390
    @Entry var contentHeight: CGFloat = 844
    @Entry var compactLayout: Bool = false
    @Entry var foldBand: CGRect? = nil
}

/// Jellyfin may supply transparent title treatment artwork distinct from a poster.
/// A missing or unsupported image always falls back to the actual accessible title.
struct TitleLogo: View {
    @Environment(\.artworkCache) private var cache
    @Environment(\.contentWidth) private var width
    let item: MediaItem
    let maxHeight: CGFloat
    let centered: Bool
    @State private var artwork: CGImage?

    // Give the offline titles their own lettering without depending on a
    // server image. The production path uses the artwork supplied by the profile.
    private var demoTitle: some View {
        let literary = ["lunar", "night", "pole"].contains(item.id)
        let bold = ["flare", "mars"].contains(item.id)
        let size = centered ? 37.0 : min(max(width * 0.059, 38), 58)
        return Text(verbatim: item.name.uppercased())
            .font(.system(size: size, weight: bold ? .black : literary ? .regular : .semibold,
                          design: literary ? .serif : .default))
            .fontWidth(bold ? .compressed : .standard).italic(item.id == "flare")
            .tracking(bold ? 1 : size * 0.105)
            .lineLimit(item.name.count > 12 ? 2 : 1).minimumScaleFactor(0.50)
            .multilineTextAlignment(centered ? .center : .leading)
            .foregroundStyle(item.id == "disk" || literary ? Color(red: 1, green: 0.93, blue: 0.79) : .white)
            .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
    }

    var body: some View {
        Group {
            if let artwork {
                Image(decorative: artwork, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: min(width * 0.75, 400), maxHeight: maxHeight,
                           alignment: centered ? .center : .leading)
            } else if item.trailer?.isFileURL == true, item.kind != .episode {
                demoTitle
            } else {
                Text(verbatim: item.name)
                    .font(.system(size: centered ? 37 : min(max(width * 0.061, 39), 57), weight: .bold))
                    .tracking(centered ? -1.3 : -1.9).lineLimit(2).minimumScaleFactor(0.58)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(item.name)
        .task(id: "\(item.id)-\(item.logoTag ?? "")") {
            artwork = nil
            guard item.logoTag != nil else { return }
            let result = await cache?.image(item, kind: .logo, width: 832)
            if !Task.isCancelled { artwork = result }
        }
    }
}

/// Match the original player's art wash using a downsampled, blurred copy of the
/// current backdrop. Reuse the image cache instead of making a second request.
struct BackdropWash: View {
    @Environment(\.artworkCache) private var cache
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItem
    @State private var wash: CGImage?

    var body: some View {
        Film.ink.overlay {
            if let wash, !reduceTransparency {
                GeometryReader { proxy in
                    Image(decorative: wash, scale: 1).resizable()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(1.22).blur(radius: 64, opaque: true).opacity(0.52)
                }
                .clipped()
                .overlay(.linearGradient(colors: [.clear, Film.ink.opacity(0.42)], startPoint: .top, endPoint: .bottom))
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        .task(id: item.id) {
            guard !reduceTransparency else { return }
            let result = await cache?.image(item, kind: .backdrop, width: 1600)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { wash = result }
        }
    }
}
