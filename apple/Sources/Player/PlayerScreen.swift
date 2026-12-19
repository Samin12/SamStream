// SPDX-License-Identifier: AGPL-3.0-only
import AVKit
import SwiftUI

/// Keep the active video surface mounted through phone, open and tabletop layouts.
@MainActor
struct PlayerScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var lifetime: PlayerLifetime
    @State private var artwork: CGImage?
    @State private var narrowHeader = false
    @State private var visibleNotice: String?
    private let onClose: () -> Void
    private var model: PlaybackController { lifetime.controller }

    init(request: PlaybackRequest, service: any MediaService, settings: ViewerPlayback,
         onAdvance: ((MediaItem) -> Void)? = nil,
         onLateReport: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        let controller = PlaybackController(
            request: request, service: service,
            captionLanguage: settings.captionLanguage, audioLanguage: settings.audioLanguage, autoplay: settings.autoplay
        )
        controller.onAdvance = onAdvance
        controller.onLateReport = onLateReport
        _lifetime = State(initialValue: PlayerLifetime(controller))
        self.onClose = onClose
    }

    var body: some View {
        @Bindable var state = model
        GeometryReader { geometry in
            let layout = PlayerLayout(geometry)
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                switch model.stage {
                case .preparing, .watching:
                    movie(tabletop: layout.controls != nil).placed(in: layout.video)
                    if let controls = layout.controls {
                        VStack(spacing: 0) {
                            header
                            TabletopControls(model: model, compact: controls.height < 330 || controls.width < 320)
                        }
                        .background(PlayerColors.ink)
                        .placed(in: controls)
                    }
                default:
                    if let controls = layout.controls {
                        titleCard.placed(in: layout.video)
                        selection.placed(in: controls)
                    } else {
                        selection.placed(in: layout.video)
                    }
                }
            }
        }
        .tint(PlayerColors.accent)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .disabled(model.closing)
        .onAppear { model.open() }
        .task(id: model.languageNotice) {
            visibleNotice = nil
            guard let notice = model.languageNotice else { return }
            // Allow late track metadata to settle. This also works when resuming mid-video.
            do {
                try await Task.sleep(for: .milliseconds(1100))
                visibleNotice = notice
                try await Task.sleep(for: .seconds(6))
                visibleNotice = nil
            } catch {}
        }
        .task(id: model.request.id) {
            guard !model.request.isPreview else { return }
            let image = await model.versionArtwork()
            if !Task.isCancelled { artwork = image }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.pauseForBackground() }
        }
        .alert("Subtitles unavailable", isPresented: $state.subtitleProblem) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The subtitle file couldn’t be read. Try another track in the captions menu.")
        }
    }

    private var header: some View {
        HStack(spacing: narrowHeader ? 4 : 12) {
            Button { model.close(onClose) } label: {
                if model.closing {
                    ProgressView().controlSize(.small).frame(width: 44, height: 44)
                } else {
                    PlayerIcon(symbol: "xmark")
                }
            }
            .accessibilityLabel("Close player")
            .accessibilityIdentifier("player.close")
            .keyboardShortcut(.cancelAction)
            .disabled(model.closing)
            VStack(alignment: .leading, spacing: 3) {
                if model.request.isPreview {
                    Text("PREVIEW").font(.caption2.weight(.bold)).tracking(1.5).foregroundStyle(.secondary)
                } else if let label = model.request.item.episodeLabel, !label.isEmpty {
                    Text(label).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                }
                Text(verbatim: model.request.item.name).font(.headline).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(-1)
            if model.syncProblem, model.stage == .watching, !narrowHeader {
                Button { model.retrySync() } label: {
                    Image(systemName: "icloud.slash").foregroundStyle(PlayerColors.accent).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Progress couldn’t sync. Retry sync")
                .help("Progress couldn’t sync. Try again now.")
            }
            if model.stage == .watching {
                #if canImport(VLCKit)
                audioMenu
                #endif
                captionMenu
                if !model.request.isPreview { playbackMenu }
            } else if model.stage == .preparing, model.versions.count > 1 {
                Button { model.showVersions() } label: { PlayerIcon(symbol: "rectangle.stack") }
                    .accessibilityLabel("Choose a version")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, narrowHeader ? 6 : 12)
        .padding(.vertical, 4)
        .onGeometryChange(for: Bool.self) { $0.size.width < 340 } action: { narrowHeader = $0 }
    }

    #if canImport(VLCKit)
    @ViewBuilder private var audioMenu: some View {
        if let engine = model.matroska, engine.audioChoices.count > 1 {
            Menu {
                ForEach(engine.audioChoices, id: \.id) { track in
                    Button { engine.selectAudio(track.id) } label: {
                        if engine.selectedAudio == track.id {
                            Label { Text(verbatim: track.title) } icon: { Image(systemName: "checkmark") }
                        } else { Text(verbatim: track.title) }
                    }
                }
            } label: {
                PlayerIcon(symbol: "speaker.wave.2")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Audio tracks")
            .accessibilityValue(engine.audioChoices.first { $0.id == engine.selectedAudio }?.title ?? "Default")
            .accessibilityIdentifier("player.audio")
            .help("Audio tracks")
        }
    }
    #endif

    private var captionMenu: some View {
        Menu {
            Button("Automatic", systemImage: "sparkles") { model.automaticCaptions() }
            Button { model.selectCaption(nil) } label: {
                if model.selectedTrack == nil, !model.loadingTrack {
                    Label("Off for this video", systemImage: "checkmark")
                } else { Text("Off for this video") }
            }
            if !model.choices.isEmpty {
                Section("Subtitles") {
                    ForEach(model.choices) { choice in
                        Button { model.selectCaption(choice) } label: {
                            if model.selectedTrack == choice.id {
                                Label(choice.title, systemImage: "checkmark")
                            } else { Text(verbatim: choice.title) }
                        }
                    }
                }
            }
            if model.captionsUnavailable {
                Text(model.languageNotice ?? "No usable subtitles in this version")
                if !model.request.isPreview {
                    Button("Check again", systemImage: "arrow.clockwise") { model.retry() }
                    if model.versions.count > 1 {
                        Button("Change version", systemImage: "rectangle.stack") { model.showVersions() }
                    }
                }
            }
        } label: {
            if model.loadingTrack {
                ProgressView().controlSize(.small).frame(width: 44, height: 44)
            } else {
                PlayerIcon(symbol: model.captionsUnavailable ? "captions.bubble.slash" :
                           model.selectedTrack == nil ? "captions.bubble" : "captions.bubble.fill")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Subtitles")
        .accessibilityValue(model.choices.first { $0.id == model.selectedTrack }?.title ??
                            (model.captionsUnavailable ? "Unavailable" : "Off"))
        .accessibilityIdentifier("player.captions")
        .help("Subtitles")
    }

    private var playbackMenu: some View {
        Menu {
            if let notice = model.languageNotice { Text(notice) }
            if model.syncProblem && narrowHeader {
                Button("Retry progress sync", systemImage: "icloud.slash") { model.retrySync() }
            }
            if model.upNext != nil {
                Button("Next episode", systemImage: "forward.end.fill") { model.playNext() }
            }
            Button("Start over", systemImage: "backward.end.fill") { model.seek(to: 0) }
            if model.versions.count > 1 {
                Button("Change version", systemImage: "rectangle.stack") { model.showVersions() }
            }
            Button("Refresh versions", systemImage: "arrow.clockwise") { model.loadVersions(refresh: true) }
        } label: {
            PlayerIcon(symbol: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Playback options")
        .accessibilityIdentifier("player.options")
        .help("Playback options")
    }

    @ViewBuilder private func movie(tabletop: Bool) -> some View {
        #if canImport(VLCKit)
        if let engine = model.matroska {
            MatroskaControls(model: model, tabletop: tabletop) {
                MatroskaSurface(engine: engine).accessibilityIdentifier("player.video")
            } header: {
                header
            } status: {
                movieStatus
            }
            .id(model.selected?.id)
        } else {
            avKitMovie(tabletop: tabletop)
        }
        #else
        avKitMovie(tabletop: tabletop)
        #endif
    }

    private func avKitMovie(tabletop: Bool) -> some View {
        VStack(spacing: 0) {
            if !tabletop { header }
            ZStack {
                Color.black
                if let player = model.player {
                    VideoPlayer(player: player) { PlayerCaptions(model: model) }
                        .accessibilityIdentifier("player.video")
                }
                movieStatus
            }
        }
    }

    private var movieStatus: some View {
        ZStack {
            if model.stage == .watching, model.offerNext {
                Button { model.playNext() } label: {
                    Label("Next episode", systemImage: "forward.end.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black).padding(.horizontal, 15).frame(minHeight: 42)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain).accessibilityIdentifier("player.nextEpisode")
                .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if model.stage == .watching, let visibleNotice {
                HStack(spacing: 12) {
                    Text(visibleNotice).font(.callout).multilineTextAlignment(.leading)
                    if model.versions.count > 1 {
                        Button("Versions") { model.showVersions() }
                            .buttonStyle(.plain).font(.callout.bold()).foregroundStyle(PlayerColors.accent)
                            .frame(minHeight: 38).fixedSize()
                    }
                }
                .padding(.horizontal, 15).padding(.vertical, 6)
                .background(.black.opacity(0.84), in: .rect(cornerRadius: 15))
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if model.stalled {
                VStack(spacing: 16) {
                    Text("Still waiting for this video").font(.headline)
                    retryActions
                }
                .padding(24)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 20))
            } else if model.stage == .preparing || model.buffering {
                ProgressView(model.stage == .preparing ? "Opening video…" : "Buffering…")
                    .tint(.white).padding(22)
                    .background(.black.opacity(0.75), in: .rect(cornerRadius: 18))
                    .allowsHitTesting(false)
            }
        }
    }

    private var titleCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "play.rectangle.fill")
                .font(.largeTitle)
                .foregroundStyle(PlayerColors.accent)
            Text(verbatim: model.request.item.name).font(.title.bold()).lineLimit(2)
            Text(verbatim: model.request.item.overview)
                .font(.body).foregroundStyle(.secondary).lineLimit(4)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 480)
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
    }

    private var backdrop: some View {
        PlayerArtwork(image: artwork)
            .overlay {
                LinearGradient(colors: [.black.opacity(0.64), PlayerColors.ink.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
            }
    }

    private var selection: some View {
        Group {
            if model.stage == .loading && !model.choosingManually {
                VStack {
                    header
                    Spacer()
                    ProgressView("Finding the best version…").tint(.white)
                    if model.stalled {
                        Button("Try again") { model.retry() }.buttonStyle(.bordered)
                    }
                    Spacer()
                }
            } else if model.stage == .choosing || model.stage == .loading {
                VersionPicker(model: model, artwork: artwork, onClose: onClose)
            } else {
                VStack(spacing: 0) {
                    header
                    outcome
                }
            }
        }
        .background { backdrop }
    }

    @ViewBuilder private var outcome: some View {
        switch model.stage {
        case .failed(let message):
            ContentUnavailableView {
                Label("Can’t play this video", systemImage: "play.slash")
            } description: {
                Text(verbatim: message)
            } actions: {
                retryActions
            }
        case .finished:
            if let next = model.upNext {
                VStack(spacing: 12) {
                    Spacer(minLength: 0)
                    Text("UP NEXT").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
                    Text(verbatim: [next.episodeLabel, next.name].compactMap { $0 }.joined(separator: "  "))
                        .font(.title2.bold()).multilineTextAlignment(.center).lineLimit(2)
                    Button { model.playNext() } label: {
                        Label(model.nextIn.map { "Play in \($0)s" } ?? "Play next", systemImage: "play.fill")
                            .font(.body.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 22).frame(minHeight: 44)
                            .foregroundStyle(.black).background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("player.nextEpisode")
                    HStack(spacing: 20) {
                        if model.nextIn != nil {
                            Button("Cancel autoplay") { model.cancelCountdown() }
                                .accessibilityIdentifier("player.cancelNext")
                        } else {
                            Button("Replay") { model.retry(fromBeginning: true) }
                        }
                        Button("Done") { model.close(onClose) }
                    }
                    .buttonStyle(.plain).font(.callout).padding(.vertical, 6)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 15).frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView {
                    Label(model.request.isPreview ? "Preview finished" : "Finished", systemImage: "checkmark.circle")
                } description: {
                    Text(verbatim: model.request.item.name)
                } actions: {
                    HStack {
                        Button("Replay", systemImage: "arrow.counterclockwise") { model.retry(fromBeginning: true) }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("player.replay")
                        Button("Done") { model.close(onClose) }.buttonStyle(.bordered)
                    }
                }
            }
        default:
            Spacer()
        }
    }

    private var retryActions: some View {
        VStack(spacing: 12) {
            Button("Try again", systemImage: "arrow.clockwise") { model.retry() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player.retry")
            if !model.request.isPreview {
                if model.versions.count > 1 {
                    Button("Choose another version") { model.showVersions() }
                }
                if model.selected != nil {
                    Button("Refresh versions") { model.loadVersions(refresh: true) }
                    if model.position > 0 {
                        Button("Start from the beginning") { model.retry(fromBeginning: true) }
                    }
                }
            }
        }
    }
}

/// Native full-screen presentation can temporarily cover the inline SwiftUI
/// view. Release the stream when presentation ownership ends, not on every
/// disappearance/reappearance of that view.
@MainActor private final class PlayerLifetime {
    let controller: PlaybackController
    init(_ controller: PlaybackController) { self.controller = controller }
    deinit { Task { @MainActor [controller] in controller.disappeared() } }
}

struct PlayerCaptions: View {
    let model: PlaybackController
    var minimumBottomInset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            if let text = model.caption {
                Text(verbatim: text)
                    .font(.system(size: min(max(16, min(proxy.size.height * 0.069, proxy.size.width * 0.031)), 36), weight: .semibold))
                    .accessibilityIdentifier("player.caption")
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(4).minimumScaleFactor(0.65)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.78), in: .rect(cornerRadius: 5))
                    .frame(maxWidth: proxy.size.width * 0.9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, max(minimumBottomInset, proxy.size.height * 0.1))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PlayerIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.1), in: .circle)
            .contentShape(.circle)
    }
}

private struct PlayerArtwork: View {
    let image: CGImage?
    var body: some View {
        PlayerColors.ink.overlay {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// AIOStreams' version dialog, with a compact header for a phone or one
/// half of a display. The selectable rows never expose protected stream URLs.
private struct VersionPicker: View {
    let model: PlaybackController
    let artwork: CGImage?
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter = ""
    @State private var details = false
    @State private var listHeight: CGFloat?

    private var item: MediaItem { model.request.item }
    private var loading: Bool { model.stage == .loading }
    private var count: Int { model.versions.count }
    private var visible: [MediaVersion] {
        let words = filter.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return model.versions }
        return model.versions.filter { version in
            let text = [version.name, version.displayDetail, version.quality ?? "", version.container ?? ""]
                .joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let compact = size.width < 610 || size.height < 430
            let width = min(max(0, size.width - (compact ? 20 : 64)), min(896, max(625, size.width * 0.64)))
            let available = max(1, compact ? size.height - 16 : size.height * 0.85)
            let headerHeight: CGFloat = (model.resumeChoice == nil ? 122 : 182) + (count >= 8 ? 52 : 0)
            let height = typeSize.isAccessibilitySize ? available :
                min(available, headerHeight + max(110, listHeight ?? CGFloat(count * 90 + 30)))
            ZStack {
                Color.clear.contentShape(.rect)
                    .onTapGesture { model.close(onClose) }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    if typeSize.isAccessibilitySize || height < 290 {
                        ScrollView {
                            pickerHeader(compact: compact)
                            options
                        }
                    } else {
                        pickerHeader(compact: compact)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                        ScrollView {
                            options
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: count > 6 ? .infinity : (listHeight ?? max(100, CGFloat(count * 90 + 30))))
                    }
                }
                .frame(width: width)
                .frame(maxHeight: height)
                .background {
                    ZStack {
                        PlayerArtwork(image: artwork).blur(radius: 30, opaque: true)
                        Rectangle().fill(.ultraThinMaterial)
                        Color.black.opacity(0.40)
                    }
                }
                .clipShape(.rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.11), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.45), radius: 40, y: 14)
                .buttonStyle(.plain)
                .onChange(of: count) { _, _ in filter = ""; listHeight = nil }
            }
        }
    }

    private func pickerHeader(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.name)
                        .font(.system(size: compact ? 18 : 20, weight: .semibold))
                        .lineLimit(2).accessibilityAddTraits(.isHeader)
                    let subtitle = [item.seriesName, item.episodeLabel, item.year.map(String.init)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    if !subtitle.isEmpty {
                        Text(verbatim: subtitle).lineLimit(1)
                            .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer(minLength: 0)
                Button { model.close(onClose) } label: {
                    Image(systemName: "xmark").font(.body.weight(.medium))
                        .frame(width: 38, height: 38).contentShape(.rect)
                }
                .accessibilityLabel("Close player")
                .accessibilityIdentifier("player.close")
                .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Text(loading ? "Finding versions…" : (count == 1 ? "1 version" : "\(count) versions"))
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.overview.isEmpty || !item.genres.isEmpty || !item.cast.isEmpty {
                    Button { details = true } label: {
                        Label("Details", systemImage: "info.circle")
                            .padding(.horizontal, 12).frame(minHeight: 31)
                            .background(.white.opacity(0.10), in: .capsule)
                    }
                    .accessibilityIdentifier("player.details")
                    .popover(isPresented: $details) { detailPopover }
                }
                Button { model.loadVersions(refresh: true) } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.10), in: .circle)
                }
                .disabled(loading)
                .accessibilityLabel("Refresh versions")
                .accessibilityIdentifier("player.refresh")
                .help("Refresh versions")
            }
            .font(.subheadline)
            if let offset = model.resumeChoice, !loading {
                HStack(spacing: 4) {
                    startOption("Resume from " + PlayerClock.label(offset), resume: true)
                    startOption("From the start", resume: false)
                }
                .padding(4).background(.black.opacity(0.43), in: .capsule)
            }
            if count >= 8, !loading {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.68))
                    TextField("Filter versions", text: $filter)
                        .textFieldStyle(.plain).autocorrectionDisabled()
                        .accessibilityIdentifier("player.filter")
                    if !filter.isEmpty {
                        Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Clear version filter")
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 36).background(.black.opacity(0.3), in: .capsule)
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.top, compact ? 10 : 16)
        .padding(.bottom, compact ? 9 : 13)
        .background {
            PlayerArtwork(image: artwork)
                .overlay(.black.opacity(0.54))
                .mask(LinearGradient(colors: [.white, .white.opacity(0.45)], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.48) }
    }

    private func startOption(_ title: String, resume: Bool) -> some View {
        let active = (model.resumeAt > 0) == resume
        return Button { model.setResume(resume) } label: {
            Text(verbatim: title)
                .font(.subheadline.weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.70)
                .foregroundStyle(active ? Color.black : .white.opacity(0.85))
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(active ? Color.white : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .accessibilityIdentifier(resume ? "player.resume" : "player.fromStart")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var options: some View {
        LazyVStack(spacing: 8) {
            if loading {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    if model.stalled {
                        Text("Your server is taking longer than usual.").foregroundStyle(.secondary)
                        Button("Try again") { model.loadVersions(refresh: true) }.buttonStyle(.bordered)
                    }
                }.padding(26)
            } else if visible.isEmpty {
                Text("No versions match.").foregroundStyle(.secondary).padding(24)
            } else {
                if let notice = model.languageChoiceNotice {
                    Label(notice, systemImage: "speaker.badge.exclamationmark")
                        .font(.callout).foregroundStyle(PlayerColors.accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("player.languageNotice")
                }
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, version in
                    Button { model.choose(version) } label: {
                        VersionRow(version: version, selected: model.selected?.id == version.id)
                    }
                    .accessibilityIdentifier("player.version.\(index)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 11).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    private var detailPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(verbatim: item.name).font(.title3.bold()).lineLimit(2)
                    Spacer()
                    Button { details = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .accessibilityLabel("Close details")
                }
                if !item.genres.isEmpty {
                    Text(verbatim: item.genres.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                }
                if !item.overview.isEmpty { Text(verbatim: item.overview) }
                if !item.cast.isEmpty {
                    Text(verbatim: item.cast.prefix(6).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(idealWidth: 350, idealHeight: 310)
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

private struct VersionRow: View {
    let version: MediaVersion
    let selected: Bool
    @State private var hovering = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: selected ? "checkmark" : "play.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering || selected ? .black : .white)
                .frame(width: 34, height: 34)
                .background(hovering || selected ? .white : .white.opacity(0.1), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: version.name).font(.body.weight(.medium)).lineLimit(3)
                    Spacer(minLength: 0)
                    if let quality = version.quality, !version.name.localizedStandardContains(quality) {
                        Text(verbatim: quality).font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: true, vertical: false)
                    }
                }
                if !version.displayDetail.isEmpty {
                    Label { Text(verbatim: version.displayDetail).lineLimit(4) } icon: { Image(systemName: "film") }
                        .font(.subheadline).foregroundStyle(.white.opacity(0.72))
                }
                if version.preferred {
                    Label("Last played", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.medium)).foregroundStyle(PlayerColors.accent)
                } else if version.recommended {
                    Label("Recommended", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.white.opacity(0.72))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .background(.white.opacity(hovering || selected ? 0.09 : 0.045), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.06)))
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }
}

private struct TabletopControls: View {
    let model: PlaybackController
    let compact: Bool
    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: compact ? 6 : 16) {
            Spacer(minLength: 0)
            if !compact, let selected = model.selected {
                Text(verbatim: selected.name)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            HStack(spacing: compact ? 14 : 26) {
                Button { model.seek(to: model.position - 15) } label: {
                    Image(systemName: "gobackward.15").frame(width: 44, height: 44)
                }
                .disabled(model.duration == 0)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .accessibilityLabel("Back 15 seconds")
                Button { model.toggle() } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .foregroundStyle(.black)
                        .frame(width: compact ? 56 : 68, height: compact ? 56 : 68)
                        .background(.white, in: .circle)
                }
                .accessibilityLabel(model.playing ? "Pause" : "Play")
                .accessibilityIdentifier("player.tabletop.toggle")
                .keyboardShortcut(.space, modifiers: [])
                Button { model.seek(to: model.position + 15) } label: {
                    Image(systemName: "goforward.15").frame(width: 44, height: 44)
                }
                .disabled(model.duration == 0)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .accessibilityLabel("Forward 15 seconds")
            }
            .buttonStyle(.plain)
            .font(.title2.bold())
            if model.duration > 0 {
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { min(model.duration, max(0, scrubbing ?? model.position)) },
                                          set: { time in
                                              if scrubbing == nil { model.seek(to: time) }
                                              else { scrubbing = time }
                                          }), in: 0...model.duration) { editing in
                        if editing { scrubbing = model.position }
                        else if let time = scrubbing { model.seek(to: time); scrubbing = nil }
                    }
                    .accessibilityLabel("Playback position")
                    .accessibilityIdentifier("player.tabletop.position")
                    HStack {
                        Text(PlayerClock.label(scrubbing ?? model.position))
                        Spacer()
                        Text(PlayerClock.label(model.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .disabled(model.stage != .watching)
        .frame(maxWidth: 530)
        .padding(.horizontal, compact ? 12 : 26)
        .padding(.vertical, compact ? 4 : 12)
    }

}

enum PlayerClock {
    static func label(_ seconds: Double) -> String {
        let t = Int(min(9_999_999, max(0, seconds.isFinite ? seconds.rounded() : 0)))
        return t >= 3_600
            ? String(format: "%d:%02d:%02d", t / 3_600, t / 60 % 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}

private enum PlayerColors {
    static let ink = Color(white: 7 / 255)
    static let accent = Color(red: 159 / 255, green: 146 / 255, blue: 1)
}

private struct PlayerLayout {
    let video: CGRect
    let controls: CGRect?

    init(_ geometry: GeometryProxy) {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        #if os(iOS) && compiler(>=6.4)
        if #available(iOS 27.1, *),
           let division = geometry.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
               .first(where: { $0.isActive && $0.frame.intersects(bounds) })?.frame {
            let across = division.width > division.height
            let first = CGRect(x: 0, y: 0, width: across ? bounds.width : division.minX,
                               height: across ? division.minY : bounds.height)
            let second = CGRect(x: across ? 0 : division.maxX, y: across ? division.maxY : 0,
                                width: across ? bounds.width : bounds.width - division.maxX,
                                height: across ? bounds.height - division.maxY : bounds.height)
            if min(first.width, second.width) >= 245, min(first.height, second.height) >= 225 {
                video = first
                controls = second
                return
            }
        }
        #endif
        video = bounds
        controls = nil
    }
}

private extension View {
    func placed(in rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
    }
}
