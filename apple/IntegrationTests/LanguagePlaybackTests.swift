// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(VLCKit)
import AVFoundation
import XCTest
@testable import SamStream

/// The generated samples deliberately mark French audio and captions as default.
/// Play the only version through the app so the decoder must inspect real tracks.
extension MatroskaHostTests {
    @MainActor private func languagePlayer(_ ext: String) throws -> PlaybackController {
        let name = "demo-languages"
        let bundle = Bundle(for: MatroskaHostTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: ext))
        XCTAssertNil(Bundle.main.url(forResource: name, withExtension: ext), "Fixtures belong only in the test bundle.")
        let sample = ResolvedStream(url: url, sourceID: "only", playSessionID: "fixture")
        let item = MediaItem(id: "languages", name: "Color bars", kind: .movie)
        return PlaybackController(request: PlaybackRequest(item: item),
                                  service: SingleVersionService(sample: sample), initiallyMuted: true)
    }

    @MainActor func testEnglishAudioAndFullCaptionsInMatroska() async throws {
        let controller = try languagePlayer("mkv")
        var detach: (@MainActor () -> Void)?
        defer {
            controller.disappeared()
            detach?()
        }
        controller.open()
        try await wait(for: "Matroska decoder", on: controller) { controller.matroska != nil }
        let engine = try XCTUnwrap(controller.matroska)
        detach = try attachSurface(to: engine)
        try await wait(for: "decoded video with embedded audio and captions", on: controller) {
            controller.playing && engine.renderedFrames > 0 && controller.position > 0.6 &&
                engine.audioChoices.count == 2 && engine.captions.count == 3 &&
                engine.selectedSubtitleIndex != nil && !controller.loadingTrack
        }
        let english = try XCTUnwrap(engine.audioChoices.first { $0.language == "en" })
        let full = try XCTUnwrap(engine.captions.first { $0.title.localizedCaseInsensitiveContains("English full") })
        XCTAssertEqual(engine.selectedAudio, english.id)
        XCTAssertEqual(controller.selectedAudioLanguage, "en")
        XCTAssertEqual(controller.selectedTrack, full.id)
        XCTAssertEqual(engine.selectedSubtitleIndex, engine.captions.firstIndex(of: full))
        XCTAssertNil(controller.languageNotice)

        // The decoder polls for newly discovered tracks about once a second.
        // A deliberate change must survive the next poll and keep playing.
        let french = try XCTUnwrap(engine.audioChoices.first { $0.language == "fr" })
        let subtitles = try XCTUnwrap(engine.captions.first { $0.title.localizedCaseInsensitiveContains("French") })
        let previous = controller.position
        engine.selectAudio(french.id)
        controller.selectCaption(subtitles)
        try await wait(for: "manual audio and captions after a track refresh", on: controller) {
            controller.position > previous + 1.4 && controller.selectedAudioLanguage == "fr" &&
                engine.selectedAudio == french.id && controller.selectedTrack == subtitles.id
        }
        XCTAssertEqual(engine.selectedSubtitleIndex, engine.captions.firstIndex(of: subtitles))
        XCTAssertNil(controller.languageNotice)
    }

    @MainActor func testEnglishAudioAndFullCaptionsInAVKit() async throws {
        let controller = try languagePlayer("mp4")
        defer { controller.disappeared() }
        controller.open()
        try await wait(for: "AVPlayer item", on: controller) { controller.player?.currentItem != nil }
        let item = try XCTUnwrap(controller.player?.currentItem)
        let frames = AVPlayerItemVideoOutput(outputSettings: nil)
        let captions = AVPlayerItemLegibleOutput()
        let observer = FixtureCaptions()
        captions.setDelegate(observer, queue: .main)
        item.add(frames)
        item.add(captions)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let legible = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let audio = try XCTUnwrap(audible)
        let text = try XCTUnwrap(legible)
        let french = try XCTUnwrap(audio.options.first { $0.extendedLanguageTag == "fr" })
        XCTAssertEqual(audio.defaultOption, french)
        try await wait(for: "decoded frame and English subtitle text", on: controller) {
            controller.playing && controller.position > 0.6 && frames.hasNewPixelBuffer(forItemTime: item.currentTime()) &&
                observer.hasEnglishCue && controller.selectedAudioLanguage == "en"
        }
        let selection = item.currentMediaSelection
        XCTAssertEqual(selection.selectedMediaOption(in: audio)?.extendedLanguageTag, "en")
        let selected = try XCTUnwrap(selection.selectedMediaOption(in: text))
        XCTAssertEqual(selected.extendedLanguageTag, "en")
        XCTAssertFalse(selected.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        XCTAssertNil(controller.languageNotice)

        let previous = controller.position
        item.select(french, in: audio)
        controller.selectCaption(nil)
        try await wait(for: "manual AVKit audio and captions off", on: controller) {
            controller.position > previous + 0.8 && item.currentMediaSelection.selectedMediaOption(in: audio) == french &&
                item.currentMediaSelection.selectedMediaOption(in: text) == nil && controller.selectedTrack == nil
        }
        XCTAssertEqual(controller.selectedAudioLanguage, "fr")
        XCTAssertNil(controller.languageNotice)
    }
}

@MainActor private final class FixtureCaptions: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private(set) var hasEnglishCue = false

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput,
                                  didOutputAttributedStrings strings: [NSAttributedString],
                                  nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        guard strings.contains(where: { $0.string.contains("Moving color bars") }) else { return }
        Task { @MainActor [weak self] in self?.hasEnglishCue = true }
    }
}
#endif
