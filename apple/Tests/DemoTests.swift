// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import ImageIO
import XCTest
@testable import SamStreamCore

final class DemoTests: XCTestCase {
    func testBrowsePaginatesAndSearchRanksTitlesFirst() async throws {
        let demo = DemoService()
        let libraries = await demo.libraries()
        let movies = try XCTUnwrap(libraries.first { $0.kind == .movie })
        let first = try await demo.browse(movies, offset: 0, limit: 3)
        let offset = try XCTUnwrap(first.nextOffset)
        let second = try await demo.browse(movies, offset: offset, limit: .max)
        let all = try await demo.browse(movies, offset: 0, limit: .max)
        XCTAssertEqual(first.items.count, 3)
        XCTAssertNil(second.nextOffset)
        XCTAssertEqual(first.items + second.items, all.items)
        XCTAssertTrue(all.items.allSatisfy { $0.kind == .movie })
        let beyondEnd = try await demo.browse(movies, offset: .max, limit: 3)
        XCTAssertTrue(beyondEnd.items.isEmpty)
        XCTAssertNil(beyondEnd.nextOffset)

        let results = await demo.search("  eArTH  ")
        XCTAssertEqual(results.prefix(2).map(\.name), ["Earthbound", "Earthrise"])
        let bySubject = await demo.search("black holes")
        XCTAssertEqual(bySubject.first?.name, "Lightfall")
        let empty = await demo.search(" ")
        XCTAssertTrue(empty.isEmpty)
    }

    func testEveryTitleHasLocalArtPreviewAndCaptions() async throws {
        let demo = DemoService()
        var posterData = Set<Data>()
        var backdropData = Set<Data>()
        let libraries = await demo.libraries()
        for library in libraries {
            let titles = try await demo.browse(library, offset: 0, limit: .max).items
            XCTAssertFalse(titles.isEmpty)
            for title in titles {
                let poster = try await demo.artwork(for: title, kind: .poster, width: 320)
                let backdrop = try await demo.artwork(for: title, kind: .backdrop, width: 1280)
                XCTAssertTrue(posterData.insert(poster).inserted)
                XCTAssertTrue(backdropData.insert(backdrop).inserted)
                try checkArt(poster, ratio: 2.0 / 3)
                try checkArt(backdrop, ratio: 16.0 / 9)
                let preview = try XCTUnwrap(title.trailer)
                XCTAssertTrue(preview.isFileURL)
                XCTAssertTrue(FileManager.default.fileExists(atPath: preview.path))
                if title.kind == .movie {
                    try await checkClip(title, demo: demo)
                } else {
                    let seasons = await demo.seasons(seriesID: title.id)
                    XCTAssertFalse(seasons.isEmpty)
                    for season in seasons {
                        let episodes = await demo.episodes(seriesID: title.id, seasonID: season.id)
                        XCTAssertFalse(episodes.isEmpty)
                        for episode in episodes {
                            XCTAssertEqual(episode.seriesID, title.id)
                            XCTAssertEqual(episode.seasonID, season.id)
                            try await checkClip(episode, demo: demo)
                        }
                    }
                }
            }
        }
    }

    private func checkArt(_ data: Data, ratio: Double) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(Double(image.width) / Double(image.height), ratio, accuracy: 0.005)
    }

    private func checkClip(_ video: MediaItem, demo: DemoService) async throws {
        let versions = try await demo.versions(itemID: video.id, refresh: true)
        XCTAssertEqual(versions.filter(\.recommended).count, 1)
        var urls = Set<URL>()
        for version in versions {
            let stream = try await demo.resolve(itemID: video.id, versionID: version.id)
            XCTAssertTrue(stream.url.isFileURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: stream.url.path))
            XCTAssertTrue(urls.insert(stream.url).inserted)
            XCTAssertEqual(stream.duration, video.duration)
            XCTAssertEqual(stream.url.pathExtension, version.container)
            if version.container == "mkv" {
                XCTAssertTrue(stream.subtitles.isEmpty, "Matroska must use only the embedded tracks")
                continue
            }
            let track = try XCTUnwrap(stream.subtitles.first)
            XCTAssertTrue(track.url.isFileURL)
            let data = try await demo.subtitle(track)
            let timeline = try XCTUnwrap(SubtitleTimeline(data: data))
            XCTAssertNotNil(timeline.text(at: 1))
            XCTAssertNil(timeline.text(at: video.duration))
        }
    }

    func testOptionalMatroskaVersionsHaveEmbeddedCaptionsAndKeepMP4First() async throws {
        let demo = DemoService()
        for (id, codecs) in [
            ("moon", ["V_MPEG4/ISO/AVC", "A_AAC", "S_TEXT/UTF8", "S_TEXT/ASS"]),
            ("rising", ["V_MPEGH/ISO/HEVC", "A_AC3", "S_TEXT/ASS"])
        ] {
            let versions = try await demo.versions(itemID: id, refresh: false)
            XCTAssertEqual(versions.map(\.id), ["hd", "sd", "mkv"])
            XCTAssertEqual(versions.filter(\.recommended).map(\.id), ["hd"])
            let mkv = try XCTUnwrap(versions.last)
            XCTAssertEqual(mkv.container, "mkv")
            XCTAssertEqual(mkv.quality, "720p")
            XCTAssertTrue(mkv.name.contains("MKV"))
            let stream = try await demo.resolve(itemID: id, versionID: mkv.id)
            XCTAssertTrue(stream.url.isFileURL)
            XCTAssertEqual(stream.url.lastPathComponent, "demo-\(id)-mkv.mkv")
            XCTAssertEqual(stream.sourceID, mkv.id)
            XCTAssertTrue(stream.subtitles.isEmpty)
            // Check the bundled file's EBML signature and Matroska codec IDs.
            // This guards against accidental MP4 substitution without a decoder.
            let header = try Data(contentsOf: stream.url, options: .mappedIfSafe).prefix(16_384)
            XCTAssertTrue(header.starts(with: [0x1A, 0x45, 0xDF, 0xA3]))
            for token in ["matroska"] + codecs {
                XCTAssertNotNil(header.range(of: Data(token.utf8)), "\(id) missing \(token)")
            }
        }
        do {
            _ = try await demo.resolve(itemID: "disk", versionID: "mkv")
            XCTFail("Matroska is unavailable on titles without a matching sample")
        } catch let error as ServiceError {
            XCTAssertEqual(error, .noStream)
        }
    }

    func testFavoritesAreLocalToTheDemoSession() async throws {
        let demo = DemoService()
        let title = try await demo.item(id: "disk")
        XCTAssertFalse(title.favorite)
        try await demo.setFavorite(itemID: title.id, favorite: true)
        let saved = await demo.favorites()
        XCTAssertTrue(saved.contains { $0.id == title.id })
        let updated = await demo.search(title.name)
        XCTAssertEqual(updated.first?.favorite, true)
        let fresh = try await DemoService().item(id: title.id)
        XCTAssertFalse(fresh.favorite)
        try await demo.setFavorite(itemID: title.id, favorite: false)
        let final = await demo.favorites()
        XCTAssertFalse(final.contains { $0.id == title.id })
    }

    func testPlaybackHistoryAndCrossSeasonNextUp() async throws {
        let demo = DemoService()
        var update = PlaybackUpdate(event: .stopped, itemID: "worlds-s1-e1", sourceID: "hd",
                                    playSessionID: "sample", position: 12, duration: 30, paused: true)
        try await demo.report(update)
        let resumed = await demo.resume()
        XCTAssertEqual(resumed.first?.id, update.itemID)
        XCTAssertEqual(resumed.first?.position, 12)
        let movie = try await demo.item(id: "moon")
        XCTAssertEqual(movie.position, 0, "Episodes have progress independent of the film")
        update.finished = true
        try await demo.report(update)
        let after = await demo.resume()
        XCTAssertFalse(after.contains { $0.id == update.itemID })
        let next = await demo.nextUp(seriesID: "worlds")
        XCTAssertEqual(next.first?.id, "worlds-s1-e2")
        update.itemID = "worlds-s1-e2"
        try await demo.report(update)
        let followingSeason = await demo.nextUp(seriesID: nil)
        XCTAssertEqual(followingSeason.first?.id, "worlds-s2-e1")
    }

    func testFixturesRejectUnrecognizedResources() async throws {
        let demo = DemoService()
        do {
            _ = try await demo.resolve(itemID: "disk", versionID: "../other")
            XCTFail("Unexpected version")
        } catch let error as ServiceError {
            XCTAssertEqual(error, .noStream)
        }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/fake.vtt"))
        let track = SubtitleTrack(id: "disk", name: "Notes", url: url, format: "vtt")
        do {
            _ = try await demo.subtitle(track)
            XCTFail("Unexpected subtitle URL")
        } catch let error as ServiceError {
            XCTAssertEqual(error, .unsafeURL)
        }
    }
}
