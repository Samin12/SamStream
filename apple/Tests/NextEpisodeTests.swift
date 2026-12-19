// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

final class NextEpisodeTests: XCTestCase {
    func testDemoFollowsTheCurrentEpisodeBeforeStopHasSynced() async throws {
        let service = DemoService()
        let first = try await service.item(id: "worlds-s1-e1")
        let second = try await NextEpisode.after(first, service: service)
        XCTAssertEqual(second?.id, "worlds-s1-e2")
        let third = try await NextEpisode.after(XCTUnwrap(second), service: service)
        XCTAssertEqual(third?.id, "worlds-s2-e1")
        let finale = try await NextEpisode.after(XCTUnwrap(third), service: service)
        XCTAssertEqual(finale?.id, "worlds-s2-e2")
        let end = try await NextEpisode.after(XCTUnwrap(finale), service: service)
        XCTAssertNil(end)
        let stale = await service.nextUp(seriesID: "worlds")
        XCTAssertEqual(stale.first?.id, first.id)
    }

    func testSameSeasonUsesOneRequestAndSkipsDuplicatesAndVirtualEpisodes() async throws {
        let first = episode(1, 1)
        var next = episode(1, 3)
        next.played = true // A rewatch should still follow the story in order.
        let service = EpisodeFixture(pages: [
            "s1": [episode(1, 4), first, first, episode(1, 1, id: "other-id"),
                   episode(1, 2, virtual: true), next]
        ])
        let result = try await NextEpisode.after(first, service: service)
        XCTAssertEqual(result, next)
        let requests = await service.requests
        XCTAssertEqual(requests, ["s1"])
    }

    func testCrossSeasonSkipsMissingVirtualAndSpecialSeasonsWithoutRepeatingRequests() async throws {
        let last = episode(1, 4)
        var missing = season(3)
        missing.isVirtual = true
        let service = EpisodeFixture(
            seasons: [season(0), season(8), season(5), season(2), season(1), missing, season(2), season(4), season(6)],
            pages: ["s1": [last], "s4": [], "s5": [episode(5, 1, virtual: true)],
                    "s6": [episode(6, 3), episode(6, 1, virtual: true), episode(6, 2)]],
            failures: ["s2": .http(404)]
        )
        let result = try await NextEpisode.after(last, service: service)
        XCTAssertEqual(result, episode(6, 2))
        let requests = await service.requests
        XCTAssertEqual(requests, ["s1", "seasons", "s2", "s4", "s5", "s6"])
    }

    func testChangedSeasonAndEpisodeIDsRecoverByNumber() async throws {
        var current = episode(3, 2, id: "old-episode")
        current.seasonID = "old-season"
        let service = EpisodeFixture(
            seasons: [season(2), season(3)],
            pages: ["s3": [episode(3, 1), episode(3, 2), episode(3, 3)]],
            failures: ["old-season": .unavailable]
        )
        let result = try await NextEpisode.after(current, service: service)
        XCTAssertEqual(result, episode(3, 3))
        let requests = await service.requests
        XCTAssertEqual(requests, ["old-season", "seasons", "s3"])
    }

    func testAbsentSeasonIDUsesSeasonNumber() async throws {
        var current = episode(2, 1)
        current.seasonID = nil
        let service = EpisodeFixture(seasons: [season(2)], pages: ["s2": [current, episode(2, 2)]])
        let result = try await NextEpisode.after(current, service: service)
        XCTAssertEqual(result, episode(2, 2))
        let requests = await service.requests
        XCTAssertEqual(requests, ["seasons", "s2"])
    }

    func testRejectsWrongSeriesAndUnrelatedItemsEvenWhenNumbersMatch() async throws {
        let current = episode(1, 1)
        var foreign = episode(1, 2)
        foreign.seriesID = "another-show"
        var movie = episode(1, 2, id: "movie")
        movie.kind = .movie
        var otherSeason = season(2)
        otherSeason.seriesID = "another-show"
        let service = EpisodeFixture(
            seasons: [season(1), otherSeason],
            pages: ["s1": [current, foreign, movie, episode(2, 2)], "s2": [episode(2, 1)]]
        )
        let result = try await NextEpisode.after(current, service: service)
        XCTAssertNil(result)
        let requests = await service.requests
        XCTAssertEqual(requests, ["s1", "seasons"])
    }

    func testAbsentAnchorCannotJumpToAnotherSeason() async throws {
        var foreign = episode(1, 2)
        foreign.seriesID = "another-show"
        let service = EpisodeFixture(
            seasons: [season(1), season(2)],
            pages: ["s1": [episode(1, 1), foreign, episode(1, 3)], "s2": [episode(2, 1)]]
        )
        let result = try await NextEpisode.after(episode(1, 2), service: service)
        XCTAssertNil(result)
        let requests = await service.requests
        XCTAssertEqual(requests, ["s1", "seasons"])
    }

    func testSpecialsStaySeparateFromTheRegularRun() async throws {
        let service = EpisodeFixture(
            seasons: [season(0), season(1)],
            pages: ["s0": [episode(0, 1), episode(0, 2)], "s1": [episode(1, 1)]]
        )
        let special = try await NextEpisode.after(episode(0, 1), service: service)
        XCTAssertEqual(special, episode(0, 2))
        let end = try await NextEpisode.after(episode(0, 2), service: service)
        XCTAssertNil(end)
        let requests = await service.requests
        XCTAssertEqual(requests, ["s0", "s0"])
    }

    func testUnnumberedEpisodesFollowServerOrderByID() async throws {
        var a = episode(2, 1)
        var b = episode(2, 2)
        a.episodeNumber = nil
        b.episodeNumber = nil
        let service = EpisodeFixture(pages: ["s2": [a, b]])
        let result = try await NextEpisode.after(a, service: service)
        XCTAssertEqual(result, b)
    }

    func testMixedNumberingNeverWalksBackwardOrReplaysTheCurrentSlot() async throws {
        let current = episode(2, 3)
        var unnumbered = episode(2, 4)
        unnumbered.episodeNumber = nil
        let service = EpisodeFixture(pages: [
            "s2": [current, episode(2, 1), episode(2, 3, id: "duplicate"), unnumbered]
        ])
        let result = try await NextEpisode.after(current, service: service)
        XCTAssertEqual(result, unnumbered)
    }

    func testNonEpisodesAndInsufficientIdentifiersMakeNoRequests() async throws {
        var missingSeries = episode(1, 1)
        missingSeries.seriesID = nil
        var missingSeason = episode(1, 1)
        missingSeason.seasonID = nil
        missingSeason.seasonNumber = nil
        let service = EpisodeFixture()
        for current in [MediaItem(id: "film", name: "Film", kind: .movie), season(1),
                        missingSeries, missingSeason, episode(1, 2, virtual: true)] {
            let result = try await NextEpisode.after(current, service: service)
            XCTAssertNil(result)
        }
        let requests = await service.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testConnectionFailureNeverSkipsToAnotherSeason() async throws {
        let service = EpisodeFixture(seasons: [season(2)], failures: ["s1": .offline])
        do {
            _ = try await NextEpisode.after(episode(1, 1), service: service)
            XCTFail("Expected a retryable connection error")
        } catch let error as ServiceError {
            XCTAssertEqual(error, .offline)
        }
        let requests = await service.requests
        XCTAssertEqual(requests, ["s1"])
    }

    private func season(_ number: Int) -> MediaItem {
        MediaItem(id: "s\(number)", name: "Season", kind: .season, seriesID: "show", seasonNumber: number)
    }

    private func episode(_ season: Int, _ slot: Int, id: String? = nil, virtual: Bool = false) -> MediaItem {
        MediaItem(id: id ?? "s\(season)e\(slot)", name: "Episode", kind: .episode,
                  seriesID: "show", seasonID: "s\(season)", seasonNumber: season,
                  episodeNumber: slot, isVirtual: virtual)
    }
}

private actor EpisodeFixture: MediaService {
    let list: [MediaItem]
    let pages: [String: [MediaItem]]
    let failures: [String: ServiceError]
    private(set) var requests: [String] = []

    init(seasons: [MediaItem] = [], pages: [String: [MediaItem]] = [:], failures: [String: ServiceError] = [:]) {
        list = seasons
        self.pages = pages
        self.failures = failures
    }

    func seasons(seriesID: String) -> [MediaItem] {
        XCTAssertEqual(seriesID, "show")
        requests.append("seasons")
        return list
    }

    func episodes(seriesID: String, seasonID: String) throws -> [MediaItem] {
        XCTAssertEqual(seriesID, "show")
        requests.append(seasonID)
        if let failure = failures[seasonID] { throw failure }
        return try XCTUnwrap(pages[seasonID], "Unexpected request for \(seasonID)")
    }

    func nextUp(seriesID: String?) throws -> [MediaItem] {
        XCTFail("Next Up depends on delayed watch progress")
        throw ServiceError.unavailable
    }

    func libraries() throws -> [Library] { throw ServiceError.unavailable }
    func browse(_ library: Library, offset: Int, limit: Int) throws -> MediaPage { throw ServiceError.unavailable }
    func resume() throws -> [MediaItem] { throw ServiceError.unavailable }
    func favorites() throws -> [MediaItem] { throw ServiceError.unavailable }
    func setFavorite(itemID: String, favorite: Bool) throws { throw ServiceError.unavailable }
    func search(_ term: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func item(id: String) throws -> MediaItem { throw ServiceError.unavailable }
    func similar(itemID: String) throws -> [MediaItem] { throw ServiceError.unavailable }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data { throw ServiceError.missingArt }
    func versions(itemID: String, refresh: Bool) throws -> [MediaVersion] { throw ServiceError.noStream }
    func resolve(itemID: String, versionID: String) throws -> ResolvedStream { throw ServiceError.noStream }
    func subtitle(_ track: SubtitleTrack) throws -> Data { throw ServiceError.unavailable }
    func report(_ update: PlaybackUpdate) throws { throw ServiceError.unavailable }
}
