// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct LibraryShell: View {
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Environment(ViewerProfiles.self) private var viewers
    @State private var openProfiles = false
    @State private var model: LibraryModel
    @State private var cache: ArtworkCache
    @State private var halfOpen = false

    init(service: any MediaService, isDemo: Bool) {
        _model = State(initialValue: LibraryModel(service: service, isDemo: isDemo))
        _cache = State(initialValue: ArtworkCache(service))
    }

    var body: some View {
        @Bindable var bind = model
        ZStack {
            GeometryReader { proxy in
                let division = HingeMonitor.activeDivision(proxy, halfOpen: halfOpen)
                let twoColumns = regular(proxy.size.width) && division == nil
                Group {
                    if let division {
                        foldedLayout(proxy.size, division: division)
                    } else if twoColumns {
                        // A persistent split with a narrow rail works below the system
                        // sidebar's minimum width and keeps the backdrop continuous.
                        HStack(spacing: 0) {
                            NavigationRail()
                            stack(compact: false)
                        }
                        .background {
                            if model.tab == .home, model.path.isEmpty, let item = model.featured {
                                BackdropWash(item: item)
                            } else { Film.ink.ignoresSafeArea() }
                        }
                    } else {
                        stack(compact: true)
                    }
                }
                .environment(\.compactLayout, !twoColumns)
            }
            .accessibilityHidden(model.playing != nil)
            .allowsHitTesting(model.playing == nil)
            #if os(macOS)
            if let request = model.playing {
                PlayerScreen(request: request, service: model.service, settings: viewers.active?.playback ?? ViewerPlayback(),
                             onAdvance: model.advanced, onLateReport: model.lateProgress, onClose: model.closedPlayer)
                    .id(request.id).background(Color.black).zIndex(10)
            }
            #endif
        }
        #if os(iOS)
        .fullScreenCover(item: $bind.playing) { request in
            PlayerScreen(request: request, service: model.service, settings: viewers.active?.playback ?? ViewerPlayback(),
                             onAdvance: model.advanced, onLateReport: model.lateProgress, onClose: model.closedPlayer)
                .interactiveDismissDisabled()
        }
        #endif
        .environment(model)
        .environment(\.artworkCache, cache)
        .sheet(isPresented: $bind.showingAccount, onDismiss: {
            if openProfiles {
                openProfiles = false
                viewers.showPicker()
            }
        }) {
            AccountSheet { openProfiles = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchProfiles)) { _ in
            if model.playing == nil && !model.showingAccount { viewers.showPicker() }
        }
        .alert("Couldn’t update favorites", isPresented: Binding(
            get: { model.errorNotice != nil }, set: { if !$0 { model.errorNotice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorNotice ?? "") }
        .task { await model.loadIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.foreground() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSection)) { notification in
            guard model.playing == nil, !model.showingAccount, let name = notification.object as? String,
                  let id = SectionID(rawValue: name) else { return }
            model.select(id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showAccount)) { _ in
            if model.playing == nil { model.showingAccount = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadLibrary)) { _ in
            if model.playing == nil { Task { await model.reload() } }
        }
        .modifier(HingeMonitor(halfOpen: $halfOpen))
    }

    private func regular(_ width: CGFloat) -> Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular && width >= 680
        #endif
    }

    /// A vertical hinge becomes a book with the featured title on one page.
    /// In tabletop posture the top half holds the artwork, the lower half the controls.
    private func foldedLayout(_ size: CGSize, division: CGRect) -> some View {
        let across = division.width > division.height
        let first = CGSize(width: across ? size.width : max(1, division.minX),
                           height: across ? max(1, division.minY) : size.height)
        let second = CGSize(width: across ? size.width : max(1, size.width - division.maxX),
                            height: across ? max(1, size.height - division.maxY) : size.height)
        return ZStack(alignment: .topLeading) {
            Film.ink.ignoresSafeArea()
            FoldSpotlight()
                .frame(width: first.width, height: first.height).clipped()
            stack(compact: true)
                .environment(\.foldBand, division)
                .frame(width: second.width, height: second.height)
                .offset(x: across ? 0 : division.maxX, y: across ? division.maxY : 0)
        }
    }

    private func stack(compact: Bool) -> some View {
        @Bindable var bind = model
        return GeometryReader { proxy in
            NavigationStack(path: $bind.path) {
                LandingContent()
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .title(let item): TitleView(seed: item)
                        case .collection(let library): CollectionPage(library: library)
                        case .progress: HistoryPage()
                        }
                    }
                    #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    #else
                    .toolbarBackground(.hidden, for: .windowToolbar)
                    #endif
            }
            #if os(macOS)
            .toolbar(model.playing == nil ? .automatic : .hidden, for: .windowToolbar)
            #endif
            .environment(\.contentWidth, proxy.size.width)
            .environment(\.contentHeight, proxy.size.height)
            .overlay(alignment: .bottom) {
                if compact && model.path.isEmpty { CompactTabs() }
            }
            .background(Film.ink.ignoresSafeArea())
        }
    }

}

struct HingeMonitor: ViewModifier {
    static func activeDivision(_ geometry: GeometryProxy, halfOpen: Bool) -> CGRect? {
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27.1, *) {
            if let region = geometry.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
                .first(where: { $0.isActive && $0.frame.intersects(CGRect(origin: .zero, size: geometry.size)) }) {
                return region.frame
            }
            // During a posture transition the sensor can change before the reserved band is published.
            if halfOpen, min(geometry.size.width, geometry.size.height) > 500 {
                if geometry.size.width >= geometry.size.height {
                    return CGRect(x: 0, y: geometry.size.height / 2 - 4, width: geometry.size.width, height: 8)
                }
                return CGRect(x: geometry.size.width / 2 - 4, y: 0, width: 8, height: geometry.size.height)
            }
        }
        #endif
        return nil
    }


    @Binding var halfOpen: Bool
    func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in halfOpen = context.hinge?.status == .partiallyOpen }
        } else { content }
        #else
        content
        #endif
    }
}

private enum Destination: String, CaseIterable {
    case home = "Home", discover = "Discover", search = "Search", saved = "Favorites", you = "You"

    var symbol: String {
        switch self {
        case .home: "house"
        case .discover: "safari"
        case .search: "magnifyingglass"
        case .saved: "heart"
        case .you: "person.crop.circle.fill"
        }
    }

    @MainActor func section(_ model: LibraryModel) -> SectionID? {
        switch self {
        case .home: .home
        case .discover: model.tab.filter == nil ? .movies : model.tab
        case .search: .search
        case .saved: .saved
        case .you: nil
        }
    }
}

private struct DestinationButton: View {
    @Environment(ViewerProfiles.self) private var viewers
    @Environment(LibraryModel.self) private var model
    let destination: Destination
    var rail = false
    #if os(macOS)
    private var textVisible: Bool { !rail }
    #else
    private let textVisible = true
    #endif

    var body: some View {
        let section = destination.section(model)
        let selected = section == model.tab && !model.showingAccount || (destination == .you && model.showingAccount)
        Button {
            if let section { model.select(section) } else { model.showingAccount = true }
        } label: {
            VStack(spacing: 4) {
                if destination == .you, let viewer = viewers.active {
                    ProfileAvatar(avatar: viewer.avatar, size: rail ? 26 : 22).accessibilityHidden(true)
                } else {
                    Image(systemName: destination.symbol)
                        .accessibilityHidden(true)
                        .font(.system(size: rail ? 20 : 18, weight: .medium))
                        .foregroundStyle(selected ? .white : .white.opacity(0.66))
                        .frame(height: 22)
                }
                if textVisible {
                    Text(destination.rawValue)
                        .font(.system(size: rail ? 11 : 10, weight: .medium)).lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }
            .foregroundStyle(selected ? .white : .white.opacity(0.79))
            .frame(maxWidth: .infinity, minHeight: rail ? (textVisible ? 60 : 44) : 51)
            .background(selected ? .white.opacity(0.135) : .clear, in: .rect(cornerRadius: rail ? 20 : 28))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if destination == .you {
                Button("Switch profiles", systemImage: "person.2") { viewers.showPicker() }
            }
        }
        .help(destination == .you ? "Profiles & Account" : destination.rawValue)
        .accessibilityLabel(destination == .you ? "You, account and server" : destination.rawValue)
        .accessibilityIdentifier(section.map { "tab.\($0)" } ?? "account.open")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NavigationRail: View {
    @Environment(LibraryModel.self) private var model
    #if os(macOS)
    private let railWidth: CGFloat = 72
    #else
    private let railWidth: CGFloat = 82
    #endif

    var body: some View {
        VStack(spacing: 8) {
            Button { model.select(.home) } label: {
                Image("RailMark").resizable().scaledToFit().frame(width: 38, height: 38)
            }
            .buttonStyle(.plain).accessibilityLabel("SamStream home").padding(.bottom, 9)
            ForEach(Destination.allCases.dropLast(), id: \.self) { destination in
                DestinationButton(destination: destination, rail: true)
            }
            Button { model.path = [.progress] } label: {
                VStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 19, weight: .medium))
                    #if os(iOS)
                    Text("Activity").font(.system(size: 11, weight: .medium))
                    #endif
                }
                .foregroundStyle(.white.opacity(0.68))
                .frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Activity").help("Continue watching")
            Spacer(minLength: 8)
            DestinationButton(destination: .you, rail: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 14).frame(width: railWidth)
    }
}

private struct CompactTabs: View {
    @Environment(\.foldBand) private var foldBand
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Destination.allCases, id: \.self) { destination in
                DestinationButton(destination: destination)
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .background(.black.opacity(0.32), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.24), radius: 12, y: 3)
        .frame(maxWidth: 448).padding(.horizontal, 12).padding(.bottom, foldBand == nil ? 5 : 10)
    }
}

private struct FoldSpotlight: View {
    @Environment(LibraryModel.self) private var model
    private var item: MediaItem? {
        if case .title(let item) = model.path.last { return item }
        if model.tab == .search { return model.searchResults.first }
        if model.tab == .saved { return model.favorites.first }
        if model.tab == .home { return model.featured }
        return model.catalogs(for: model.tab).compactMap { model.rows[$0]?.items.first }.first
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let item {
                Artwork(item: item, kind: .backdrop, width: 1280)
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                Button { model.play(item) } label: {
                    HStack(spacing: 12) {
                        RoundIcon(symbol: item.playable ? "play.fill" : "info.circle")
                        Text(verbatim: item.name).font(.title.bold()).lineLimit(2)
                    }.padding(20)
                }.buttonStyle(.plain)
            } else { Wordmark(size: 26).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }
}
