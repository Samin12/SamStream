// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(VLCKit)
import SwiftUI
import Observation
import VLCKit

/// Keep one decoder and drawable for the lifetime of the selected version.
/// The same video view moves between SwiftUI hosts when a Duo folds.
@MainActor @Observable
final class MatroskaEngine {
    enum Event {
        case tracks, tick, started, paused, resumed, buffering, recovered, ended, failed, resumeFailed
    }

    // A dedicated library retains VideoLAN's platform-specific video outputs.
    // Suppress URL-bearing diagnostics and never ask for network credentials.
    private static let library: VLCLibrary = {
        let library = VLCLibrary(options: [
            "--quiet", "--verbose=-1", "--no-play-and-pause", "--no-sub-autodetect-file",
            "--no-metadata-network-access", "--no-interact", "--extraintf=",
            "--no-video-title-show", "--no-osd", "--network-caching=1800"
        ])
        library.loggers = []
        return library
    }()

    @ObservationIgnored private let decoder = VLCMediaPlayer(library: MatroskaEngine.library)
    @ObservationIgnored private let media: VLCMedia
    @ObservationIgnored private let listener = Listener()
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var lastMotion = ContinuousClock.now
    @ObservationIgnored private var seekTarget: Double?
    @ObservationIgnored private var seekStarted = ContinuousClock.now
    @ObservationIgnored private let initialPosition: Double
    @ObservationIgnored private let muted: Bool
    @ObservationIgnored private let audioLanguage: String
    private(set) var choseAudio = false
    @ObservationIgnored private var began = false
    @ObservationIgnored private var attached = false
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var buffering = false
    @ObservationIgnored private var channelIDs = [String]()
    @ObservationIgnored private var cycles = 0
    @ObservationIgnored var event: ((Event) -> Void)?

    #if os(macOS)
    @ObservationIgnored private let canvas = VLCVideoView(frame: .zero)
    #else
    @ObservationIgnored private let canvas = UIView(frame: .zero)
    #endif

    private(set) var audioChoices: [AudioTrack] = []
    private(set) var selectedAudio: String?
    var selectedAudioLanguage: String? { audioChoices.first { $0.id == selectedAudio }?.language }
    private(set) var captions: [CaptionChoice] = []
    private(set) var time: Double
    private(set) var length: Double
    var selectedSubtitleIndex: Int? { decoder.textTracks.firstIndex(where: \.isSelected) }
    var renderedFrames: Int {
        guard decoder.hasVideoOut else { return 0 }
        let stats = media.statistics
        // libVLC only publishes valid statistics after the first output sample.
        // Repeated frames after a pause can outnumber newly decoded pictures.
        guard (1..<1_000_000_000).contains(stats.decodedVideo),
              (1..<1_000_000_000).contains(stats.displayedPictures) else { return 0 }
        return Int(stats.displayedPictures)
    }

    init?(url: URL, start: Double, duration: Double, muted: Bool, audioLanguage: String = "en") {
        let input: VLCMedia?
        if url.isFileURL {
            // Supply only our bundled sample bytes. Foundation owns local file
            // access and seeking, so the decoder never has to open a file path.
            guard let stream = InputStream(url: url) else { return nil }
            input = VLCMedia(stream: stream)
        } else {
            guard url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil else { return nil }
            input = VLCMedia(url: url)
        }
        guard let media = input else { return nil }
        self.media = media
        self.length = duration
        self.initialPosition = start > 0 && (duration <= 0 || start < duration) ? start : 0
        self.time = initialPosition
        // VLC's :start-time rebases BOTH its clock and duration to the
        // remaining segment. Seek on the original timeline instead.
        self.muted = muted
        self.audioLanguage = PlaybackLanguage.code(audioLanguage) ?? "en"
        // Set the preference before opening, then verify against the actual
        // tracks. An MKV can mark another language as its default audio.
        media.addOption(":audio-language=\(self.audioLanguage)")
        #if os(macOS)
        canvas.backColor = .black
        canvas.fillScreen = false
        #else
        canvas.backgroundColor = .black
        canvas.isUserInteractionEnabled = false
        #endif
        decoder.timeChangeUpdateInterval = 0.12
        decoder.audio?.isMuted = true
        decoder.media = media
        listener.owner = self
        decoder.delegate = listener
    }

    #if os(macOS)
    typealias Host = NSView
    #else
    typealias Host = UIView
    #endif

    func attach(to host: Host) {
        guard !ended else { return }
        if canvas.superview !== host {
            canvas.removeFromSuperview()
            canvas.frame = host.bounds
            #if os(macOS)
            canvas.autoresizingMask = [.width, .height]
            #else
            canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #endif
            host.addSubview(canvas)
        }
        guard !attached else { return }
        attached = true
        decoder.drawable = canvas
        lastMotion = .now
        decoder.play()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(145)) } catch { return }
                guard let self, !self.ended else { return }
                self.sample()
            }
        }
    }

    func selectAudio(_ id: String) {
        guard !ended, let track = decoder.audioTracks.first(where: { $0.trackId == id }) else { return }
        choseAudio = true
        track.isSelectedExclusively = true
        selectedAudio = id
    }

    @discardableResult
    func selectSubtitle(_ index: Int?) -> Bool {
        guard !ended else { return false }
        if let index {
            let tracks = decoder.textTracks
            guard tracks.indices.contains(index) else { return false }
            decoder.selectTextTracks([tracks[index]])
        } else {
            decoder.deselectAllTextTracks()
        }
        return true
    }

    func toggle() {
        guard !ended else { return }
        if paused || decoder.state == .paused { decoder.play() } else { decoder.pause() }
    }

    func pause() {
        guard !ended, !paused else { return }
        decoder.pause()
    }

    func seek(to seconds: Double) {
        guard !ended, decoder.isSeekable, seconds.isFinite, seconds >= 0, seconds < 1e9 else { return }
        seekTarget = seconds
        seekStarted = .now
        decoder.time = VLCTime(number: NSNumber(value: Int64((seconds * 1000).rounded())))
        time = seconds
        lastMotion = .now
    }

    private func inspectTracks() {
        let audio = decoder.audioTracks
        let audioChoices = audio.enumerated().map { i, channel in
            AudioTrack(id: channel.trackId, title: Self.title(channel, fallback: "Audio \(i + 1)"),
                       language: channel.language)
        }
        if self.audioChoices != audioChoices { self.audioChoices = audioChoices }
        if !choseAudio, let best = PlaybackLanguage.audioIndex(in: audioChoices, language: audioLanguage),
           !audio[best].isSelected {
            audio[best].isSelectedExclusively = true
        }
        let selected = audio.first(where: \.isSelected)?.trackId
        if selected != selectedAudio { selectedAudio = selected }
        let tracks = decoder.textTracks
        let newIDs = tracks.map(\.trackId)
        let captions = tracks.enumerated().map { i, track in
            let name = Self.title(track, fallback: "Subtitles \(i + 1)")
            return CaptionChoice(index: i, title: name, language: track.language,
                                 forced: PlaybackLanguage.forced(track.trackDescription ?? ""),
                                 suggested: track.isSelected)
        }
        // Labels can arrive after IDs. A selection change by itself must not
        // restart automatic captions or replace a manual choice.
        guard channelIDs != newIDs || !self.captions.elementsEqual(captions, by: {
            $0.title == $1.title && $0.language == $1.language && $0.forced == $1.forced
        }) else { return }
        channelIDs = newIDs
        self.captions = captions
        event?(.tracks)
    }

    private static func title(_ track: VLCMediaPlayer.Track, fallback: String) -> String {
        let value = track.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("://"),
              value.range(of: #"(?i)(api[_-]?key|token|password)\s*[:=]"#, options: .regularExpression) == nil
        else { return fallback }
        return String(value.prefix(100))
    }

    /// A .playing event can precede the first video output or even be
    /// audio-only. Do not tell Jellyfin that viewing began until video arrives.
    private func sample() {
        guard !ended else { return }
        let now = ContinuousClock.now
        let state = decoder.state
        if state == .error { finish(.failed); return }
        if let measured = media.length.value?.doubleValue, measured > 0, measured < 1e12 {
            let seconds = measured / 1000
            if seconds != length { length = seconds }
        }
        cycles += 1
        if !began || cycles % 7 == 0 { inspectTracks() }
        if !began, now - lastMotion > .seconds(45) { finish(.failed); return }
        guard state == .playing || state == .paused else { return }
        guard let ms = decoder.time.value?.doubleValue, ms >= 0, ms < 1e12 else { return }
        let current = ms / 1000
        if !began {
            if initialPosition > 0 {
                if length > 0 && initialPosition >= length { finish(.resumeFailed); return }
                if seekTarget == nil, decoder.isSeekable {
                    seek(to: initialPosition)
                    return
                }
                guard current >= initialPosition - 0.35 else {
                    if now - lastMotion > .seconds(15) { finish(.resumeFailed) }
                    return
                }
            }
            guard state == .playing, decoder.hasVideoOut, decoder.videoSize.width > 0,
                  current > 0, renderedFrames > 0 else { return }
            seekTarget = nil
            decoder.audio?.isMuted = muted
            time = current
            began = true
            lastMotion = now
            event?(.started)
        }
        if let target = seekTarget {
            if abs(current - target) > 1.5, now - seekStarted < .seconds(3) { return }
            seekTarget = nil
        }
        let hasMotion = abs(current - time) > 0.01
        if hasMotion || state == .paused { lastMotion = now }
        time = current
        if paused != (state == .paused) {
            paused = state == .paused
            lastMotion = now
            event?(paused ? .paused : .resumed)
        }
        let waiting = !paused && now - lastMotion > .milliseconds(850)
        if buffering != waiting {
            buffering = waiting
            event?(waiting ? .buffering : .recovered)
        }
        event?(.tick)
    }

    private func stopped() {
        guard !ended else { return }
        let atEnd = began && length > 0 && time >= length - min(2.0, max(0.6, length * 0.04))
        if atEnd { time = length }
        finish(atEnd ? .ended : .failed)
    }

    private func finish(_ result: Event) {
        guard !ended else { return }
        let callback = event
        stop()
        callback?(result)
    }

    func stop() {
        guard !ended else { return }
        ended = true
        event = nil
        listener.owner = nil
        decoder.delegate = nil
        poll?.cancel()
        poll = nil
        guard attached else { return }
        decoder.stop()
        // libVLC stops asynchronously. Keep the old drawable alive until its
        // input thread stops, even when another version starts immediately.
        Task { @MainActor [decoder, canvas] in
            for _ in 0..<100 {
                if decoder.state == .stopped { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            decoder.drawable = nil
            canvas.removeFromSuperview()
        }
    }

    @MainActor private final class Listener: NSObject, VLCMediaPlayerDelegate {
        weak var owner: MatroskaEngine?

        nonisolated func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
            switch newState {
            case .error: Task { @MainActor [weak self] in self?.owner?.finish(.failed) }
            case .stopped: Task { @MainActor [weak self] in self?.owner?.stopped() }
            default: break
            }
        }
    }
}

#if os(macOS)
struct MatroskaSurface: NSViewRepresentable {
    let engine: MatroskaEngine
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) { engine.attach(to: view) }
}
#else
struct MatroskaSurface: UIViewRepresentable {
    let engine: MatroskaEngine
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { engine.attach(to: view) }
}
#endif
#endif
