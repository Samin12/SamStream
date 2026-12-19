// SPDX-License-Identifier: AGPL-3.0-only
#if os(macOS)
import AVFoundation
import XCTest
@testable import SamStreamCore

final class NativePlaybackTests: XCTestCase {
    func testBundledVersionsHavePlayableVideoAndAudio() async throws {
        let demo = DemoService()
        let libraries = await demo.libraries()
        let movies = try XCTUnwrap(libraries.first { $0.kind == .movie })
        let titles = try await demo.browse(movies, offset: 0, limit: 100).items
        XCTAssertFalse(titles.isEmpty)
        for title in titles {
            // These are the direct AVPlayer controls. The app's Matroska route
            // has separate integration coverage for the embedded tracks.
            let versions = try await demo.versions(itemID: title.id, refresh: false)
                .filter { $0.container == "mp4" }
            XCTAssertEqual(Set(versions.map(\.id)), ["hd", "sd"], title.name)
            for version in versions {
                let stream = try await demo.resolve(itemID: title.id, versionID: version.id)
                guard stream.url.isFileURL else { return XCTFail("Only bundled samples may play in tests") }
                XCTAssertEqual(stream.url.pathExtension, "mp4")
                let asset = AVURLAsset(url: stream.url)
                let (playable, duration) = try await asset.load(.isPlayable, .duration)
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                let track = try XCTUnwrap(video.first)
                let size = try await track.load(.naturalSize)
                let label = "\(title.name) \(version.id)"
                XCTAssertTrue(playable, label)
                XCTAssertEqual(duration.seconds, title.duration, accuracy: 0.15, label)
                XCTAssertEqual(size.height, version.id == "hd" ? 720 : 360, label)
                XCTAssertFalse(audio.isEmpty, label)
            }
        }
    }

    @MainActor
    func testAVPlayerDecodesRealFramesPausesSeeksAndResumes() async throws {
        let demo = DemoService()
        let movie = try await demo.resolve(itemID: "disk", versionID: "hd")
        let episode = try await demo.resolve(itemID: "worlds-s1-e1", versionID: "sd")
        try await exercisePlayback(of: movie, height: 720)
        try await exercisePlayback(of: episode, height: 360)
    }

    @MainActor
    private func exercisePlayback(of stream: ResolvedStream, height: Int) async throws {
        guard stream.url.isFileURL else { return XCTFail("Only bundled samples may play in tests") }
        let item = AVPlayerItem(url: stream.url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            item.remove(output)
        }

        // A ready item and a ticking clock alone don't prove that any video was decoded.
        player.play()
        let first = try await decodedFrame(player, output, height: height, after: 0.1)
        let next = try await decodedFrame(player, output, height: height, after: first + 0.4)
        XCTAssertGreaterThan(next, first)
        player.pause()
        let paused = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(player.currentTime().seconds, paused, accuracy: 0.05)

        let target = CMTime(seconds: stream.duration / 2, preferredTimescale: 600)
        let didSeek = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(didSeek)
        XCTAssertEqual(player.currentTime().seconds, target.seconds, accuracy: 0.1)
        player.play()
        let resumed = try await decodedFrame(player, output, height: height, after: target.seconds + 0.4)
        XCTAssertGreaterThan(resumed, next)
        XCTAssertEqual(player.timeControlStatus, .playing)
    }

    @MainActor
    private func decodedFrame(
        _ player: AVPlayer, _ output: AVPlayerItemVideoOutput, height: Int, after seconds: Double
    ) async throws -> Double {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let error = player.currentItem?.error ?? player.error { throw error }
            let time = player.currentTime()
            var display = CMTime.invalid
            if time.seconds >= seconds, output.hasNewPixelBuffer(forItemTime: time),
               let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &display),
               display.seconds >= seconds {
                XCTAssertEqual(CVPixelBufferGetWidth(pixels), height * 16 / 9)
                XCTAssertEqual(CVPixelBufferGetHeight(pixels), height)
                return display.seconds
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw PlaybackFailure.decodingTimedOut(seconds)
    }

    private enum PlaybackFailure: Error {
        case decodingTimedOut(Double)
    }
}
#endif
