// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

/// Each test gets a unique .invalid host. URLProtocol intercepts every request,
/// including unexpected destinations, so these tests never contact a real profile.
private final class Fixture: @unchecked Sendable {
    struct Reply: ExpressibleByStringLiteral {
        let status: Int
        let data: Data
        let headers: [String: String]

        init(_ status: Int, _ body: String = "", headers: [String: String] = [:]) {
            self.status = status
            self.data = Data(body.utf8)
            self.headers = headers
        }
        init(stringLiteral value: String) { self.init(200, value) }
        init(png: Data) {
            self.status = 200
            self.data = png
            self.headers = ["Content-Type": "image/png"]
        }
    }

    struct Call {
        let request: URLRequest
        let json: [String: Any]
        var path: String { request.url!.path }
        var method: String { request.httpMethod! }
        var auth: String { request.value(forHTTPHeaderField: "Authorization") ?? "" }
        var query: [String: String] {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }

        init(_ request: URLRequest) {
            self.request = request
            var data = request.httpBody ?? Data()
            if data.isEmpty, let input = request.httpBodyStream {
                input.open()
                defer { input.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while true {
                    let size = input.read(&bytes, maxLength: bytes.count)
                    if size <= 0 { break }
                    data.append(contentsOf: bytes.prefix(size))
                }
            }
            self.json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
    }

    let server: URL
    var session: ServerSession {
        ServerSession(server: server, deviceID: "test-device", userID: "profile", name: "Test", token: "fixture+only%=")
    }
    let transport: URLSession
    var client: JellyfinClient { JellyfinClient(server: server, deviceID: session.deviceID, session: session, urlSession: transport) }
    var anonymous: JellyfinClient { JellyfinClient(server: server, deviceID: session.deviceID, urlSession: transport) }

    private let lock = NSLock()
    private var replies: [Reply]
    private var recorded = [Call]()
    var calls: [Call] { lock.withLock { recorded } }
    var remaining: Int { lock.withLock { replies.count } }

    init(_ replies: [Reply], server: URL? = nil) {
        self.server = server ?? URL(string: "https://\(UUID().uuidString.lowercased()).invalid/path/jellyfin")!
        self.replies = replies
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        self.transport = URLSession(configuration: configuration)
        FixtureProtocol.register(self)
    }

    func next(_ request: URLRequest) -> Reply? {
        lock.withLock {
            recorded.append(Call(request))
            return replies.isEmpty ? nil : replies.removeFirst()
        }
    }

    func close() {
        FixtureProtocol.unregister(self)
        transport.invalidateAndCancel()
    }
}

private final class FixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var routes = [String: Fixture]()

    static func register(_ fixture: Fixture) {
        lock.withLock { routes[fixture.server.host!] = fixture }
    }
    static func unregister(_ fixture: Fixture) {
        lock.withLock { routes[fixture.server.host!] = nil }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let fixture = Self.lock.withLock { Self.routes[url.host ?? ""] }
        guard let reply = fixture?.next(request) else {
            XCTFail("Unexpected request to an unregistered route")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NetworkTests: XCTestCase {
    private func stub(server: URL? = nil, _ replies: Fixture.Reply...) -> Fixture {
        let fixture = Fixture(replies, server: server)
        addTeardownBlock {
            XCTAssertEqual(fixture.remaining, 0, "Expected more API calls")
            fixture.close()
        }
        return fixture
    }

    private func expect<T>(
        _ error: ServiceError, file: StaticString = #filePath, line: UInt = #line,
        _ operation: () async throws -> T
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(error)", file: file, line: line)
        } catch let actual {
            XCTAssertEqual(actual as? ServiceError, error, file: file, line: line)
        }
    }

    @MainActor func testAutomaticSignInUsesTwoSeparateClientsAndRenewsOnlyTheLocalSession() async throws {
        let fixture = stub(
            .init(401), #"{"Id":"profile","Name":"Test"}"#, "true",
            #"{"Code":"001234","Secret":"fixture+?&=","Authenticated":false}"#, "true",
            #"{"Authenticated":true,"Code":"001234","Secret":"fixture+?&="}"#,
            #"{"User":{"Id":"profile"},"AccessToken":"fresh-session","SessionInfo":{"UserId":"profile"}}"#,
            #"{"Id":"profile","Name":"Verified"}"#
        )
        let expired = ServerSession(server: fixture.server, deviceID: "expired-device", userID: "profile",
                                    name: "Test", token: "expired-session")
        let local = LocalSessions(expired), shared = SyncedSessions(fixture.session)
        let account = Account(vault: local, cloud: shared, interval: .milliseconds(1)) {
            JellyfinClient(server: $0, deviceID: $1, session: $2, urlSession: fixture.transport)
        }
        account.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while account.phase != .ready && account.phase != .welcome && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        let fresh = try XCTUnwrap(account.session)
        let stored = await local.value, untouched = await shared.value, suppressed = await shared.isSuppressed()
        XCTAssertFalse(suppressed)
        XCTAssertEqual(stored, fresh)
        XCTAssertEqual(untouched, fixture.session)
        XCTAssertEqual(fresh.name, "Verified")
        XCTAssertEqual(fresh.token, "fresh-session")
        XCTAssertNotNil(UUID(uuidString: fresh.deviceID))
        let calls = fixture.calls
        XCTAssertEqual(calls.map(\.method), ["GET", "GET", "GET", "POST", "POST", "GET", "POST", "GET"])
        XCTAssertEqual(calls.map(\.path), [
            "Users/Me", "Users/Me", "QuickConnect/Enabled", "QuickConnect/Initiate", "QuickConnect/Authorize",
            "QuickConnect/Connect", "Users/AuthenticateWithQuickConnect", "Users/Me"
        ].map { "/path/jellyfin/" + $0 })
        guard calls.count == 8 else { return }
        XCTAssertTrue(calls[0].auth.contains("Token=\"expired-session\""))
        for index in [1, 4] {
            XCTAssertTrue(calls[index].auth.contains("Token=\"fixture%2Bonly%25%3D\""))
            XCTAssertTrue(calls[index].auth.contains("DeviceId=\"test-device\""))
        }
        for index in [2, 3, 5, 6] {
            XCTAssertFalse(calls[index].auth.contains("Token="))
            XCTAssertTrue(calls[index].auth.contains("DeviceId=\"\(fresh.deviceID)\""))
        }
        XCTAssertEqual(calls[4].query, ["code": "001234"])
        XCTAssertEqual(calls[5].query, ["secret": "fixture+?&="])
        XCTAssertEqual(calls[6].json["Secret"] as? String, "fixture+?&=")
        XCTAssertTrue(calls[7].auth.contains("Token=\"fresh-session\""))
        XCTAssertTrue(calls[7].auth.contains("DeviceId=\"\(fresh.deviceID)\""))
    }

    @MainActor func testExpiredLocalLoginDoesNotSwitchProfilesEvenOnTheNextLaunch() async throws {
        let fixture = stub(.init(401))
        let expired = ServerSession(server: fixture.server, deviceID: "old-device", userID: "other-profile",
                                    name: "Previous", token: "old-session")
        let local = LocalSessions(expired), shared = SyncedSessions(fixture.session)
        for _ in 0..<2 {
            let account = Account(vault: local, cloud: shared, interval: .milliseconds(1)) {
                JellyfinClient(server: $0, deviceID: $1, session: $2, urlSession: fixture.transport)
            }
            account.start()
            let deadline = ContinuousClock.now + .seconds(3)
            while account.phase == .restoring && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertEqual(account.phase, .welcome)
            XCTAssertNil(account.session)
        }
        let stored = await local.value, untouched = await shared.value
        XCTAssertNil(stored)
        XCTAssertEqual(untouched, fixture.session)
        XCTAssertEqual(fixture.calls.count, 1)
    }

    func testQuickConnectPreservesLeadingZerosAndExchangesOnceAfterApproval() async throws {
        let fixture = stub(
            "true", #"{"Code":"001234","Secret":"sample+?&="}"#,
            #"{"Authenticated":false}"#, #"{"Authenticated":true}"#,
            #"{"User":{"Id":"profile","Name":"Test"},"AccessToken":"fixture+only%="}"#
        )
        let client = fixture.anonymous
        let challenge = try await client.initiate()
        XCTAssertEqual(challenge.code, "001234")
        let pending = try await client.poll(challenge)
        XCTAssertNil(pending)
        let approved = try await client.poll(challenge)
        XCTAssertEqual(approved, fixture.session)
        let calls = fixture.calls
        XCTAssertEqual(calls.map(\.method), ["GET", "POST", "GET", "GET", "POST"])
        XCTAssertEqual(calls.map(\.path), [
            "/path/jellyfin/QuickConnect/Enabled", "/path/jellyfin/QuickConnect/Initiate",
            "/path/jellyfin/QuickConnect/Connect", "/path/jellyfin/QuickConnect/Connect",
            "/path/jellyfin/Users/AuthenticateWithQuickConnect"
        ])
        XCTAssertEqual(calls[2].query["secret"], challenge.secret)
        XCTAssertTrue(calls[2].request.url!.absoluteString.contains("%2B"))
        XCTAssertEqual(calls[4].json["Secret"] as? String, challenge.secret)
        XCTAssertTrue(calls.allSatisfy { $0.auth.contains("MediaBrowser ") && !$0.auth.contains("Token=") })
    }

    func testQuickConnectChecksDeviceAndChallengeBeforeExchanging() async throws {
        let fixture = stub(
            "true", #"{"Code":"004411","Secret":"fixture","DeviceId":"another"}"#,
            "true", #"{"Code":"004411","Secret":"fixture","Authenticated":true}"#,
            #"{"Authenticated":true,"DeviceId":"another"}"#,
            #"{"Authenticated":true,"Code":"111111"}"#,
            #"{"Authenticated":true,"Secret":"unrelated"}"#,
            #"{"Authenticated":true,"Code":"004411","DeviceId":"test-device","Secret":"fixture"}"#,
            #"{"User":{"Id":"profile"},"AccessToken":"test","SessionInfo":{"DeviceId":"different"}}"#,
            #"{"Authenticated":true}"#,
            #"{"User":{"Id":"profile"},"AccessToken":"test","SessionInfo":{"UserId":"a-different-user"}}"#
        )
        for _ in 0..<2 {
            await expect(.malformed) { try await fixture.anonymous.initiate() }
        }
        let challenge = ConnectChallenge(code: "004411", secret: "fixture")
        for _ in 0..<5 {
            await expect(.malformed) { try await fixture.anonymous.poll(challenge) }
        }
        XCTAssertEqual(fixture.calls.filter { $0.path.hasSuffix("/AuthenticateWithQuickConnect") }.count, 2)
    }

    func testQuickConnectRejectsDisabledExpiredAndInvalidCodes() async throws {
        let fixture = stub("false", .init(404), "false", "true")
        await expect(.disabled) { try await fixture.anonymous.initiate() }
        let challenge = ConnectChallenge(code: "000005", secret: "expired")
        await expect(.expiredCode) { try await fixture.anonymous.poll(challenge) }
        await expect(.invalidCode) { try await fixture.client.authorize(code: "１２３４５６") }
        await expect(.invalidCode) { try await fixture.client.authorize(code: "000005") }
        try await fixture.client.authorize(code: " 000006 ")
        let call = try XCTUnwrap(fixture.calls.last)
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.path, "/path/jellyfin/QuickConnect/Authorize")
        XCTAssertEqual(call.query["code"], "000006")
        XCTAssertTrue(call.auth.contains("Token=\"fixture%2Bonly%25%3D\""))
        XCTAssertTrue(call.auth.contains("DeviceId=\"test-device\""))
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-AIOStreams-Client"), "SamStream")
        #if os(macOS)
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-AIOStreams-Platform"), "macos")
        #else
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-AIOStreams-Platform"), "ios")
        #endif
    }

    func testSessionBoundToExactServerDeviceAndProfile() async throws {
        let fixture = stub(#"{"Id":"profile","Name":"Renamed"}"#, #"{"Id":"other"}"#, .init(204))
        let renamed = try await fixture.client.currentUser()
        XCTAssertEqual(renamed.name, "Renamed")
        await expect(.unauthorized) { try await fixture.client.currentUser() }
        for (url, device) in [(fixture.server.appendingPathComponent("changed"), "test-device"), (fixture.server, "other")] {
            let client = JellyfinClient(server: url, deviceID: device, session: fixture.session, urlSession: fixture.transport)
            await expect(.unauthorized) { try await client.currentUser() }
        }
        try await fixture.client.logout()
        XCTAssertEqual(fixture.calls.last?.path, "/path/jellyfin/Sessions/Logout")
        XCTAssertEqual(fixture.calls.last?.method, "POST")
        XCTAssertTrue(fixture.calls.allSatisfy { $0.query.isEmpty })
    }

    func testSafeErrorsAndRateLimit() async throws {
        let fixture = stub(
            .init(429, headers: ["Retry-After": "23"]), .init(503), .init(502),
            .init(401, #"{"Message":"sensitive data"}"#), "<html></html>", .init(302)
        )
        for error in [ServiceError.rateLimited(23), .http(503), .offline, .unauthorized, .malformed, .unsafeURL] {
            await expect(error) { try await fixture.client.libraries() }
        }
        let unsafe = JellyfinClient(
            server: URL(string: "http://sample.invalid/jellyfin")!, deviceID: "test", urlSession: fixture.transport
        )
        await expect(.invalidServer) { try await unsafe.initiate() }
        await expect(.unsafeURL) { try await fixture.client.setFavorite(itemID: "../foo", favorite: true) }
    }

    func testCatalogsFavorConfiguredUSRowsAndUseGenreAndServerOffset() async throws {
        let fixture = stub(
            """
            {"Items":[
              {"Id":"mixed","Name":"Browse"},
              {"Id":"audio","Name":"Music","CollectionType":"music"},
              {"Id":"us-tv","Name":"United States · TV","CollectionType":"tvshows","aiostreams":{"genreRequired":true}},
              {"Id":"films","Name":"Movies","CollectionType":"movies","Path":"/aiostreams/movie/top_us"},
              {"Id":"again","Name":"Australia","CollectionType":"movies"}
            ]}
            """,
            #"{"Items":[{"Id":"g1","Name":"None"},{"Id":"g2","Name":"USA"}]}"#,
            """
            {"Items":[{"Id":"show","Name":"Example","Type":"Series"},
                      {"Id":"show","Name":"Example","Type":"Series"},
                      {"Id":"skip","Name":"Folder","Type":"Folder"}],"TotalRecordCount":48}
            """
        )
        let rows = try await fixture.client.libraries()
        XCTAssertEqual(rows.map(\.id), ["us-tv", "films", "mixed", "again"])
        XCTAssertEqual(rows.first?.kind, .series)
        let page = try await fixture.client.browse(rows[0], offset: 20, limit: 3)
        XCTAssertEqual(page.items.map(\.id), ["show"])
        XCTAssertEqual(page.nextOffset, 23)
        let query = fixture.calls[2].query
        XCTAssertEqual(query["ParentId"], "us-tv")
        XCTAssertEqual(query["GenreIds"], "g2")
        XCTAssertEqual(query["IncludeItemTypes"], "Series")
        XCTAssertEqual(query["StartIndex"], "20")
        XCTAssertEqual(query["EnableTotalRecordCount"], "true")
        XCTAssertEqual(query["userId"], "profile")
    }

    func testDiscoverSendsOnlyTheSelectedGenreAndWatchFilter() async throws {
        let fixture = stub(
            #"{"Items":[{"Id":"none","Name":"None"},{"Id":"scifi","Name":"Science Fiction"},{"Id":"scifi","Name":"Science Fiction"}]}"#,
            #"{"Items":[{"Id":"new","Name":"New Arrival","Type":"Movie"}]}"#,
            #"{"Items":[{"Id":"group","Name":"Classics","Type":"BoxSet"}]}"#
        )
        var library = Library(id: "movies", name: "Movies", kind: .movie, genreRequired: true)
        let genres = try await fixture.client.genres(in: library)
        XCTAssertEqual(genres.map(\.name), ["None", "Science Fiction"])
        library.genreID = genres[1].id
        library.unwatchedOnly = true
        let filtered = try await fixture.client.browse(library, offset: 0, limit: 20)
        XCTAssertEqual(filtered.items.first?.name, "New Arrival")
        XCTAssertEqual(fixture.calls[1].query["GenreIds"], "scifi")
        XCTAssertEqual(fixture.calls[1].query["Filters"], "IsUnplayed")
        let groups = Library(id: "groups", name: "Collections", kind: .collection, isCollectionView: true)
        let boxes = try await fixture.client.browse(groups, offset: 0, limit: 20)
        XCTAssertEqual(boxes.items.first?.kind, .collection)
        XCTAssertEqual(fixture.calls[2].query["IncludeItemTypes"], "BoxSet")
    }

    func testSearchDetailsAndPreviewAvoidPlaybackLookup() async throws {
        let fixture = stub(
            #"{"Items":[{"Id":"movie","Type":"Movie","Name":"Test"}]}"#,
            """
            {"Items":[{"Id":"movie","Type":"Movie","Name":"Test","ProductionYear":2025,"Overview":"Summary",
            "Genres":["Adventure"],"People":[{"Type":"Actor","Name":"Actor"},{"Type":"Writer","Name":"Author"}],
            "CommunityRating":8.4,"OfficialRating":"G","UserData":{"IsFavorite":true,"PlaybackPositionTicks":12500000},
            "RunTimeTicks":50000000,"RemoteTrailers":[{"Url":"file:///nope"},{"Url":"https://video.invalid/page"},
            {"Url":"https://video.invalid/demo.mp4"}]}]}
            """,
            #"{"Items":[]}"#
        )
        let short = try await fixture.client.search(" x ")
        XCTAssertTrue(short.isEmpty)
        let matches = try await fixture.client.search("  C++ & 音楽  ")
        XCTAssertEqual(matches.first?.id, "movie")
        let item = try await fixture.client.item(id: "movie")
        XCTAssertEqual(item.cast, ["Actor"])
        XCTAssertEqual(item.trailer?.lastPathComponent, "demo.mp4")
        XCTAssertTrue(item.favorite)
        XCTAssertEqual(item.fraction, 0.25)
        XCTAssertEqual(item.duration, 5)
        XCTAssertEqual(item.position, 1.25)
        XCTAssertEqual(item.rating, 8.4)
        XCTAssertEqual(fixture.calls[0].query["SearchTerm"], "C++ & 音楽")
        XCTAssertEqual(fixture.calls[1].path, "/path/jellyfin/Items")
        XCTAssertEqual(fixture.calls[1].query["Ids"], "movie")
        XCTAssertFalse(fixture.calls[1].query["Fields"]!.contains("MediaSources"))
        await expect(.unavailable) { try await fixture.client.item(id: "absent") }
    }

    func testSeriesEpisodeArtworkAndResumeRoutes() async throws {
        let fixture = stub(
            #"{"Items":[{"Id":"season","Type":"Season","Name":"Season 2","IndexNumber":2}]}"#,
            """
            {"Items":[{"Id":"ep","Type":"Episode","Name":"Example","SeriesId":"show","SeasonId":"season",
             "ParentIndexNumber":2,"IndexNumber":4,"SeriesName":"Example series","ImageTags":{"Primary":"still"},
             "SeriesPrimaryImageTag":"poster","ParentBackdropItemId":"show","ParentBackdropImageTags":["wide"]}]}
            """,
            "poster-data", "backdrop-data", "still-data", #"{"Items":[]}"#, #"{"Items":[]}"#, #"{"Items":[]}"#
        )
        let client = fixture.client
        let seasons = try await client.seasons(seriesID: "show")
        XCTAssertEqual(seasons.first?.seasonNumber, 2)
        let episodes = try await client.episodes(seriesID: "show", seasonID: "season")
        let episode = try XCTUnwrap(episodes.first)
        XCTAssertEqual(episode.episodeLabel, "S2 · E4")
        for kind in [ArtKind.poster, .backdrop, .thumbnail] {
            _ = try await client.artwork(for: episode, kind: kind, width: 720)
        }
        _ = try await client.resume()
        _ = try await client.nextUp(seriesID: "show")
        _ = try await client.similar(itemID: "show")
        let calls = fixture.calls
        XCTAssertEqual(calls.map(\.path), [
            "Shows/show/Seasons", "Shows/show/Episodes", "Items/show/Images/Primary",
            "Items/show/Images/Backdrop/0", "Items/ep/Images/Primary", "UserItems/Resume", "Shows/NextUp",
            "Items/show/Similar"
        ].map { "/path/jellyfin/" + $0 })
        XCTAssertEqual(calls[1].query["SeasonId"], "season")
        XCTAssertEqual(calls[2...4].compactMap { $0.query["tag"] }, ["poster", "wide", "still"])
        XCTAssertEqual(calls[3].query["maxWidth"], "720")
        XCTAssertEqual(calls[6].query["SeriesId"], "show")
    }

    func testLongSeasonAdvancesByRawRowsAndKeepsVirtualEpisodesInOrder() async throws {
        let first = (1...1_000).map { number in
            #"{"Id":"ep-\#(number)","Name":"Episode \#(number)","Type":"Episode","IndexNumber":\#(number)}"#
        }.joined(separator: ",")
        let fixture = stub(
            .init(200, #"{"Items":[\#(first)],"StartIndex":0,"TotalRecordCount":1004}"#),
            """
            {"StartIndex":1000,"TotalRecordCount":1004,"Items":[
                {"Id":"ep-1000","Name":"Duplicate","Type":"Episode"},
                {"Id":"folder","Name":"Extra","Type":"Folder"},
                {"Id":"ep-1001","Name":"Unaired","Type":"Episode","LocationType":"Virtual"}
            ]}
            """,
            """
            {"StartIndex":1003,"TotalRecordCount":1004,"Items":[
                {"Id":"ep-1002","Name":"Finale","Type":"Episode","LocationType":"FileSystem"}
            ]}
            """
        )
        let episodes = try await fixture.client.episodes(seriesID: "series", seasonID: "season")
        XCTAssertEqual(episodes.map(\.id), (1...1_002).map { "ep-\($0)" })
        XCTAssertEqual(episodes.suffix(3).map(\.name), ["Episode 1000", "Unaired", "Finale"])
        XCTAssertEqual(episodes.suffix(3).map(\.playable), [true, false, true])
        XCTAssertEqual(fixture.calls.compactMap { $0.query["StartIndex"] }, ["0", "1000", "1003"])
        for call in fixture.calls {
            XCTAssertEqual(call.path, "/path/jellyfin/Shows/series/Episodes")
            XCTAssertEqual(call.query["SeasonId"], "season")
            XCTAssertEqual(call.query["Limit"], "1000")
            XCTAssertEqual(call.query["EnableTotalRecordCount"], "true")
        }
    }

    func testSeasonPagingStopsOnEmptyOrRepeatedServerPage() async throws {
        let page: Fixture.Reply = #"{"Items":[{"Id":"x","Name":"One","Type":"Episode"}],"StartIndex":0,"TotalRecordCount":50}"#
        for next in [page, .init(200, #"{"Items":[],"StartIndex":1,"TotalRecordCount":50}"#)] {
            let fixture = stub(page, next)
            let episodes = try await fixture.client.episodes(seriesID: "show", seasonID: "season")
            XCTAssertEqual(episodes.map(\.id), ["x"])
            XCTAssertEqual(fixture.calls.count, 2)
        }
    }

    func testOwnAndInheritedLogoPreserveTransparentPNGAndSkipAbsentArtwork() async throws {
        // One fully transparent RGBA pixel. A re-encode or flattened alpha would change the bytes.
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        ))
        let fixture = stub(
            """
            {"Items":[
              {"Id":"a","Type":"Episode","Name":"A","ImageTags":{"Logo":"own"},
               "ParentLogoItemId":"series","ParentLogoImageTag":"inherited"},
              {"Id":"b","Type":"Episode","Name":"B","ParentLogoItemId":"series","ParentLogoImageTag":"inherited"},
              {"Id":"c","Type":"Episode","Name":"C"}
            ]}
            """,
            .init(png: png), .init(png: png)
        )
        let episodes = try await fixture.client.episodes(seriesID: "series", seasonID: "season")
        XCTAssertEqual(episodes.count, 3)
        for episode in episodes.prefix(2) {
            let logo = try await fixture.client.artwork(for: episode, kind: .logo, width: 600)
            XCTAssertEqual(logo, png)
        }
        let noLogo = try XCTUnwrap(episodes.last)
        await expect(.missingArt) { try await fixture.client.artwork(for: noLogo, kind: .logo, width: 600) }
        XCTAssertEqual(fixture.calls.dropFirst().map(\.path), [
            "/path/jellyfin/Items/a/Images/Logo", "/path/jellyfin/Items/series/Images/Logo"
        ])
        XCTAssertEqual(fixture.calls.dropFirst().compactMap { $0.query["tag"] }, ["own", "inherited"])
    }

    func testAlternateCatalogProviderIDsStayDistinctFromServerIDs() async throws {
        let fixture = stub(
            #"{"Items":[{"Id":"first","Type":"Movie","Name":"Example","ProviderIds":{"Imdb":"tt0000123"}}]}"#,
            #"{"Items":[{"Id":"second","Type":"Movie","Name":"Example","ProviderIds":{"Tmdb":"123"}}]}"#,
            """
            {"Items":[{"Id":"second","Type":"Movie","Name":"Example",
              "ProviderIds":{"Imdb":"tt0000123","Tmdb":"123","Tvdb":"456"}}]}
            """
        )
        let saved = try await fixture.client.favorites()
        let results = try await fixture.client.search("Example")
        let detailed = try await fixture.client.item(id: "second")
        XCTAssertEqual(saved.first?.imdbID, "tt0000123")
        XCTAssertNil(saved.first?.tmdbID)
        XCTAssertEqual(results.first?.tmdbID, "123")
        XCTAssertNil(results.first?.imdbID)
        XCTAssertEqual(detailed.imdbID, saved.first?.imdbID)
        XCTAssertEqual(detailed.tmdbID, results.first?.tmdbID)
        XCTAssertNotEqual(detailed.id, saved.first?.id)
        for call in fixture.calls {
            XCTAssertTrue(call.query["Fields"]?.split(separator: ",").contains("ProviderIds") == true)
        }
        XCTAssertTrue(fixture.calls.last?.query["Fields"]?.contains("RemoteTrailers") == true)
    }

    func testResumeUsesSavedPlayPercentageWhenCatalogOmitsRuntime() async throws {
        let fixture = stub(
            """
            {"Items":[{"Id":"unfinished","Type":"Movie","Name":"Example",
            "UserData":{"PlaybackPositionTicks":500000000,"PlayedPercentage":25}}]}
            """
        )
        let inProgress = try await fixture.client.resume()
        XCTAssertEqual(inProgress.first?.position, 50)
        XCTAssertEqual(inProgress.first?.duration, 200)
        XCTAssertEqual(inProgress.first?.fraction, 0.25)
    }

    func testFavoritesPaginationAndMutations() async throws {
        let fixture = stub(
            #"{"Items":[{"Id":"a","Name":"A","Type":"Movie"}],"TotalRecordCount":2}"#,
            #"{"Items":[{"Id":"b","Name":"B","Type":"Series"}],"TotalRecordCount":2}"#, .init(204), .init(204)
        )
        let favorites = try await fixture.client.favorites()
        XCTAssertEqual(favorites.map(\.id), ["a", "b"])
        try await fixture.client.setFavorite(itemID: "a", favorite: true)
        try await fixture.client.setFavorite(itemID: "b", favorite: false)
        XCTAssertEqual(fixture.calls[0].query["Filters"], "IsFavorite")
        XCTAssertEqual(fixture.calls[1].query["StartIndex"], "1")
        XCTAssertEqual(fixture.calls[2].path, "/path/jellyfin/UserFavoriteItems/a")
        XCTAssertEqual(fixture.calls[3].path, "/path/jellyfin/UserFavoriteItems/b")
        XCTAssertEqual(fixture.calls.map(\.method), ["GET", "GET", "POST", "DELETE"])
    }

    func testListThenResolveExactVersionAndFetchTokenFreeCaptions() async throws {
        let fixture = stub(
            """
            {"MediaSources":[
              {"Id":"film","Name":"Cinema","Path":"https://media.invalid/stream.m3u8?sig=sample",
               "Container":"mkv","aiostreams":{"id":"v1","resolution":"1080p","encode":"h264"}},
              {"Id":"v2","Path":"https://media.invalid/noextension","Container":"mkv"},
              {"Id":"v3","Type":"Placeholder","SupportsDirectPlay":true},
              {"Id":"v4","RequiredHttpHeaders":{"Referer":"example"}},
              {"Id":"v5","aiostreams":{"torrent":{}}},
              {"Id":"v6","Path":"http://insecure.invalid/clip"},
              {"Id":"v7","Name":"https://invalid.example/sensitive"}
            ]}
            """,
            """
            {"MediaSources":[{"Id":"v1","Path":"https://media.invalid/stream.m3u8?sig=sample",
            "RunTimeTicks":230000000,"MediaStreams":[
              {"Type":"Audio","Index":0},
              {"Type":"Subtitle","Index":2,"DeliveryMethod":"External","DisplayTitle":"English",
               "DeliveryUrl":"/Videos/film/v1/Subtitles/1000/0/Stream.srt?ApiKey=discard-me&PlaySessionId=ps"},
              {"Type":"Subtitle","Index":3,"IsExternal":true,"DeliveryUrl":"https://foreign.invalid/caption"},
              {"Type":"Subtitle","Index":4,"IsExternal":true,"Path":"/Videos/film/v2/Subtitles/1001/0/Stream.vtt"}
            ]}],"PlaySessionId":"ps"}
            """,
            "WEBVTT"
        )
        let versions = try await fixture.client.versions(itemID: "film", refresh: true)
        XCTAssertEqual(versions.map(\.id), ["v1", "v2", "v7"])
        XCTAssertEqual(versions.first?.container, "m3u8")
        XCTAssertTrue(versions[0].recommended)
        XCTAssertFalse(versions[1].recommended)
        XCTAssertFalse(versions[2].name.contains("https:"))
        let stream = try await fixture.client.resolve(itemID: "film", versionID: "v1")
        XCTAssertEqual(stream.url.absoluteString, "https://media.invalid/stream.m3u8?sig=sample")
        XCTAssertEqual(stream.playSessionID, "ps")
        XCTAssertEqual(stream.duration, 23)
        XCTAssertEqual(stream.subtitles.map(\.name), ["English"])
        let captions = try XCTUnwrap(stream.subtitles.first)
        XCTAssertFalse(captions.url.absoluteString.contains("ApiKey"))
        let data = try await fixture.client.subtitle(captions)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "WEBVTT")
        let calls = fixture.calls
        XCTAssertEqual(calls[0].path, "/path/jellyfin/Items/film/PlaybackInfo")
        XCTAssertEqual(calls[0].method, "POST")
        XCTAssertEqual(calls[0].query["userId"], "profile")
        XCTAssertTrue(calls[0].query["MediaSourceFields"]?.contains("aiostreams") == true)
        for key in ["AllVersions", "Fresh", "SkipSubtitles", "Refresh"] {
            XCTAssertEqual(calls[0].json[key] as? Bool, true)
        }
        XCTAssertNil(calls[0].json["EnableTorrents"])
        XCTAssertNil(calls[0].json["EnableRequiredHttpHeaders"])
        XCTAssertNil(calls[1].query["MediaSourceFields"])
        XCTAssertNil(calls[1].json["Fresh"])
        XCTAssertNil(calls[1].json["SkipSubtitles"])
        XCTAssertEqual(calls[1].json["IsPlayback"] as? Bool, true)
        let profile = try XCTUnwrap(calls[1].json["DeviceProfile"] as? [String: Any])
        let direct = try XCTUnwrap(profile["DirectPlayProfiles"] as? [[String: String]])
        let matroska = try XCTUnwrap(direct.first { $0["Container"] == "mkv" })
        XCTAssertEqual(matroska["Type"], "Video")
        XCTAssertTrue(matroska["VideoCodec"]?.split(separator: ",").contains("hevc") == true)
        let formats = try XCTUnwrap(profile["SubtitleProfiles"] as? [[String: String]])
        XCTAssertEqual(formats, [["Format": "vtt", "Method": "External"]])
        XCTAssertEqual(calls[1].json["MediaSourceId"] as? String, "v1")
        XCTAssertEqual(calls[2].path, "/path/jellyfin/Videos/film/v1/Subtitles/1000/0/Stream.vtt")
        XCTAssertEqual(calls[2].query, ["PlaySessionId": "ps"])
        XCTAssertTrue(calls[2].auth.contains("Token="))
    }

    func testMountedAndAbsoluteCaptionsUseProfileIndexAndWebVTT() async throws {
        let base = URL(string: "https://captions.invalid/path/jellyfin")!
        let fixture = stub(server: base,
            """
            {"MediaSources":[
              {"Id":"other","MediaStreams":[{"Type":"Subtitle","Index":1,"IsExternal":true}]},
              {"Id":"film","aiostreams":{"id":"chosen"},"DefaultSubtitleStreamIndex":"7",
               "Path":"https://video.invalid/clip.mp4","MediaStreams":[
                 null,
                 {"Type":"Subtitle","Index":1,"Language":["malformed"]},
                 {"Type":"Subtitle","Index":2,"Language":"eng","DeliveryMethod":"Embed"},
                 {"Type":"Subtitle","Index":6,"Language":"eng","DisplayTitle":"English, forced",
                  "IsDefault":true,"IsForced":true,"DeliveryMethod":"External",
                  "DeliveryUrl":"https://CAPTIONS.invalid:443/path/jellyfin/Videos/film/chosen/Subtitles/1000/0/Stream.ass?ApiKey=discard"},
                 {"Type":"subtitle","Index":"7","Language":"en-US","DisplayTitle":"English",
                  "IsDefault":false,"IsExternal":true,
                  "DeliveryURL":"/path/jellyfin/videos/film/chosen/subtitles/1001/stream.srt?api_key=discard"},
                 {"Type":"Subtitle","Index":8,"Language":"jpn","Title":"Signs & Songs","IsExternal":true,
                  "Path":"Videos/film/chosen/Subtitles/1002/0/Stream.WEBVTT"},
                 {"Type":"Subtitle","Index":9,"Language":"fra","IsExternal":true,
                  "DeliveryUrl":"https://external.invalid/captions",
                  "Path":"/Videos/film/chosen/Subtitles/1003/0/Stream.json"},
                 {"Type":"Subtitle","Index":10,"Language":"eng","IsExternal":true,
                  "Path":"/Videos/film/chosen/Subtitles/1001/0/Stream.vtt"}
               ]}],"PlaySessionId":"play"}
            """,
            "WEBVTT\n\n00:00.000 --> 00:03.000\nHello"
        )
        let resolved = try await fixture.client.resolve(itemID: "film", versionID: "chosen")
        let tracks = resolved.subtitles
        XCTAssertEqual(tracks.map(\.id), ["1000", "1001", "1002", "1003"])
        XCTAssertEqual(tracks.map(\.language), ["eng", "en-US", "jpn", "fra"])
        XCTAssertEqual(tracks.map(\.isForced), [true, false, true, false])
        XCTAssertEqual(tracks.map(\.isDefault), [false, true, false, false])
        XCTAssertTrue(tracks.allSatisfy { track in
            track.url.absoluteString.hasPrefix(base.absoluteString + "/Videos/film/chosen/Subtitles/") &&
            track.url.query == "PlaySessionId=play" && track.url.lastPathComponent == "Stream.vtt" &&
            track.format == "vtt"
        })
        let english = try XCTUnwrap(tracks.first { $0.isDefault })
        let data = try await fixture.client.subtitle(english)
        XCTAssertEqual(SubtitleTimeline(data: data)?.text(at: 1), "Hello")
        let request = try XCTUnwrap(fixture.calls.last)
        XCTAssertEqual(request.path, "/path/jellyfin/Videos/film/chosen/Subtitles/1001/Stream.vtt")
        XCTAssertEqual(request.query, ["PlaySessionId": "play"])
        XCTAssertTrue(request.auth.contains("Token="))
    }

    func testCaptionIndexesWithoutDeliveryURLAndCanonicalUUIDs() async throws {
        let fixture = stub(
            """
            {"MediaSources":[{"Id":"00000000-0000-4000-B000-000000000001","Path":"https://media.invalid/clip.mp4",
              "DefaultSubtitleStreamIndex":-1,"MediaStreams":[
               {"Type":"Subtitle","Index":3,"Language":"eng","IsExternal":true,"IsDefault":true},
               {"Type":"Subtitle","Index":4,"Language":"spa","DeliveryMethod":"External",
                "Path":"/Videos/0000000000004000b000000000000002/0000000000004000b000000000000001/Subtitles/1000/Stream.srt"},
               {"Type":"Subtitle","Index":5,"DeliveryMethod":"Embed"},
               {"Type":"Subtitle","Index":6,"IsExternal":true,"IsTextSubtitleStream":false},
               {"Type":"Subtitle","Index":7,"IsExternal":true,"IsExternalUrl":true},
               {"Type":"Subtitle","Index":-1,"IsExternal":true}
            ]}]}
            """
        )
        let stream = try await fixture.client.resolve(
            itemID: "00000000-0000-4000-B000-000000000002",
            versionID: "0000000000004000b000000000000001"
        )
        XCTAssertEqual(stream.subtitles.map(\.id), ["3", "1000"])
        XCTAssertEqual(stream.subtitles.map(\.isDefault), [true, false])
        let fallback = try XCTUnwrap(stream.subtitles.first)
        XCTAssertTrue(fallback.url.path.hasSuffix("/Subtitles/3/0/Stream.vtt"))
        XCTAssertNil(fallback.url.query)
    }

    func testCaptionRoutesRejectForeignOriginsMountsTraversalAndInjectedKeys() async throws {
        let base = URL(string: "https://guard.invalid/path/jellyfin")!
        let route = "/Videos/film/chosen/Subtitles/1000/0/Stream.vtt"
        let rejected = [
            "https://external.invalid/path/jellyfin" + route,
            "http://guard.invalid/path/jellyfin" + route,
            "//guard.invalid/path/jellyfin" + route,
            "https://guard.invalid:8443/path/jellyfin" + route,
            "https://guard.invalid/path/other" + route,
            "https://guard.invalid" + route,
            "/path/jellyfin/../other" + route,
            "/path/jellyfin/..%2fother" + route,
            "/path/jellyfin%2fVideos/film/chosen/Subtitles/1000/0/Stream.vtt",
            "/Videos/wrong/chosen/Subtitles/1000/0/Stream.vtt",
            "/Videos/film/wrong/Subtitles/1000/0/Stream.vtt",
            "/Videos/film/chosen/Subtitles/-1/0/Stream.vtt",
            "/Videos/film/chosen/Subtitles/1000/0/Stream.exe",
            route + "#fragment"
        ]
        let badTracks = rejected.enumerated().map { index, address -> [String: Any] in
            ["Index": index, "Type": "Subtitle", "IsExternal": true, "DeliveryUrl": address]
        }
        let response = try JSONSerialization.data(withJSONObject: [
            "MediaSources": [["Id": "chosen", "Path": "https://video.invalid/movie.mp4", "MediaStreams": badTracks]]
        ])
        let fixture = stub(server: base, .init(200, String(decoding: response, as: UTF8.self)))
        let resolved = try await fixture.client.resolve(itemID: "film", versionID: "chosen")
        XCTAssertTrue(resolved.subtitles.isEmpty)
        let injected = SubtitleTrack(
            id: "1000", name: "Track", url: URL(string: base.absoluteString + route + "?ApiKey=discard")!, format: "vtt"
        )
        await expect(.unsafeURL) { try await fixture.client.subtitle(injected) }
        XCTAssertEqual(fixture.calls.count, 1)
    }

    func testMissingPathUsesPlaySessionAndRejectsStaleUnsafeOrUnavailableVersions() async throws {
        let fixture = stub(
            #"{"MediaSources":[{"Id":"v"}],"PlaySessionId":"ps"}"#,
            #"{"MediaSources":[{"Id":"other"}]}"#,
            #"{"MediaSources":[{"Id":"v","Path":"https://media.invalid/stream?key=fixture%2Bonly%25%3D"}]}"#,
            #"{"MediaSources":[{"Id":"v","Path":"file:///tmp/example"}]}"#,
            #"{"MediaSources":[{"Id":"v","Type":"Placeholder"}]}"#,
            #"{"ErrorCode":"NoCompatibleStream","MediaSources":[{"Id":"v"}]}"#
        )
        let stream = try await fixture.client.resolve(itemID: "film", versionID: "v")
        XCTAssertEqual(stream.url.path, "/path/jellyfin/Videos/film/stream")
        XCTAssertTrue(stream.url.absoluteString.contains("PlaySessionId=ps"))
        XCTAssertTrue(stream.url.absoluteString.contains("MediaSourceId=v"))
        XCTAssertFalse(stream.url.absoluteString.contains("ApiKey"))
        for error in [ServiceError.noStream, .unsafeURL, .unsafeURL, .unsupported] {
            await expect(error) { try await fixture.client.resolve(itemID: "film", versionID: "v") }
        }
        await expect(.noStream) { try await fixture.client.versions(itemID: "film", refresh: false) }
        let spoofed = SubtitleTrack(
            id: "1", name: "Track",
            url: URL(string: "https://other.invalid/path/jellyfin/Videos/film/v/Subtitles/1/0/Stream.vtt")!,
            format: "vtt"
        )
        await expect(.unsafeURL) { try await fixture.client.subtitle(spoofed) }
    }

    func testPlaybackReportsInJellyfinTicksAndUsesMeasuredEnd() async throws {
        let fixture = stub(.init(204), .init(204), .init(204))
        var update = PlaybackUpdate(
            event: .started, itemID: "film", sourceID: "source", playSessionID: "play",
            position: 0, duration: .nan, paused: false
        )
        try await fixture.client.report(update)
        update.event = .progress
        update.position = 2.5
        update.duration = 11
        update.paused = true
        update.reason = .pause
        try await fixture.client.report(update)
        update.event = .stopped
        update.finished = true
        try await fixture.client.report(update)
        let calls = fixture.calls
        XCTAssertEqual(calls.map(\.path), ["", "/Progress", "/Stopped"].map { "/path/jellyfin/Sessions/Playing" + $0 })
        XCTAssertNil(calls[0].json["RunTimeTicks"])
        XCTAssertEqual(calls[1].json["EventName"] as? String, "Pause")
        XCTAssertEqual(calls[1].json["PositionTicks"] as? Int, 25_000_000)
        XCTAssertEqual(calls[2].json["RunTimeTicks"] as? Int, 110_000_000)
        XCTAssertEqual(calls[2].json["PositionTicks"] as? Int, 110_000_000)
        XCTAssertEqual(calls[2].json["PlaySessionId"] as? String, "play")
        XCTAssertEqual(calls[2].json["MediaSourceId"] as? String, "source")
        XCTAssertNil(calls[2].json["EventName"])
    }

    func testOnlyAnonymousHTTPSArtworkRedirectsAreAllowed() throws {
        let fixture = stub()
        let task = fixture.transport.dataTask(with: fixture.server)
        defer { task.cancel() }
        let original = HTTPURLResponse(url: fixture.server, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let destination = URL(string: "https://cdn.invalid/poster")!
        var redirect = URLRequest(url: destination)
        redirect.httpMethod = "POST"
        redirect.httpBody = Data("test".utf8)
        redirect.setValue("synthetic", forHTTPHeaderField: "Authorization")
        redirect.setValue("synthetic", forHTTPHeaderField: "Cookie")
        func follow(_ artwork: Bool) -> URLRequest? {
            var result: URLRequest?
            RedirectPolicy(artwork: artwork).urlSession(
                fixture.transport, task: task, willPerformHTTPRedirection: original, newRequest: redirect
            ) { result = $0 }
            return result
        }
        XCTAssertNil(follow(false))
        let anonymous = try XCTUnwrap(follow(true))
        XCTAssertEqual(anonymous.url, destination)
        XCTAssertEqual(anonymous.httpMethod, "GET")
        XCTAssertNil(anonymous.httpBody)
        XCTAssertNil(anonymous.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(anonymous.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(anonymous.httpShouldHandleCookies)
        redirect.url = URL(string: "http://cdn.invalid/poster")!
        XCTAssertNil(follow(true))
    }
}

extension NetworkTests {
    func testAdditionalViewerIgnoresEvenUnsolicitedServerActivityAndInferredRuntime() async throws {
        let fixture = stub("""
        {"Items":[{"Id":"movie","Type":"Movie","Name":"A film","UserData":{
            "PlaybackPositionTicks":80000000,"PlayedPercentage":50,"Played":true,"IsFavorite":true}}]}
        """)
        let local = JellyfinClient(server: fixture.server, deviceID: fixture.session.deviceID, session: fixture.session,
                                   urlSession: fixture.transport, includeServerActivity: false)
        let result = try await local.item(id: "movie")
        XCTAssertEqual(fixture.calls.first?.query["EnableUserData"], "false")
        XCTAssertEqual(result.duration, 0)
        XCTAssertEqual(result.position, 0)
        XCTAssertFalse(result.played)
        XCTAssertFalse(result.favorite)
    }
}
