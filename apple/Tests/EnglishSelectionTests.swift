// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

final class EnglishSelectionTests: XCTestCase {
    func testLanguageTagsPreferActualTrackOverText() {
        for code in ["en", "eng", "ENG", "en-US", "en_GB", "English", "English (US)"] {
            XCTAssertEqual(PlaybackLanguage.code(code), "en")
        }
        XCTAssertEqual(PlaybackLanguage.code("und", title: "Track 2 - [English]"), "en")
        XCTAssertEqual(PlaybackLanguage.code(nil, title: "ENG - SDH"), "en")
        XCTAssertEqual(PlaybackLanguage.code("fra", title: "French (from English)"), "fr")
        XCTAssertEqual(PlaybackLanguage.code("fre"), "fr")
        XCTAssertNil(PlaybackLanguage.code("und", title: "Track 1"))
        XCTAssertNil(PlaybackLanguage.code("Unknown"))
        XCTAssertNil(PlaybackLanguage.code("Multi"))
        XCTAssertEqual(PlaybackLanguage.confidence(["fr", "und"], for: "en"),
                       PlaybackLanguage.confidence([], for: "en"))
    }

    func testEnglishDialogueBeforeCommentaryOrDescription() {
        var tracks = [
            AudioTrack(id: "0", title: "Français", language: "fra"),
            AudioTrack(id: "1", title: "English director commentary", language: "en"),
            AudioTrack(id: "2", title: "English (AD)", language: "eng"),
            AudioTrack(id: "3", title: "Stereo", language: "en-US")
        ]
        XCTAssertEqual(PlaybackLanguage.audioIndex(in: tracks, language: "en"), 3)
        XCTAssertEqual(PlaybackLanguage.audioIndex(in: tracks, language: "fr"), 0)
        tracks.removeLast()
        XCTAssertEqual(PlaybackLanguage.audioIndex(in: tracks, language: "en"), 2)
        tracks.removeLast()
        XCTAssertNil(PlaybackLanguage.audioIndex(in: tracks, language: "en"))
    }

    func testAutomaticSubtitlesSkipForeignAndCommentaryButLeaveThemInMenu() {
        let french = CaptionChoice(index: 0, title: "French", language: "fre", forced: false, suggested: true)
        let notes = CaptionChoice(index: 1, title: "English commentary", language: "en", forced: false, suggested: true)
        let signs = CaptionChoice(index: 2, title: "English signs & songs", language: "eng", forced: false, suggested: true)
        let english = CaptionChoice(index: 3, title: "English SDH", language: nil, forced: false, suggested: false)
        let menu = CaptionChoice.ordered([french, notes, signs, english], language: "en")
        XCTAssertEqual(menu.count, 4)
        XCTAssertEqual(menu.filter { $0.automatic(for: "en") }, [english, signs])
        XCTAssertTrue(signs.forced)
        XCTAssertEqual(menu.filter { $0.automatic(for: "fr") }, [french])
    }

    func testAudioThenFullSubtitlesThenSavedVersionAndNativeFormatPreserveServerOrder() {
        let versions = [
            MediaVersion(id: "foreign", name: "", recommended: true, preferred: true, audioLanguages: ["de"]),
            MediaVersion(id: "unknown", name: "", recommended: true),
            MediaVersion(id: "first", name: "", audioLanguages: ["en"]),
            MediaVersion(id: "second", name: "", audioLanguages: ["en"]),
            MediaVersion(id: "native", name: "", recommended: true, audioLanguages: ["en"]),
            MediaVersion(id: "saved", name: "", preferred: true, audioLanguages: ["en"]),
            MediaVersion(id: "both", name: "", audioLanguages: ["es", "en"], subtitleLanguages: ["en"])
        ]
        let ordered = PlaybackLanguage.ordered(versions, audio: "eng", subtitles: "en")
        XCTAssertEqual(ordered.map(\.id), ["both", "saved", "native", "first", "second", "unknown", "foreign"])
        XCTAssertEqual(PlaybackLanguage.ordered(versions, audio: "de", subtitles: "fr").first?.id, "foreign")
    }

    func testListingUsesTrackMetadataAndFallsBackToAIOStreamsHints() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LanguageFixture.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let base = try XCTUnwrap(URL(string: "https://fixture.invalid/jellyfin"))
        let session = ServerSession(server: base, deviceID: "fixture", userID: "fixture", name: "", token: "fixture")
        let client = JellyfinClient(server: base, deviceID: session.deviceID, session: session, urlSession: transport)
        let versions = try await client.versions(itemID: "film", refresh: false)
        XCTAssertEqual(versions.map(\.audioLanguages), [["fr"], ["es", "en"], ["ja", "en"], []])
        XCTAssertEqual(versions.map(\.subtitleLanguages), [[], [], ["en"], []])
        XCTAssertEqual(PlaybackLanguage.ordered(versions, audio: "en", subtitles: "en").first?.id, "both")
        var version = versions[0]
        let english = try XCTUnwrap(Locale.current.localizedString(forLanguageCode: "en"))
        let french = try XCTUnwrap(Locale.current.localizedString(forLanguageCode: "fr"))
        XCTAssertTrue(version.displayDetail.contains(french))
        XCTAssertFalse(version.displayDetail.contains(english))
        version.audioLanguages = ["en", "und"]
        XCTAssertTrue(version.displayDetail.contains(english))
        XCTAssertFalse(version.displayDetail.contains(french))
        XCTAssertTrue(versions[2].displayDetail.contains("Subtitles \(english)"))
    }

    #if os(macOS)
    @MainActor func testProbeCorrectionIsAutomaticOnlyAndRemembersOnlyTheStartedVersion() async throws {
        // Two listings advertise English. The first actual probe contradicts it.
        // Neither the probe nor a picker visit may update history or preference.
        for manual in [false, true] {
            let service = ProbedVersions()
            let movie = MediaItem(id: "moon", name: "Moon", kind: .movie)
            let player = PlaybackController(request: PlaybackRequest(item: movie, chooseVersion: manual),
                                            service: service, initiallyMuted: true)
            defer { player.disappeared() }
            player.open()
            let deadline = ContinuousClock.now + .seconds(8)
            if manual {
                while player.stage == .loading && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                let before = await service.log
                XCTAssertEqual(before, [])
                player.choose(try XCTUnwrap(player.versions.first))
            }
            while ContinuousClock.now < deadline {
                if player.playing, !player.loadingTrack, await service.log.last == "start" { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(player.playing)
            let events = await service.log
            XCTAssertEqual(events, manual
                           ? ["probe hd", "remember hd", "start"]
                           : ["probe hd", "probe sd", "remember sd", "start"])
            XCTAssertEqual(player.selected?.id, manual ? "hd" : "sd")
            XCTAssertEqual(player.languageNotice != nil, manual)
        }
    }

    @MainActor func testKnownMismatchesReturnToPickerWithoutPlayingEvenForOneVersion() async throws {
        for mismatch in [ProbedVersions.Scenario.listedForeign, .probedForeign] {
            let service = ProbedVersions(scenario: mismatch)
            let movie = MediaItem(id: "moon", name: "Moon", kind: .movie)
            let player = PlaybackController(request: PlaybackRequest(item: movie), service: service, initiallyMuted: true)
            defer { player.disappeared() }
            player.open()
            let deadline = ContinuousClock.now + .seconds(5)
            while player.stage != .choosing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertEqual(player.stage, .choosing)
            XCTAssertFalse(player.playing)
            XCTAssertNil(player.player)
            XCTAssertNotNil(player.languageChoiceNotice)
            XCTAssertTrue(player.versions.allSatisfy { $0.audioLanguages == ["fr"] })
            let log = await service.log
            XCTAssertEqual(log, mismatch == .listedForeign ? [] : ["probe hd", "probe sd"])
            XCTAssertEqual(player.versions.count, mismatch == .listedForeign ? 1 : 2)
            player.choose(try XCTUnwrap(player.versions.first))
            XCTAssertNil(player.languageChoiceNotice)
            while !player.playing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(player.playing)
            XCTAssertEqual(player.selected?.id, "hd")
        }
    }
    #endif
}

#if os(macOS)
private actor ProbedVersions: MediaService {
    enum Scenario { case correctSecond, listedForeign, probedForeign }
    private let scenario: Scenario
    private let demo = DemoService()
    private(set) var log: [String] = []

    init(scenario: Scenario = .correctSecond) { self.scenario = scenario }

    func versions(itemID: String, refresh: Bool) throws -> [MediaVersion] {
        if scenario == .listedForeign { return [MediaVersion(id: "hd", name: "HD", audioLanguages: ["fr"])] }
        return ["hd", "sd"].map { MediaVersion(id: $0, name: $0, audioLanguages: ["en"]) }
    }
    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream {
        log.append("probe \(versionID)")
        var stream = try await demo.resolve(itemID: itemID, versionID: versionID)
        stream.audioLanguages = versionID == "sd" && scenario == .correctSecond ? ["en"] : ["fr"]
        return stream
    }
    func subtitle(_ track: SubtitleTrack) async throws -> Data { try await demo.subtitle(track) }
    func rememberVersion(item: MediaItem, version: MediaVersion) async { log.append("remember \(version.id)") }
    func report(_ update: PlaybackUpdate) throws {
        if update.event == .started { log.append("start") }
    }
    func libraries() throws -> [Library] { throw ServiceError.unavailable }
    func browse(_ library: Library, offset: Int, limit: Int) throws -> MediaPage { throw ServiceError.unavailable }
    func resume() throws -> [MediaItem] { throw ServiceError.unavailable }
    func nextUp(seriesID: String?) throws -> [MediaItem] { throw ServiceError.unavailable }
    func favorites() throws -> [MediaItem] { throw ServiceError.unavailable }
    func setFavorite(itemID: String, favorite: Bool) throws { throw ServiceError.unavailable }
    func search(_ term: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func item(id: String) throws -> MediaItem { throw ServiceError.unavailable }
    func seasons(seriesID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func episodes(seriesID: String, seasonID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func similar(itemID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data { throw ServiceError.unavailable }
}
#endif

private final class LanguageFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.query?.contains("MediaStreams") == true,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { client?.urlProtocol(self, didFailWithError: ServiceError.malformed); return }
        let json = """
        {"MediaSources":[
          {"Id":"other","aiostreams":{"languages":["English"]},"MediaStreams":[
            {"Type":"Audio","Language":"fra"},{"Type":"Audio","Language":"eng","Title":"Commentary"},
            {"Type":"Subtitle","Language":"eng","IsForced":true}]},
          {"Id":"mixed","aiostreams":{"languages":["Spanish","English"]},"MediaStreams":[
            {"Type":"Audio","DisplayTitle":"Spanish, English E-AC-3"}]},
          {"Id":"both","MediaStreams":[{"Type":"Audio","Language":"jpn"},{"Type":"Audio","Language":"eng"},
            {"Type":"Subtitle","DisplayTitle":"English SDH"}]},
          {"Id":"unknown","aiostreams":{"languages":["Unknown","Multi"]}}
        ]}
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
