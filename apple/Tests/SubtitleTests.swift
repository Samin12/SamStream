// SPDX-License-Identifier: AGPL-3.0-only
import XCTest
@testable import SamStreamCore

final class SubtitleTests: XCTestCase {
    func testAutomaticLanguagePriorityUsesFullCaptionsBeforeSignsOrCommentary() throws {
        let english = CaptionChoice(index: 0, title: "English", language: "eng", forced: false, suggested: false)
        let forced = CaptionChoice(index: 1, title: "English (forced)", language: "en-US", forced: true, suggested: true)
        let fallback = CaptionChoice(index: 2, title: "French", language: "fra", forced: false, suggested: true)
        let commentary = CaptionChoice(index: 3, title: "English commentary", language: "en", forced: false, suggested: true)
        let transcribed = CaptionChoice(index: 4, title: "English Transcribed", language: "en-US",
                                        forced: false, suggested: true, generated: true)
        let choices = [transcribed, forced, fallback, commentary, english]
        XCTAssertEqual(CaptionChoice.ordered(choices, language: "en").first, english)
        XCTAssertEqual(CaptionChoice.ordered(choices, language: "fr").first, fallback)
        let sd = SubtitleTrack(id: "1", name: "English – SDH", url: URL(string: "https://example.invalid")!, format: "vtt")
        XCTAssertEqual(CaptionChoice.ordered([forced, fallback, CaptionChoice(sd)], language: "en").first, CaptionChoice(sd))
        XCTAssertEqual(CaptionChoice.ordered([fallback], language: "en").first, fallback)
    }

    func testWebVTTStylesTimingSettingsAndOverlaps() throws {
        let file = """
        \u{feff}WEBVTT

        NOTE not a cue
        00:00.000 --> 00:10.000
        Hidden

        cue-name
        00:01.500 --> 00:05.100 align:center position:50%
        <v A><i>Earth &amp; sky</i></v>

        00:02.000 --> 00:03.000
        &lt;Music&gt;
        """
        let timeline = try XCTUnwrap(SubtitleTimeline(data: Data(file.utf8)))
        XCTAssertNil(timeline.text(at: 1.49))
        XCTAssertEqual(timeline.text(at: 1.5), "Earth & sky")
        XCTAssertEqual(timeline.text(at: 2.1), "Earth & sky\n<Music>")
        XCTAssertEqual(timeline.text(at: 3), "Earth & sky")
        XCTAssertNil(timeline.text(at: 5.1))
        XCTAssertEqual(timeline.text(at: 2.9), "Earth & sky\n<Music>")
    }

    func testSubRipUnsortedMultilineAndShortFractions() throws {
        let file = "2\r\n01:01:02,42 --> 01:01:03,000\r\n{\\an8}Last\r\n\r\n1\r\n00:00:00,0 --> 00:00:05,123\r\nFirst\r\nLine two"
        let timeline = try XCTUnwrap(SubtitleTimeline(data: Data(file.utf8)))
        XCTAssertEqual(timeline.text(at: 0), "First\nLine two")
        XCTAssertNil(timeline.text(at: 5.123))
        XCTAssertNil(timeline.text(at: 3_662.41))
        XCTAssertEqual(timeline.text(at: 3_662.42), "Last")
        XCTAssertNil(timeline.text(at: .infinity))
        XCTAssertNil(timeline.text(at: .nan))
        XCTAssertNil(timeline.text(at: -1))
    }

    func testEmptyOversizedMalformedAndReversedTracksAreRejected() {
        for text in ["", "Unauthorized", "0 --> 3\nBad", "00:02.000 --> 00:01.000\nReverse",
                     "00:88.000 --> 00:99.000\nInvalid", "00:00.010 --> 00:01.050\n<i></i>"] {
            XCTAssertNil(SubtitleTimeline(data: Data(text.utf8)))
        }
        XCTAssertNil(SubtitleTimeline(data: Data(repeating: 0, count: 4 * 1_024 * 1_024 + 1)))
    }
}

#if os(macOS)
/// Exercises the same controller shown in the app, including its native clock
/// and the handoff from one version to another. Only packaged video is used.
@MainActor
final class PlayerSessionTests: XCTestCase {
    func testOneTapPlayRecoversFromFailedSourceAndBadFirstTrack() async throws {
        let service = RecordedPlayback(badHD: true, corruptFirstTrack: true)
        let title = try await service.item(id: "night")
        let model = PlaybackController(request: PlaybackRequest(item: title), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("video ready") { model.playing }
        try await waitFor("caption discovery") { !model.loadingTrack }
        try await waitFor("autoplay with fallback") { model.playing && model.caption != nil }
        XCTAssertEqual(model.selected?.id, "sd")
        XCTAssertEqual(model.selectedTrack, "night")
        XCTAssertGreaterThanOrEqual(model.position, 7.95)
        XCTAssertFalse(model.subtitleProblem)
        XCTAssertEqual(model.tracks.count, 2)
        let attempts = await service.subtitleRequests
        XCTAssertEqual(attempts, ["corrupt", "night"])
        try await close(model)
    }

    func testCaptionsStartWithoutSelectionAndReturnOnVersionChangeAndPreview() async throws {
        let service = RecordedPlayback()
        let title = try await service.item(id: "moon")
        let model = PlaybackController(request: PlaybackRequest(item: title), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("video ready") { model.playing }
        try await waitFor("caption discovery") { !model.loadingTrack }
        try await waitFor("first cue") { model.playing && model.caption?.contains("Moon") == true }
        XCTAssertEqual(model.selected?.id, "hd")
        model.selectCaption(nil)
        XCTAssertNil(model.caption)
        model.showVersions()
        model.choose(try XCTUnwrap(model.versions.last))
        try await waitFor("automatic caption after manual version change") { model.playing && model.caption != nil }
        XCTAssertEqual(model.selected?.id, "sd")
        try await close(model)
        let preview = PlaybackController(
            request: PlaybackRequest(item: title, previewURL: try XCTUnwrap(title.trailer)),
            service: service, initiallyMuted: true)
        defer { preview.disappeared() }
        preview.open()
        try await waitFor("automatic preview subtitles") { preview.playing && preview.caption != nil }
        try await close(preview)
    }

    func testTransientSystemTranscriptionCannotDiscardWorkingCaptions() async throws {
        let service = RecordedPlayback()
        let title = try await service.item(id: "moon")
        let model = PlaybackController(request: PlaybackRequest(item: title), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("first sidecar cue") { model.playing && model.caption != nil }
        model.nativeCaptionSelectionChanged(index: 0, generated: true)
        model.nativeCaptionSelectionChanged(index: nil, generated: false)
        XCTAssertEqual(model.selectedTrack, "moon")
        XCTAssertNotNil(model.caption)
        model.nativeCaptionSelectionChanged(index: 1, generated: false)
        XCTAssertEqual(model.selectedTrack, "av:1")
        XCTAssertNil(model.caption)
        model.nativeCaptionSelectionChanged(index: nil, generated: false)
        XCTAssertNil(model.selectedTrack)
        try await close(model)
    }

    func testMissingCaptionsNeverBlockVideoOrPretendTheyAreEnabled() async throws {
        let service = RecordedPlayback(missingTracks: true)
        let model = PlaybackController(request: PlaybackRequest(item: try await service.item(id: "disk")),
                                       service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("video ready") { model.playing }
        try await waitFor("caption discovery") { !model.loadingTrack }
        XCTAssertFalse(model.loadingTrack)
        XCTAssertNil(model.caption)
        if let generated = model.choices.first(where: \.generated) {
            // Some OS versions supply live transcription without an embedded track.
            XCTAssertEqual(model.selectedTrack, generated.id)
            XCTAssertFalse(model.captionsUnavailable)
        } else {
            XCTAssertNil(model.selectedTrack)
            XCTAssertTrue(model.captionsUnavailable)
        }
        try await close(model)
    }

    func testNextEpisodeAutoplaysWithNewCaptionsAndCanBeCancelled() async throws {
        let service = DemoService()
        let episode = try await service.item(id: "worlds-s1-e1")
        let model = PlaybackController(request: PlaybackRequest(item: episode), service: service,
                                       initiallyMuted: true, countdownSeconds: 1)
        defer { model.disappeared() }
        model.open()
        try await waitFor("video ready") { model.playing }
        try await waitFor("caption discovery") { !model.loadingTrack }
        try await waitFor("first episode resumed with subtitles") { model.playing && model.upNext != nil && model.caption != nil }
        XCTAssertEqual(model.selectedTrack, "moon")
        model.seek(to: model.duration - 0.45)
        try await waitFor("countdown starts") { model.stage == .finished && model.nextIn == 1 }
        try await waitFor("next starts automatically") {
            model.request.item.id == "worlds-s1-e2" && model.playing && model.caption != nil && model.upNext != nil
        }
        XCTAssertEqual(model.selectedTrack, "night")
        XCTAssertEqual(model.upNext?.id, "worlds-s2-e1")
        let previous = try await service.item(id: episode.id)
        XCTAssertTrue(previous.played)
        model.seek(to: model.duration - 0.45)
        try await waitFor("second countdown") { model.nextIn != nil }
        model.cancelCountdown()
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertEqual(model.stage, .finished)
        XCTAssertNil(model.nextIn)
        model.playNext()
        try await waitFor("new season") { model.playing && model.request.item.id == "worlds-s2-e1" }
        XCTAssertEqual(model.selectedTrack, "mars")
        try await close(model)
    }

    func testDisablingAutoplayStillOffersManualNextEpisode() async throws {
        let demo = DemoService()
        let episode = try await demo.item(id: "worlds-s1-e1")
        let model = PlaybackController(request: PlaybackRequest(item: episode), service: demo,
                                       initiallyMuted: true, autoplay: false, countdownSeconds: 1)
        defer { model.disappeared() }
        model.open()
        try await waitFor("first episode") { model.playing && model.upNext != nil }
        model.seek(to: model.duration - 0.4)
        try await waitFor("no countdown") { model.stage == .finished }
        XCTAssertEqual(model.upNext?.id, "worlds-s1-e2")
        XCTAssertNil(model.nextIn)
        try await close(model)
    }

    func testArtworkAndStartPickerControlTheNativePlayhead() async throws {
        let demo = DemoService()
        let item = try await demo.item(id: "night")
        let model = PlaybackController(request: PlaybackRequest(item: item, chooseVersion: true), service: demo, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        let image = await model.versionArtwork()
        let bitmap = try XCTUnwrap(image)
        XCTAssertGreaterThan(bitmap.width, bitmap.height)
        XCTAssertLessThanOrEqual(bitmap.width, 1_280)
        try await waitFor("choices") { model.stage == .choosing }
        XCTAssertEqual(model.resumeChoice, item.position)
        XCTAssertEqual(model.resumeAt, item.position)
        model.setResume(false)
        XCTAssertEqual(model.resumeAt, 0)
        model.setResume(true)
        XCTAssertEqual(model.resumeAt, item.position)
        model.setResume(false)
        model.loadVersions(refresh: true)
        try await waitFor("refreshed choices") { model.stage == .choosing }
        XCTAssertEqual(model.resumeAt, 0)
        model.choose(try XCTUnwrap(model.versions.first))
        try await waitFor("manual start from beginning") { model.playing && model.position > 0 }
        XCTAssertLessThan(model.position, 2)
        model.showVersions()
        XCTAssertNil(model.resumeChoice)
        let lastPosition = model.resumeAt
        model.setResume(true)
        XCTAssertEqual(model.resumeAt, lastPosition)
        try await close(model)
    }

    func testResumeClockMatchesAIOStreams() {
        XCTAssertEqual(PlayerClock.label(8), "0:08")
        XCTAssertEqual(PlayerClock.label(59.7), "1:00")
        XCTAssertEqual(PlayerClock.label(5_711), "1:35:11")
        XCTAssertEqual(PlayerClock.label(.infinity), "0:00")
    }

    func testResumeSeekCaptionsSwitchVersionAndFinish() async throws {
        let service = RecordedPlayback()
        let item = try await service.item(id: "night")
        let model = PlaybackController(request: PlaybackRequest(item: item, chooseVersion: true), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("version list") { model.stage == .choosing }
        XCTAssertEqual(model.versions.map(\.id), ["hd", "sd"])
        model.choose(try XCTUnwrap(model.versions.first))
        try await waitFor("resumed movie") { model.playing && model.position >= 8 }
        model.toggle()
        try await waitFor("pause") { !model.playing }
        model.seek(to: 6)
        try await waitFor("seek") { abs(model.position - 6) < 0.15 }
        model.selectTrack(try XCTUnwrap(model.tracks.first))
        try await waitFor("sidecar after seek") { model.caption?.contains("lights") == true }
        model.selectTrack(nil)
        XCTAssertNil(model.caption)
        model.showVersions()
        XCTAssertNil(model.player)
        model.choose(try XCTUnwrap(model.versions.last))
        try await waitFor("second version") { model.playing && model.position >= 5.95 }
        XCTAssertLessThan(model.position, 8)
        XCTAssertEqual(model.selected?.id, "sd")
        model.seek(to: model.duration - 0.35)
        try await waitFor("movie ended") { model.stage == .finished }
        try await close(model)
        let updates = await service.updates
        XCTAssertEqual(updates.filter { $0.event == .started }.map(\.sourceID), ["hd", "sd"])
        XCTAssertEqual(updates.filter { $0.event == .stopped }.map(\.sourceID), ["hd", "sd"])
        XCTAssertTrue(updates.contains { $0.reason == .pause && $0.paused })
        XCTAssertTrue(updates.contains { $0.reason == .seek })
        XCTAssertTrue(updates.contains { $0.reason == .subtitle })
        let stop = try XCTUnwrap(updates.last)
        XCTAssertEqual(stop.event, .stopped)
        XCTAssertTrue(stop.finished)
        XCTAssertEqual(stop.position, stop.duration, accuracy: 0.01)
        let saved = try await service.item(id: item.id)
        XCTAssertTrue(saved.played)
        XCTAssertEqual(saved.position, 0)
    }

    func testProgressFailureDoesNotStopVideoAndCloseSavesLatestPositionOnce() async throws {
        let service = RecordedPlayback(offline: true)
        let item = try await service.item(id: "worlds-s1-e1")
        let model = PlaybackController(
            request: PlaybackRequest(item: item, startOver: true, chooseVersion: true), service: service, initiallyMuted: true
        )
        defer { model.disappeared() }
        model.open()
        try await waitFor("choices") { model.stage == .choosing }
        XCTAssertEqual(model.resumeChoice, item.position)
        XCTAssertEqual(model.resumeAt, 0)
        model.choose(try XCTUnwrap(model.versions.last))
        try await waitFor("sync failure") { model.playing && model.syncProblem }
        XCTAssertLessThan(model.position, 4)
        await service.reconnect()
        model.toggle()
        try await waitFor("successful next sync") { !model.playing && !model.syncProblem }
        model.seek(to: 9)
        try await waitFor("episode seek") { abs(model.position - 9) < 0.15 }
        model.toggle()
        try await waitFor("resumed episode") { model.playing && model.position > 9.1 }
        try await close(model)
        model.disappeared()
        let updates = await service.updates
        XCTAssertEqual(updates.filter { $0.event == .stopped }.count, 1)
        XCTAssertEqual(updates.last?.event, .stopped)
        XCTAssertTrue(updates.contains { $0.reason == .resume && !$0.paused })
        let saved = try await service.item(id: item.id)
        XCTAssertGreaterThanOrEqual(saved.position, 9)
        XCTAssertFalse(saved.played)
        XCTAssertNil(model.player)
    }

    func testPreviewNeitherResumesNorReportsAndUntrustedLocalPathsAreRejected() async throws {
        let service = RecordedPlayback()
        let item = try await service.item(id: "night")
        let url = try XCTUnwrap(item.trailer)
        let model = PlaybackController(
            request: PlaybackRequest(item: item, previewURL: url), service: service, initiallyMuted: true
        )
        defer { model.disappeared() }
        model.open()
        try await waitFor("preview") { model.playing && model.position > 0.15 }
        XCTAssertNil(model.resumeChoice)
        XCTAssertLessThan(model.position, 3)
        try await close(model)
        let updates = await service.updates
        XCTAssertTrue(updates.isEmpty)
        let saved = try await service.item(id: item.id)
        XCTAssertEqual(saved.position, item.position)
        let otherFile = url.deletingLastPathComponent().appendingPathComponent("not-a-sample.mp4")
        let bad = PlaybackController(
            request: PlaybackRequest(item: item, previewURL: otherFile), service: service, initiallyMuted: true
        )
        bad.open()
        XCTAssertEqual(bad.stage, .failed(ServiceError.unsafeURL.localizedDescription))
        XCTAssertNil(bad.player)
    }

    func testLateVersionResponseCannotReplaceNewSelection() async throws {
        let service = RecordedPlayback(delayHD: true)
        let item = try await service.item(id: "disk")
        let model = PlaybackController(request: PlaybackRequest(item: item, chooseVersion: true), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("recommended order") { model.stage == .choosing }
        XCTAssertEqual(model.versions.map(\.id), ["hd", "sd"])
        model.choose(try XCTUnwrap(model.versions.first))
        try await waitFor("held server response") { await service.waitingOnHD }
        model.showVersions()
        model.choose(try XCTUnwrap(model.versions.last))
        try await waitFor("active video") { model.playing }
        try await waitFor("delayed response") { !(await service.waitingOnHD) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.selected?.id, "sd")
        try await close(model)
        let updates = await service.updates
        XCTAssertEqual(updates.filter { $0.event == .started }.map(\.sourceID), ["sd"])
        XCTAssertEqual(updates.filter { $0.event == .stopped }.map(\.sourceID), ["sd"])
    }

    func testOnlyVersionOpensAutomaticallyAndPausedSessionKeepsSyncing() async throws {
        let service = RecordedPlayback(singleVersion: true)
        let item = try await service.item(id: "moon")
        let model = PlaybackController(request: PlaybackRequest(item: item), service: service, initiallyMuted: true)
        defer { model.disappeared() }
        model.open()
        try await waitFor("automatic playback") { model.playing }
        model.pauseForBackground()
        try await waitFor("pause on background") { !model.playing }
        let time = model.position
        try await waitFor("heartbeat", seconds: 14) {
            await service.updates.contains { $0.event == .progress && $0.reason == .time && $0.paused }
        }
        XCTAssertEqual(model.position, time, accuracy: 0.05)
        try await close(model)
        let updates = await service.updates
        XCTAssertEqual(updates.first?.event, .started)
        XCTAssertEqual(updates.last?.event, .stopped)
        XCTAssertEqual(updates.filter { $0.event == .started }.count, 1)
    }

    private func close(_ model: PlaybackController) async throws {
        var closed = false
        model.close { closed = true }
        try await waitFor("dismissal") { closed }
    }

    private func waitFor(_ label: String, seconds: Int = 8, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for \(label)")
                throw Failure.timedOut(label)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private enum Failure: Error { case timedOut(String) }
}

private actor RecordedPlayback: MediaService {
    let demo = DemoService()
    var offline: Bool
    var updates: [PlaybackUpdate] = []
    let delayHD: Bool
    let singleVersion: Bool
    var waitingOnHD = false
    let badHD: Bool
    let corruptFirstTrack: Bool
    let missingTracks: Bool
    var subtitleRequests: [String] = []

    init(offline: Bool = false, delayHD: Bool = false, singleVersion: Bool = false,
         badHD: Bool = false, corruptFirstTrack: Bool = false, missingTracks: Bool = false) {
        self.badHD = badHD
        self.corruptFirstTrack = corruptFirstTrack
        self.missingTracks = missingTracks
        self.offline = offline
        self.delayHD = delayHD
        self.singleVersion = singleVersion
    }
    func reconnect() { offline = false }

    func report(_ update: PlaybackUpdate) async throws {
        if update.event == .started { try await Task.sleep(for: .milliseconds(100)) }
        updates.append(update)
        if offline { throw ServiceError.offline }
        try await demo.report(update)
    }

    func versions(itemID: String, refresh: Bool) async throws -> [MediaVersion] {
        let choices = try await demo.versions(itemID: itemID, refresh: refresh)
        return singleVersion ? Array(choices.prefix(1)) : Array(choices.reversed())
    }

    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream {
        if delayHD, versionID == "hd" {
            waitingOnHD = true
            // Emulate an in-flight response that ignores task cancellation.
            await Task.detached { try? await Task.sleep(for: .milliseconds(500)) }.value
            waitingOnHD = false
        }
        if badHD, versionID == "hd" { throw ServiceError.noStream }
        var result = try await demo.resolve(itemID: itemID, versionID: versionID)
        if corruptFirstTrack, var bad = result.subtitles.first {
            bad = SubtitleTrack(id: "corrupt", name: "English", url: bad.url, format: "vtt", language: "eng", isDefault: true)
            result.subtitles.insert(bad, at: 0)
        }
        if missingTracks { result.subtitles = [] }
        return result
    }

    func subtitle(_ track: SubtitleTrack) async throws -> Data {
        subtitleRequests.append(track.id)
        if track.id == "corrupt" { return Data("Malformed".utf8) }
        return try await demo.subtitle(track)
    }
    func item(id: String) async throws -> MediaItem { try await demo.item(id: id) }
    func libraries() throws -> [Library] { throw ServiceError.unavailable }
    func browse(_ library: Library, offset: Int, limit: Int) throws -> MediaPage { throw ServiceError.unavailable }
    func resume() throws -> [MediaItem] { throw ServiceError.unavailable }
    func nextUp(seriesID: String?) throws -> [MediaItem] { throw ServiceError.unavailable }
    func favorites() throws -> [MediaItem] { throw ServiceError.unavailable }
    func setFavorite(itemID: String, favorite: Bool) throws { throw ServiceError.unavailable }
    func search(_ term: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func seasons(seriesID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func episodes(seriesID: String, seasonID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func similar(itemID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data { throw ServiceError.unavailable }
}
#endif
