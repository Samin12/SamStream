// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(VLCKit)
import SwiftUI
import XCTest
#if os(iOS)
import UIKit
#else
import AppKit
#endif
@testable import SamStream

/// Exercise the app's actual decoder and drawable. A ticking clock alone can
/// indicate audio-only playback, so the frame count must advance as well.
final class MatroskaHostTests: XCTestCase {
    @MainActor func testAVCAACWithEmbeddedSubRipAndASS() async throws {
        try await exercise(itemID: "moon", subtitleCount: 2)
    }

    @MainActor func testHEVCMain10AC3WithEmbeddedASS() async throws {
        try await exercise(itemID: "rising", subtitleCount: 1)
    }

    @MainActor private func exercise(itemID: String, subtitleCount: Int) async throws {
        let service = DemoService()
        let item = try await service.item(id: itemID)
        let controller = PlaybackController(
            request: PlaybackRequest(item: item, chooseVersion: true), service: service, initiallyMuted: true
        )
        var detach: (@MainActor () -> Void)?
        defer {
            controller.disappeared()
            detach?()
        }
        controller.open()
        try await wait(for: "version picker", on: controller) { controller.stage == .choosing }
        XCTAssertNil(controller.player)
        XCTAssertNil(controller.matroska)
        let version = try XCTUnwrap(controller.versions.first { $0.id == "mkv" })
        controller.choose(version)
        try await wait(for: "Matroska decoder", on: controller) { controller.matroska != nil }
        let engine = try XCTUnwrap(controller.matroska)
        detach = try attachSurface(to: engine)
        try await wait(for: "video, audio and automatic embedded captions", on: controller) {
            controller.stage == .watching && controller.playing && controller.position > 0.45 &&
                engine.renderedFrames > 0 && !engine.audioChoices.isEmpty &&
                controller.choices.count >= subtitleCount && controller.selectedTrack?.hasPrefix("av:") == true &&
                engine.selectedSubtitleIndex != nil
        }
        XCTAssertNil(controller.player)
        XCTAssertEqual(controller.selected?.id, version.id)
        XCTAssertTrue(controller.tracks.isEmpty, "This fixture has no external caption file.")
        XCTAssertFalse(controller.captionsUnavailable)
        XCTAssertEqual(engine.audioChoices.count, 1)
        let embedded = controller.choices.filter { $0.id.hasPrefix("av:") }
        XCTAssertEqual(embedded.count, subtitleCount)
        let automatic = try XCTUnwrap(embedded.first { $0.id == controller.selectedTrack })
        let originalIndex = try XCTUnwrap(engine.selectedSubtitleIndex)

        controller.selectCaption(nil)
        try await wait(for: "captions off", on: controller) {
            controller.selectedTrack == nil && engine.selectedSubtitleIndex == nil
        }
        let choice = embedded.first { $0.id != automatic.id } ?? automatic
        controller.selectCaption(choice)
        try await wait(for: "embedded caption selection", on: controller) {
            controller.selectedTrack == choice.id && engine.selectedSubtitleIndex != nil
        }
        if choice != automatic {
            XCTAssertNotEqual(engine.selectedSubtitleIndex, originalIndex)
        } else {
            XCTAssertEqual(engine.selectedSubtitleIndex, originalIndex)
        }

        // Choose a target that ordinary playback can't reach before the
        // deadline. Require progress past it, beyond an optimistic UI update.
        let destination = controller.position < 4 ? 8.0 : 1.0
        controller.seek(to: destination)
        try await wait(for: "seek", on: controller, timeout: .seconds(4)) {
            let elapsed = controller.position - destination
            return controller.playing && (0.1...3.0).contains(elapsed)
        }
        controller.toggle()
        try await wait(for: "pause", on: controller) { !controller.playing }
        let paused = controller.position
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(controller.playing)
        XCTAssertEqual(controller.position, paused, accuracy: 0.35)
        let frameCount = engine.renderedFrames
        controller.toggle()
        try await wait(for: "more decoded frames after resuming", on: controller) {
            controller.playing && controller.position > paused + 0.3 && engine.renderedFrames > frameCount
        }
        let lastPosition = controller.position
        var closed = false
        controller.close { closed = true }
        try await wait(for: "stop and sync", on: controller) { closed }
        XCTAssertNil(controller.matroska)
        XCTAssertFalse(controller.syncProblem)
        let history = await service.resume()
        let saved = try XCTUnwrap(history.first)
        XCTAssertEqual(saved.id, item.id)
        XCTAssertEqual(saved.position, lastPosition, accuracy: 1)
    }

    /// Use a separate non-interactive test window. No foreground activation,
    /// key-window change or replacement of the host app's content is needed.
    @MainActor private func attachSurface(to engine: MatroskaEngine) throws -> @MainActor () -> Void {
        let surface = MatroskaSurface(engine: engine).frame(width: 320, height: 180)
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let host = UIHostingController(rootView: surface)
        let window = UIWindow(windowScene: scene)
        window.isUserInteractionEnabled = false
        window.backgroundColor = .clear
        window.rootViewController = host
        host.view.backgroundColor = .clear
        window.isHidden = false
        host.view.layoutIfNeeded()
        return {
            window.isHidden = true
            window.rootViewController = nil
        }
        #else
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let rect = CGRect(origin: origin, size: CGSize(width: 320, height: 180))
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.contentView = NSHostingView(rootView: surface)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        #endif
    }

    @MainActor func testAutomaticMKVResumesAndReportsOnlyAfterVideoThenFinishes() async throws {
        let media = try await DemoService().resolve(itemID: "moon", versionID: "mkv")
        try await checkOneTapPlayback(media)
    }

    @MainActor func testOptInHTTPSMatroskaSample() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SAMSTREAM_TEST_HTTPS"] == "1",
                          "Set TEST_RUNNER_SAMSTREAM_TEST_HTTPS=1 to test the public sample over HTTPS.")
        // An immutable copy of the exact same short. Never use an account,
        // discover a user server, or send a playback event over the network.
        let base = "https://raw.githubusercontent.com/Samin12/SamStream/1ba33d8b54cfaa98a6e2a683b504689e1c795cd7"
        var media = try await DemoService().resolve(itemID: "moon", versionID: "mkv")
        media.url = try XCTUnwrap(URL(string: base + "/apple/DemoResources/demo-moon-mkv.mkv"))
        try await checkOneTapPlayback(media)
    }

    @MainActor private func checkOneTapPlayback(_ media: ResolvedStream) async throws {
        // One-tap Play with a saved position and an MKV-only library.
        let service = SingleVersionService(sample: media)
        let item = MediaItem(id: "moon", name: "Earthbound", kind: .movie, duration: 30, position: 11)
        let controller = PlaybackController(request: PlaybackRequest(item: item), service: service, initiallyMuted: true)
        var detach: (@MainActor () -> Void)?
        defer {
            controller.disappeared()
            detach?()
        }
        controller.open()
        try await wait(for: "automatic MKV selection", on: controller) { controller.matroska != nil }
        XCTAssertNil(controller.player)
        let beforeVideo = await service.updates
        XCTAssertTrue(beforeVideo.isEmpty)
        let engine = try XCTUnwrap(controller.matroska)
        detach = try attachSurface(to: engine)
        try await wait(for: "resumed picture and automatic subtitles", on: controller) {
            controller.playing && engine.renderedFrames > 0 && engine.selectedSubtitleIndex != nil
        }
        XCTAssertEqual(controller.position, 11, accuracy: 2)
        controller.seek(to: 27)
        try await wait(for: "natural completion", on: controller, timeout: .seconds(9)) {
            controller.stage == .finished
        }
        XCTAssertNil(controller.matroska)
        var closed = false
        controller.close { closed = true }
        try await wait(for: "final progress", on: controller) { closed }
        let updates = await service.updates
        XCTAssertEqual(updates.first?.event, .started)
        XCTAssertEqual(updates.filter { $0.event == .started }.count, 1)
        XCTAssertEqual(updates.first?.position ?? 0, 11, accuracy: 2)
        XCTAssertEqual(updates.filter { $0.event == .stopped }.count, 1)
        XCTAssertEqual(updates.last?.event, .stopped)
        XCTAssertEqual(updates.last?.finished, true)
        XCTAssertEqual(updates.last?.position ?? 0, 30, accuracy: 0.5)
    }

    @MainActor func testManualPickerNeverStartsASingleVersionOrWritesHistory() async throws {
        let service = SingleVersionService()
        let item = MediaItem(id: "single", name: "Single version", kind: .movie)
        let controller = PlaybackController(
            request: PlaybackRequest(item: item, chooseVersion: true), service: service, initiallyMuted: true
        )
        controller.open()
        defer { controller.disappeared() }
        try await wait(for: "manual single version", on: controller) { controller.stage == .choosing }
        XCTAssertEqual(controller.versions.map(\.id), ["only"])
        XCTAssertNil(controller.selected)
        XCTAssertNil(controller.player)
        XCTAssertNil(controller.matroska)
        var closed = false
        controller.close { closed = true }
        try await wait(for: "dismiss picker", on: controller) { closed }
        let unexpected = await service.unexpectedCalls
        XCTAssertTrue(unexpected.isEmpty, "Unexpected playback calls: \(unexpected)")
    }

    @MainActor private func wait(
        for goal: String, on controller: PlaybackController, timeout: Duration = .seconds(15),
        until condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if case .failed(let reason) = controller.stage {
                throw PlaybackFailure(message: "\(goal) failed: \(reason)")
            }
            guard ContinuousClock.now < deadline else {
                let frames = controller.matroska?.renderedFrames ?? 0
                print("Timeout", goal, controller.position, controller.matroska?.renderedFrames ?? 0,
                      controller.choices.count, controller.selectedTrack ?? "none",
                      controller.matroska?.selectedSubtitleIndex ?? -1, controller.stage)
                throw PlaybackFailure(message: "Timed out waiting for \(goal) at \(controller.stage), " +
                    "\(controller.position)s, \(frames) frames, \(controller.choices.count) caption choices")
            }
            try await Task.sleep(for: .milliseconds(70))
        }
    }

    private struct PlaybackFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }
}

/// This server advertises a single choice. Even opening it is unexpected when
/// the viewer merely inspects the available versions and dismisses the picker.
private actor SingleVersionService: MediaService {
    private(set) var unexpectedCalls: [String] = []
    private(set) var updates: [PlaybackUpdate] = []
    let sample: ResolvedStream?
    init(sample: ResolvedStream? = nil) { self.sample = sample }

    func versions(itemID: String, refresh: Bool) -> [MediaVersion] {
        [MediaVersion(id: "only", name: "Only version", container: "mkv", recommended: true)]
    }

    func resolve(itemID: String, versionID: String) throws -> ResolvedStream {
        if let sample, versionID == "only" { return sample }
        unexpectedCalls.append("resolve")
        throw ServiceError.noStream
    }

    func report(_ update: PlaybackUpdate) {
        if sample == nil { unexpectedCalls.append("report") }
        updates.append(update)
    }
    func libraries() -> [Library] { [] }
    func browse(_ library: Library, offset: Int, limit: Int) -> MediaPage { MediaPage(items: []) }
    func resume() -> [MediaItem] { [] }
    func nextUp(seriesID: String?) -> [MediaItem] { [] }
    func favorites() -> [MediaItem] { [] }
    func setFavorite(itemID: String, favorite: Bool) {}
    func search(_ term: String) -> [MediaItem] { [] }
    func item(id: String) throws -> MediaItem { throw ServiceError.unavailable }
    func seasons(seriesID: String) -> [MediaItem] { [] }
    func episodes(seriesID: String, seasonID: String) -> [MediaItem] { [] }
    func similar(itemID: String) -> [MediaItem] { [] }
    func artwork(for item: MediaItem, kind: ArtKind, width: Int) throws -> Data { throw ServiceError.missingArt }
    func subtitle(_ track: SubtitleTrack) throws -> Data { throw ServiceError.unsupported }
}
#endif
