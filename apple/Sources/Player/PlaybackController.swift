// SPDX-License-Identifier: AGPL-3.0-only
import AVFoundation
import Foundation
import ImageIO
import Observation

/// Owns the player for one presentation. Geometry and hinge changes only lay out
/// its views again. A new AVPlayer is needed only when a source is (re)opened.
@MainActor @Observable
final class PlaybackController {
    enum Stage: Equatable {
        case loading, choosing, preparing, watching, finished, failed(String)
    }

    private(set) var request: PlaybackRequest
    private let service: any MediaService
    private let initiallyMuted: Bool
    private(set) var stage: Stage = .loading
    private(set) var versions: [MediaVersion] = []
    private(set) var selected: MediaVersion?
    private(set) var player: AVPlayer?
    #if canImport(VLCKit)
    private(set) var matroska: MatroskaEngine?
    #endif
    private var choseCaptions = false
    private var choseAudio = false
    private var nativeAudioLanguage: String?
    @ObservationIgnored private var audible: AVMediaSelectionGroup?
    @ObservationIgnored private var trackRefresh: Task<Void, Never>?
    @ObservationIgnored private var sourceGeneration = 0
    private(set) var playing = false
    private(set) var buffering = false
    private(set) var stalled = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var tracks: [SubtitleTrack] = []
    private(set) var selectedTrack: String?
    private(set) var caption: String?
    private(set) var loadingTrack = false
    private(set) var syncProblem = false
    private(set) var closing = false
    var subtitleProblem = false
    private(set) var choices: [CaptionChoice] = []
    private(set) var captionsUnavailable = false
    private(set) var upNext: MediaItem?
    private(set) var nextIn: Int?
    private(set) var choosingManually = false
    private(set) var languageChoiceNotice: String?
    private let captionLanguage: String
    private let audioLanguage: String
    private let autoplay: Bool
    private let countdownSeconds: Int
    @ObservationIgnored private var fallbackVersions: [MediaVersion] = []
    @ObservationIgnored private var failedVersions = 0
    @ObservationIgnored private var episodeLookup: Task<Void, Never>?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var autoplayCancelled = false
    @ObservationIgnored var onAdvance: ((MediaItem) -> Void)?

    @ObservationIgnored private var stream: ResolvedStream?
    @ObservationIgnored private var timeline: SubtitleTimeline?
    @ObservationIgnored private var embedded: AVMediaSelectionGroup?
    private(set) var resumeAt: Double
    private var hasPlayed = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var openingPosition: Double?
    @ObservationIgnored private var paused = true
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var subtitles: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var waitIndicator: Task<Void, Never>?
    @ObservationIgnored var onLateReport: (() -> Void)?
    @ObservationIgnored private var lastReport: Task<Void, Never>?
    @ObservationIgnored private var reportID = 0
    @ObservationIgnored private var previousWasSeek = false
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var clock: Any?

    init(request: PlaybackRequest, service: any MediaService, initiallyMuted: Bool = false,
         captionLanguage: String = "en", audioLanguage: String = "en",
         autoplay: Bool = true, countdownSeconds: Int = 5) {
        self.request = request
        self.service = service
        self.initiallyMuted = initiallyMuted
        self.captionLanguage = PlaybackLanguage.code(captionLanguage) ?? "en"
        self.audioLanguage = PlaybackLanguage.code(audioLanguage) ?? "en"
        self.autoplay = autoplay
        self.countdownSeconds = max(1, countdownSeconds)
        let item = request.item
        resumeAt = request.isPreview || request.startOver || item.played || !item.position.isFinite
            ? 0 : max(0, item.position)
    }

    var selectedAudioLanguage: String? {
        #if canImport(VLCKit)
        if let matroska { return matroska.selectedAudioLanguage }
        #endif
        return nativeAudioLanguage
    }

    /// An untagged stream isn't evidence that a language is missing. Respect
    /// deliberate changes made in either the native player or our track menus.
    var languageNotice: String? {
        guard stage == .watching, !request.isPreview else { return nil }
        var manualAudio = choseAudio
        #if canImport(VLCKit)
        if let matroska { manualAudio = matroska.choseAudio }
        #endif
        let resolved = stream?.audioLanguages ?? []
        let hints = resolved.isEmpty ? selected?.audioLanguages ?? [] : resolved
        let mismatch = selectedAudioLanguage.map { $0 != audioLanguage } ?? !allowsAutomaticAudio(hints)
        let audio = !manualAudio && mismatch
        let captions = !choseCaptions && !loadingTrack && captionsUnavailable
        let audioName = Locale.current.localizedString(forLanguageCode: audioLanguage) ?? audioLanguage
        let captionName = Locale.current.localizedString(forLanguageCode: captionLanguage) ?? captionLanguage
        if audio && captions && audioLanguage == captionLanguage {
            return "No \(audioName) audio or subtitles in this version."
        }
        if audio { return "No \(audioName) audio in this version." }
        if captions { return "No \(captionName) subtitles in this version." }
        if !choseCaptions, choices.first(where: { $0.id == selectedTrack })?.forced == true {
            return "Only partial \(captionName) subtitles are available."
        }
        return nil
    }

    /// The initial picker can offer both starts. A version switched during
    /// playback always uses the current playhead, even after a list refresh.
    var resumeChoice: Double? {
        let item = request.item
        guard !hasPlayed, !request.isPreview, !item.played,
              item.position.isFinite, item.position > 0,
              item.duration <= 0 || item.position < item.duration else { return nil }
        return item.position
    }

    func setResume(_ resume: Bool) {
        guard stage == .choosing, let seconds = resumeChoice else { return }
        resumeAt = resume ? seconds : 0
    }

    /// Use the signed-in service to fetch a single in-memory image for the
    /// picker. Neither credentials nor artwork URLs enter the view hierarchy.
    func versionArtwork() async -> CGImage? {
        let item = request.item
        let candidates: [ArtKind] = item.kind == .episode ? [.thumbnail, .backdrop, .poster] : [.backdrop, .poster]
        for kind in candidates {
            guard !Task.isCancelled else { return nil }
            guard let bytes = try? await service.artwork(for: item, kind: kind, width: 1_280),
                  !bytes.isEmpty, bytes.count <= 16 * 1_024 * 1_024 else { continue }
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1_280,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            if let image { return image }
        }
        return nil
    }

    func open() {
        guard !opened else { return }
        opened = true
        if let url = request.previewURL {
            prepare(ResolvedStream(url: url, sourceID: "", playSessionID: ""))
        } else {
            loadVersions(automatic: !request.chooseVersion)
        }
    }

    func loadVersions(refresh: Bool = false, automatic: Bool = false) {
        tearDown()
        choosingManually = !automatic
        languageChoiceNotice = nil
        failedVersions = 0
        fallbackVersions = []
        selected = nil
        stage = .loading
        indicateWait()
        let id = request.item.id
        loading = Task { [weak self, service] in
            do {
                let choices = try await service.versions(itemID: id, refresh: refresh)
                guard let self, !Task.isCancelled else { return }
                self.clearWait()
                self.versions = PlaybackLanguage.ordered(choices, audio: self.audioLanguage, subtitles: self.captionLanguage)
                guard !self.versions.isEmpty else { throw ServiceError.noStream }
                // Unlabelled tracks are common and remain playable on one tap.
                // Never open a known mismatch until the viewer explicitly asks.
                let eligible = self.versions.filter { self.allowsAutomaticAudio($0.audioLanguages) }
                guard automatic, let first = eligible.first else { self.showVersions(); return }
                self.fallbackVersions = Array(eligible.dropFirst())
                self.openVersion(first)
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        }
    }

    private func allowsAutomaticAudio(_ languages: [String]) -> Bool {
        PlaybackLanguage.confidence(languages, for: audioLanguage) > 0
    }

    func showVersions() {
        tearDown()
        choosingManually = true
        fallbackVersions = []
        languageChoiceNotice = nil
        if !versions.isEmpty && !versions.contains(where: { allowsAutomaticAudio($0.audioLanguages) }) {
            let name = Locale.current.localizedString(forLanguageCode: audioLanguage) ?? audioLanguage
            languageChoiceNotice = "No \(name) audio is listed. Choose a version to play anyway or refresh."
        }
        stage = .choosing
    }

    func choose(_ version: MediaVersion) {
        choosingManually = true
        languageChoiceNotice = nil
        fallbackVersions = []
        openVersion(version)
    }

    private func openVersion(_ version: MediaVersion) {
        tearDown()
        selected = version
        stage = .preparing
        indicateWait()
        let id = request.item.id
        loading = Task { [weak self, service] in
            do {
                let source = try await service.resolve(itemID: id, versionID: version.id)
                guard let self, !Task.isCancelled else { return }
                // A fresh probe can contradict the listing. Update our hints
                // and skip the mismatch before handing any bytes to a player.
                if let index = self.versions.firstIndex(where: { $0.id == version.id }) {
                    if !source.audioLanguages.isEmpty { self.versions[index].audioLanguages = source.audioLanguages }
                    if !source.subtitleLanguages.isEmpty { self.versions[index].subtitleLanguages = source.subtitleLanguages }
                    self.selected = self.versions[index]
                }
                if !self.choosingManually && !self.allowsAutomaticAudio(source.audioLanguages) {
                    if self.fallbackVersions.isEmpty {
                        self.selected = nil
                        self.showVersions()
                    } else {
                        self.openVersion(self.fallbackVersions.removeFirst())
                    }
                    return
                }
                self.prepare(source)
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        }
    }

    func retry(fromBeginning: Bool = false) {
        tearDown()
        if fromBeginning { resumeAt = 0 }
        if let url = request.previewURL {
            prepare(ResolvedStream(url: url, sourceID: "", playSessionID: ""))
        } else if let selected {
            openVersion(selected)
        } else {
            loadVersions(refresh: true, automatic: !choosingManually)
        }
    }

    private func prepare(_ source: ResolvedStream) {
        let url = source.url
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        let localSample = url.isFileURL && url.lastPathComponent.hasPrefix("demo-")
            && ["mp4", "mkv"].contains(url.pathExtension) &&
            url.standardizedFileURL.path.hasPrefix(bundle.bundleURL.path + "/")
        let remote = url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
        guard localSample || remote else { fail(ServiceError.unsafeURL); return }
        #if os(iOS)
        PlayerAudioSession.setActive(true)
        #endif
        stage = .preparing
        stream = source
        tracks = source.subtitles
        // Demo previews are the same edit as the captions bundled with the short.
        if localSample && request.isPreview {
            let stem = String(url.deletingPathExtension().lastPathComponent.dropFirst(5))
            if let clip = stem.split(separator: "-").first.map(String.init),
               let vtt = DemoCatalog.file(clip, "vtt") {
                tracks = [SubtitleTrack(id: clip, name: "English · Descriptive", url: vtt, format: "vtt", language: "en")]
            }
        }
        duration = [source.duration, request.isPreview ? 0 : request.item.duration]
            .first(where: { $0.isFinite && $0 > 0 }) ?? 0
        position = resumeAt
        #if canImport(VLCKit)
        let ext = url.pathExtension.lowercased()
        // AIOStreams sometimes labels an HLS manifest "mkv". Honor the
        // resolved URL when it unambiguously names a native format.
        if ext == "mkv" || (selected?.container?.lowercased() == "mkv" &&
                            !["mp4", "mov", "m4v", "m3u8"].contains(ext)) {
            startMatroska(source)
            return
        }
        #endif
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        let criteria = AVPlayerMediaSelectionCriteria(preferredLanguages: [audioLanguage], preferredMediaCharacteristics: nil)
        player.setMediaSelectionCriteria(criteria, forMediaCharacteristic: .audible)
        player.isMuted = initiallyMuted
        self.player = player
        observe(item: item, player: player)
        indicateWait()
    }

    #if canImport(VLCKit)
    private func startMatroska(_ source: ResolvedStream) {
        guard let engine = MatroskaEngine(url: source.url, start: resumeAt, duration: duration,
                                          muted: initiallyMuted, audioLanguage: audioLanguage) else {
            fail(ServiceError.unsupported)
            return
        }
        matroska = engine
        engine.event = { [weak self, weak engine] event in
            guard let self, let engine, self.matroska === engine else { return }
            switch event {
            case .tracks:
                if self.choseCaptions {
                    self.choices = CaptionChoice.ordered(engine.captions + self.tracks.map(CaptionChoice.init),
                                                         language: self.captionLanguage)
                } else {
                    self.automaticCaptions()
                }
            case .started:
                if self.choices.isEmpty && !self.loadingTrack && !self.choseCaptions {
                    self.automaticCaptions()
                }
                self.transportChanged(playing: true)
            case .paused: self.transportChanged(playing: false)
            case .resumed: self.transportChanged(playing: true)
            case .tick: self.updateTime()
            case .buffering: self.indicateWait()
            case .recovered: self.clearWait()
            case .ended:
                self.tearDown(finished: true)
                self.stage = .finished
                self.beginCountdown()
            case .resumeFailed:
                self.tearDown()
                self.stage = .failed("This version couldn’t resume. Try again or start from the beginning.")
            case .failed: self.fail(nil)
            }
        }
        indicateWait()
    }
    #endif

    private func nativeFailure(_ error: Error?) {
        #if canImport(VLCKit)
        // Missing extensions and inaccurate container hints are common. Retry
        // the same resolved source once before moving to another version.
        if !started, let source = stream, player != nil, !request.isPreview,
           source.url.scheme == "https", (error as NSError?)?.domain == AVFoundationErrorDomain {
            let knownDuration = duration
            tearDown()
            #if os(iOS)
            PlayerAudioSession.setActive(true)
            #endif
            stage = .preparing
            stream = source
            tracks = source.subtitles
            duration = knownDuration
            startMatroska(source)
            return
        }
        #endif
        fail(error)
    }

    private func observe(item: AVPlayerItem, player: AVPlayer) {
        observers = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player?.currentItem === item else { return }
                    switch item.status {
                    case .readyToPlay: self.begin(item: item)
                    case .failed: self.nativeFailure(item.error)
                    default: break
                    }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                Task { @MainActor in
                    guard let self, self.player === player else { return }
                    self.changedPlayback(player)
                }
            },
            player.observe(\.status, options: [.new]) { [weak self] player, _ in
                Task { @MainActor in
                    guard let self, self.player === player, player.status == .failed else { return }
                    self.nativeFailure(player.error)
                }
            }
        ]
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        clock = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.player === player, self.started else { return }
                self.updateTime()
            }
        }
        let names: [Notification.Name] = [
            AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification,
            AVPlayerItem.timeJumpedNotification, AVPlayerItem.mediaSelectionDidChangeNotification
        ]
        notifications = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, self.player?.currentItem === item else { return }
                    switch name {
                    case AVPlayerItem.didPlayToEndTimeNotification:
                        self.tearDown(finished: true)
                        self.stage = .finished
                        self.beginCountdown()
                    case AVPlayerItem.failedToPlayToEndTimeNotification:
                        self.nativeFailure(item.error)
                    case AVPlayerItem.timeJumpedNotification:
                        guard self.started else { return }
                        self.updateTime()
                        // AVFoundation can deliver the initial jump to time zero
                        // after reporting playback has already started.
                        if self.openingPosition == nil { self.report(.progress, reason: .seek) }
                    case AVPlayerItem.mediaSelectionDidChangeNotification:
                        self.readAudioSelection(item)
                        guard let group = self.embedded else { return }
                        let native = item.currentMediaSelection.selectedMediaOption(in: group)
                        self.nativeCaptionSelectionChanged(index: native.flatMap { group.options.firstIndex(of: $0) },
                                                           generated: native?.hasMediaCharacteristic(Self.generated) == true)
                    default: break
                    }
                }
            }
        }
        // A master HLS playlist can gain additional renditions after the
        // player is ready. Recheck missing tracks without undoing a choice.
        notifications.append(NotificationCenter.default.addObserver(
            forName: .AVAssetMediaSelectionGroupsDidChange, object: item.asset, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player?.currentItem === item, self.started else { return }
                self.trackRefresh?.cancel()
                self.trackRefresh = Task { [weak self] in
                    await self?.selectNativeAudio(item)
                    guard let self, !Task.isCancelled, self.player?.currentItem === item,
                          !self.choseCaptions, !self.loadingTrack else { return }
                    let active = self.choices.first { $0.id == self.selectedTrack }
                    if active == nil || active?.generated == true || active?.forced == true {
                        self.automaticCaptions()
                    }
                }
            }
        })
    }

    private static let generated = AVMediaCharacteristic(rawValue: "public.machine-generated")

    func nativeCaptionSelectionChanged(index: Int?, generated: Bool) {
        guard !loadingTrack else { return }
        // AVKit can report its automatic transcription while a request to
        // deselect it is still in flight. The following nil notification
        // must not leave the viewer without the working sidecar. Picking
        // Transcribed explicitly in our caption menu clears the timeline.
        if generated && timeline != nil { return }
        if let index {
            if started && !generated && selectedTrack != "av:\(index)" { choseCaptions = true }
            clearSidecar()
            selectedTrack = "av:\(index)"
            captionsUnavailable = false
        } else if selectedTrack?.hasPrefix("av:") == true {
            if started { choseCaptions = true }
            selectedTrack = nil
        }
    }

    private func readAudioSelection(_ item: AVPlayerItem) {
        guard let audible, let current = item.currentMediaSelection.selectedMediaOption(in: audible) else { return }
        let language = PlaybackLanguage.code(current.extendedLanguageTag ?? current.locale?.identifier,
                                             title: current.displayName)
        if started, nativeAudioLanguage == audioLanguage, language != audioLanguage { choseAudio = true }
        nativeAudioLanguage = language
    }

    private func selectNativeAudio(_ item: AVPlayerItem) async {
        let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        guard !Task.isCancelled, player?.currentItem === item, !choseAudio, let group else { return }
        audible = group
        let options = group.options.filter(\.isPlayable)
        let tracks = options.enumerated().map { index, option in
            AudioTrack(id: String(index), title: option.displayName,
                       language: option.extendedLanguageTag ?? option.locale?.identifier,
                       descriptive: option.hasMediaCharacteristic(.describesVideoForAccessibility)
                        || option.hasMediaCharacteristic(.isAuxiliaryContent))
        }
        if let best = PlaybackLanguage.audioIndex(in: tracks, language: audioLanguage) {
            // This explicit selection takes precedence over system language and
            // the file's default, even when both point at the first rendition.
            item.select(options[best], in: group)
        }
        readAudioSelection(item)
    }

    private func begin(item: AVPlayerItem) {
        guard seeking == nil, let player else { return }
        measureDuration()
        let target = resumeAt
        let canResume = target > 0 && (duration == 0 || target < duration)
        seeking = Task { [weak self, weak player] in
            guard let player else { return }
            // An audio change can also choose an associated forced-only track.
            // Select the dialogue first, then explicitly choose full subtitles.
            await self?.selectNativeAudio(item)
            guard !Task.isCancelled, self?.player === player, player.currentItem === item else { return }
            self?.automaticCaptions()
            if canResume {
                let time = CMTime(seconds: target, preferredTimescale: 600)
                let success = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, self?.player === player else { return }
                guard success else {
                    self?.tearDown()
                    self?.stage = .failed("This version couldn’t resume. Try again or start from the beginning.")
                    return
                }
            }
            // Start caption discovery alongside AVKit preparation. Allow a short
            // head start for the first cue, without blocking video on a slow addon.
            for _ in 0..<24 {
                guard self?.loadingTrack == true, !Task.isCancelled else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, self?.player === player, player.currentItem === item else { return }
            player.play()
        }
    }

    private func changedPlayback(_ player: AVPlayer) {
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            indicateWait()
            return
        }
        transportChanged(playing: player.timeControlStatus == .playing)
    }

    private func transportChanged(playing: Bool) {
        self.playing = playing
        guard playing || started else { return }
        clearWait()
        updateTime()
        if !started {
            started = true
            hasPlayed = true
            fallbackVersions = []
            findNextEpisode()
            openingPosition = position
            paused = false
            stage = .watching
            report(.started)
            if !request.isPreview {
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(10)) } catch { return }
                        guard let self, self.started else { return }
                        self.updateTime()
                        if self.lastReport == nil { self.report(.progress) }
                    }
                }
            }
        } else if paused == playing {
            paused = !playing
            report(.progress, reason: paused ? .pause : .resume)
        }
    }

    private func indicateWait() {
        guard waitIndicator == nil else { return }
        waitIndicator = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(850))
                self?.buffering = true
                try await Task.sleep(for: .seconds(24))
                self?.stalled = true
            } catch {}
        }
    }

    private func clearWait() {
        waitIndicator?.cancel()
        waitIndicator = nil
        buffering = false
        stalled = false
    }

    private func measureDuration() {
        if let actual = player?.currentItem?.duration.seconds, actual.isFinite && actual > 0 {
            duration = actual
        }
    }

    private func updateTime() {
        measureDuration()
        var currentTime = player?.currentTime().seconds
        #if canImport(VLCKit)
        if let matroska {
            if matroska.length > 0 { duration = matroska.length }
            currentTime = matroska.time
        }
        #endif
        guard let time = currentTime, time.isFinite && time >= 0 else { return }
        position = time
        if let openingPosition, abs(time - openingPosition) > 0.25 { self.openingPosition = nil }
        caption = timeline?.text(at: time)
    }

    func toggle() {
        #if canImport(VLCKit)
        if let matroska { matroska.toggle(); return }
        #endif
        guard let player else { return }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    }

    func seek(to time: Double) {
        guard duration > 0, time.isFinite else { return }
        #if canImport(VLCKit)
        if let matroska {
            matroska.seek(to: min(duration, max(0, time)))
            updateTime()
            report(.progress, reason: .seek)
            return
        }
        #endif
        player?.seek(to: CMTime(seconds: min(duration, max(0, time)), preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func pauseForBackground() {
        cancelCountdown()
        #if canImport(VLCKit)
        matroska?.pause()
        #endif
        if player?.isExternalPlaybackActive == false { player?.pause() }
    }

    /// Start every new title and version with a complete caption track, even
    /// if the server has no default or the OS has closed captions switched off.
    func automaticCaptions() {
        let item = player?.currentItem
        guard stream != nil else { return }
        let generation = sourceGeneration
        choseCaptions = false
        clearSidecar()
        captionsUnavailable = false
        subtitleProblem = false
        loadingTrack = true
        subtitles = Task { [weak self] in
            let group = try? await item?.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, !Task.isCancelled, self.sourceGeneration == generation else { return }
            self.embedded = group
            var native: [CaptionChoice] = (group?.options ?? []).enumerated().compactMap { index, option in
                guard option.isPlayable else { return nil }
                let generated = option.hasMediaCharacteristic(Self.generated)
                return CaptionChoice(index: index, title: option.displayName,
                                     language: option.extendedLanguageTag ?? option.locale?.identifier,
                                     forced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                                     suggested: option == group?.defaultOption, generated: generated)
            }
            #if canImport(VLCKit)
            if let engine = self.matroska { native = engine.captions }
            #endif
            self.choices = CaptionChoice.ordered(native + self.tracks.map(CaptionChoice.init),
                                                  language: self.captionLanguage)
            // Try independent alternatives if a subtitle provider is unavailable.
            // Keep all native options and the full menu for manual selection.
            var attempts = 0
            for choice in self.choices where choice.automatic(for: self.captionLanguage) {
                guard !Task.isCancelled, self.sourceGeneration == generation else { return }
                if case .server = choice.source {
                    guard attempts < 4 else { continue }
                    attempts += 1
                }
                if await self.apply(choice, to: item) { return }
            }
            guard !Task.isCancelled, self.sourceGeneration == generation else { return }
            if let group { item?.select(nil, in: group) }
            #if canImport(VLCKit)
            self.matroska?.selectSubtitle(nil)
            #endif
            self.loadingTrack = false
            self.captionsUnavailable = true
        }
    }

    func selectTrack(_ track: SubtitleTrack?) { selectCaption(track.map(CaptionChoice.init)) }

    func selectCaption(_ choice: CaptionChoice?) {
        guard stream != nil else { return }
        let generation = sourceGeneration
        let item = player?.currentItem
        choseCaptions = true
        subtitles?.cancel()
        loadingTrack = false
        subtitleProblem = false
        captionsUnavailable = false
        guard let choice else {
            clearSidecar()
            if let embedded { item?.select(nil, in: embedded) }
            #if canImport(VLCKit)
            matroska?.selectSubtitle(nil)
            #endif
            report(.progress, reason: .subtitle)
            return
        }
        // Leave the working track in place until its replacement is usable.
        loadingTrack = true
        subtitles = Task { [weak self] in
            guard let self else { return }
            let applied = await self.apply(choice, to: item)
            guard !Task.isCancelled, self.sourceGeneration == generation else { return }
            self.loadingTrack = false
            if !applied {
                self.subtitleProblem = true
                self.captionsUnavailable = self.selectedTrack == nil
            }
        }
    }

    private func apply(_ choice: CaptionChoice, to item: AVPlayerItem?) async -> Bool {
        let generation = sourceGeneration
        switch choice.source {
        case .native(let index):
            if let group = embedded, let item, group.options.indices.contains(index) {
                item.select(group.options[index], in: group)
            } else {
                #if canImport(VLCKit)
                guard matroska?.selectSubtitle(index) == true else { return false }
                #else
                return false
                #endif
            }
            timeline = nil
            caption = nil
        case .server(let track):
            do {
                let data = try await service.subtitle(track)
                try Task.checkCancellation()
                let parsed = await Task.detached(priority: .userInitiated) { SubtitleTimeline(data: data) }.value
                guard let parsed, !Task.isCancelled, sourceGeneration == generation else { return false }
                if let embedded { item?.select(nil, in: embedded) }
                #if canImport(VLCKit)
                matroska?.selectSubtitle(nil)
                #endif
                timeline = parsed
                updateTime()
            } catch { return false }
        }
        selectedTrack = choice.id
        loadingTrack = false
        captionsUnavailable = false
        report(.progress, reason: .subtitle)
        return true
    }

    var offerNext: Bool {
        guard upNext != nil, !request.isPreview, stage == .watching, duration > 0 else { return false }
        return duration - position <= min(30, duration * 0.24)
    }

    private func findNextEpisode() {
        let current = request.item
        guard !request.isPreview, current.kind == .episode, upNext == nil else { return }
        let id = request.id
        episodeLookup?.cancel()
        episodeLookup = Task { [weak self, service] in
            let next = try? await NextEpisode.after(current, service: service)
            guard let self, !Task.isCancelled, self.request.id == id, !self.closing else { return }
            self.upNext = next
            if self.stage == .finished { self.beginCountdown() }
        }
    }

    private func beginCountdown() {
        guard stage == .finished, upNext != nil, autoplay, !autoplayCancelled,
              countdown == nil, !closing else { return }
        nextIn = countdownSeconds
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let seconds = self.nextIn, self.stage == .finished else { return }
                if seconds <= 1 { self.playNext(); return }
                self.nextIn = seconds - 1
            }
        }
    }

    func cancelCountdown() {
        autoplayCancelled = true
        countdown?.cancel()
        countdown = nil
        nextIn = nil
    }

    func playNext() {
        guard let next = upNext, next.playable, !closing else { return }
        tearDown()
        upNext = nil
        request = PlaybackRequest(item: next)
        onAdvance?(next)
        selected = nil
        versions = []
        hasPlayed = false
        resumeAt = !next.played && next.position.isFinite ? max(0, next.position) : 0
        position = resumeAt
        duration = next.duration
        autoplayCancelled = false
        loadVersions(automatic: true)
    }

    private func clearSidecar() {
        subtitles?.cancel()
        subtitles = nil
        selectedTrack = nil
        loadingTrack = false
        timeline = nil
        caption = nil
    }

    /// Serialize starts, changes and the final stop even if a network request
    /// is still in flight when a version is changed or the sheet closes.
    private func report(_ event: PlaybackUpdate.Event, reason: PlaybackUpdate.Reason = .time, finished: Bool = false) {
        guard started, !request.isPreview, let stream else { return }
        let update = PlaybackUpdate(
            event: event, itemID: request.item.id, sourceID: stream.sourceID, playSessionID: stream.playSessionID,
            position: finished && duration > 0 ? duration : position, duration: duration,
            paused: paused, playMethod: stream.playMethod, finished: finished, reason: reason
        )
        reportID += 1
        let sequence = reportID
        let previous = lastReport
        let item = request.item
        let version = event == .started ? selected : nil
        // Dragging a native scrubber can produce many jumps in a single
        // second. Only the latest queued jump matters to another device.
        if reason == .seek && previousWasSeek { previous?.cancel() }
        previousWasSeek = reason == .seek
        lastReport = Task { [weak self, service] in
            await previous?.value
            guard !Task.isCancelled else { return }
            if let version { await service.rememberVersion(item: item, version: version) }
            do {
                try await service.report(update)
                self?.syncProblem = false
            } catch {
                if !Task.isCancelled { self?.syncProblem = true }
            }
            if self?.reportID == sequence { self?.lastReport = nil }
        }
    }

    func retrySync() {
        guard started else { return }
        updateTime()
        report(.progress)
    }

    private func fail(_ error: Error?) {
        // Keep the original three-attempt limit on network/decoder failures.
        // A corrected language hint does not count as a broken player.
        failedVersions += 1
        if failedVersions < 3, !started, !closing, !fallbackVersions.isEmpty, !request.isPreview {
            let next = fallbackVersions.removeFirst()
            openVersion(next)
            return
        }
        fallbackVersions = []
        tearDown()
        let message: String
        if let known = error as? ServiceError {
            message = known.localizedDescription
        } else if let error = error as? URLError, error.code != .cannotDecodeContentData {
            message = "The connection was interrupted. Check your network and try again."
        } else {
            message = request.isPreview
                ? "This preview couldn’t play. Check your connection and try again."
                : "This version couldn’t play. Try another version or refresh the list."
        }
        stage = .failed(message)
    }

    private func tearDown(finished: Bool = false) {
        sourceGeneration &+= 1
        if !finished {
            episodeLookup?.cancel()
            episodeLookup = nil
            countdown?.cancel()
            countdown = nil
            nextIn = nil
        }
        loading?.cancel()
        loading = nil
        seeking?.cancel()
        seeking = nil
        trackRefresh?.cancel()
        trackRefresh = nil
        heartbeat?.cancel()
        heartbeat = nil
        clearWait()
        clearSidecar()
        embedded = nil
        audible = nil
        nativeAudioLanguage = nil
        choseAudio = false
        choseCaptions = false
        choices = []
        captionsUnavailable = false
        subtitleProblem = false
        observers.removeAll()
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications.removeAll()
        if let clock { player?.removeTimeObserver(clock) }
        clock = nil
        if started {
            updateTime()
            resumeAt = finished || request.isPreview ? 0 : position
            report(.stopped, finished: finished)
            started = false
        }
        openingPosition = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        #if os(iOS)
        if stream != nil { PlayerAudioSession.setActive(false) }
        #endif
        #if canImport(VLCKit)
        matroska?.stop()
        matroska = nil
        #endif
        player = nil
        playing = false
        paused = true
        stream = nil
        tracks = []
    }

    func close(_ dismiss: @escaping () -> Void) {
        guard !closing else { return }
        closing = true
        tearDown()
        guard lastReport != nil else { dismiss(); return }
        // Give the library a chance to refetch after the stop. A slow server
        // must not trap the viewer in the player.
        Task {
            for _ in 0..<16 {
                guard lastReport != nil else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            let pending = lastReport
            dismiss()
            if let pending {
                await pending.value
                onLateReport?()
            }
        }
    }

    func disappeared() {
        if !closing { tearDown() }
    }
}

#if os(iOS)
/// AVAudioSession changes can block. Enqueue both directions on one FIFO so a
/// late teardown can never deactivate the session for the next version.
private enum PlayerAudioSession {
    private static let queue = DispatchQueue(label: "SamStream.movie-audio", qos: .userInitiated)

    static func setActive(_ active: Bool) {
        queue.async {
            let audio = AVAudioSession.sharedInstance()
            if active {
                try? audio.setCategory(.playback, mode: .moviePlayback)
                try? audio.setActive(true)
            } else {
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}
#endif
