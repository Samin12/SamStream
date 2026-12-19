// SPDX-License-Identifier: AGPL-3.0-only
import XCTest
import AVKit
import SwiftUI
@testable import SamStream

/// These run *inside* each app, so missing framework linkage, bundle resources or
/// Keychain entitlements can't be masked by a SwiftPM command-line test host.
final class HostTests: XCTestCase {
    func testKeychainRoundTripInIsolatedSlot() async throws {
        let slot = "test-" + UUID().uuidString
        let vault = SessionVault(account: slot)
        let server = try ServerAddress.parse("https://example.invalid/jellyfin")
        let first = ServerSession(server: server, deviceID: "test-device", userID: "one",
                                  name: "Fixture", token: UUID().uuidString)
        let second = ServerSession(server: server, deviceID: "test-device", userID: "two",
                                   name: "Fixture", token: UUID().uuidString)
        do {
            let empty = try await vault.load()
            XCTAssertNil(empty)
            try await vault.save(first)
            let stored = try await SessionVault(account: slot).load()
            XCTAssertEqual(stored, first)
            try await vault.save(second)
            let updated = try await vault.load()
            XCTAssertEqual(updated, second)
            try await vault.clear()
            let removed = try await vault.load()
            XCTAssertNil(removed)
        } catch {
            try? await vault.clear()
            throw error
        }
    }

    #if targetEnvironment(simulator)
    /// Use a unique, temporary test-only slot. Real devices never publish a
    /// fixture to the viewer's iCloud Keychain.
    func testSynchronizableSignInIsSeparateAndReopensInSimulator() async throws {
        let slot = "fixture-" + UUID().uuidString
        let vault = CloudSignInVault(slot: slot)
        let local = SessionVault(account: slot)
        let server = try ServerAddress.parse("https://example.invalid/jellyfin")
        let item = ServerSession(server: server, deviceID: UUID().uuidString, userID: "test-person",
                                 name: "Should stay local", token: UUID().uuidString)
        do {
            let empty = try await vault.load()
            XCTAssertNil(empty)
            try await vault.add(item)
            let saved = try await CloudSignInVault(slot: slot).load()
            XCTAssertTrue(saved?.sameLogin(as: item) == true)
            XCTAssertEqual(saved?.name, "")
            let onDevice = try await local.load()
            XCTAssertNil(onDevice)
            do {
                try await vault.add(item)
                XCTFail("An existing saved sign-in should never be overwritten.")
            } catch SessionStorageError.save {}
            try await vault.remove(item)
            let removed = try await vault.load()
            XCTAssertNil(removed)
        } catch {
            try? await vault.remove(item)
            throw error
        }
    }
    #endif

    @MainActor func testNativePlaybackAndResume() async throws {
        let service = DemoService()
        let movie = try await service.item(id: "moon")
        let controller = PlaybackController(request: PlaybackRequest(item: movie), service: service, initiallyMuted: true)
        defer { controller.disappeared() }
        controller.open()
        try await waitFor { controller.player != nil }
        XCTAssertEqual(controller.selected?.id, "hd")
        let player = try XCTUnwrap(controller.player)
        let view = VideoPlayer(player: player) { Text("Sample caption") }
        #if os(iOS)
        let host = UIHostingController(rootView: view)
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 480, height: 270)
        host.view.layoutIfNeeded()
        #else
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 270)
        host.layoutSubtreeIfNeeded()
        #endif
        try await waitFor { controller.stage == .watching && controller.position > 0.45 }
        XCTAssertEqual(player.currentItem?.status, .readyToPlay)
        try await waitFor { controller.caption?.contains("Moon") == true }
        XCTAssertEqual(controller.selectedTrack, controller.tracks.first?.id)
        XCTAssertFalse(controller.captionsUnavailable)
        controller.seek(to: 8)
        try await waitFor { controller.position >= 8 && controller.caption != nil }
        controller.pauseForBackground()
        try await waitFor { !controller.playing }
        var closed = false
        controller.close { closed = true }
        try await waitFor { closed }
        let history = await service.resume()
        XCTAssertEqual(history.first?.id, movie.id)
        XCTAssertGreaterThanOrEqual(history.first?.position ?? 0, 7.9)
        withExtendedLifetime(host) {}
    }

    @MainActor func testLibraryNavigationAndSearch() async throws {
        let library = LibraryModel(service: DemoService(), isDemo: true)
        await library.reload()
        let movies = try XCTUnwrap(library.catalogs(for: .movies).first)
        let series = try XCTUnwrap(library.catalogs(for: .series).first)
        XCTAssertEqual(library.rows[movies]?.items.count, 7)
        XCTAssertEqual(library.rows[series]?.items.count, 3)
        let item = try XCTUnwrap(library.rows[movies]?.items.first)
        await library.toggleFavorite(item)
        await library.refreshFavorites()
        XCTAssertTrue(library.isFavorite(item))
        library.select(.search)
        library.searchTerm = "earth"
        await library.search()
        XCTAssertEqual(library.searchResults.first?.name, "Earthbound")
        library.open(item)
        XCTAssertEqual(library.path.last, .title(item))
        library.select(.saved)
        XCTAssertTrue(library.path.isEmpty)
        let artwork = try await library.service.artwork(for: item, kind: .poster, width: 400)
        XCTAssertGreaterThan(artwork.count, 1000)
        XCTAssertNotNil(Bundle.main.url(forResource: "LICENSE", withExtension: nil))
        XCTAssertNotNil(Bundle.main.url(forResource: "NOTICE", withExtension: "md"))
    }

    @MainActor private func waitFor(file: StaticString = #filePath, line: UInt = #line,
                                    _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for playback state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(70))
        }
    }
}

extension HostTests {
    @MainActor func testViewerRelaunchInAppSandboxRestoresOnlyItsOwnListProgressAndVersion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let address = try ServerAddress.parse("https://fixture.invalid/jellyfin")
        let fixture = ServerSession(server: address, deviceID: "fixture", userID: "one",
                                    name: "Fixture", token: UUID().uuidString)
        let store = ViewerStore(session: fixture, directory: root)
        let main = try XCTUnwrap(store.load().first)
        let other = try store.add(name: "Ocean", avatar: 4)
        let first = ViewerMediaService(base: DemoService(), profile: other, store: store)
        let movie = try await first.item(id: "moon")
        try await first.setFavorite(itemID: movie.id, favorite: true)
        let choices = try await first.versions(itemID: movie.id, refresh: false)
        let sd = try XCTUnwrap(choices.first(where: { $0.id == "sd" }))
        let controller = PlaybackController(request: PlaybackRequest(item: movie, chooseVersion: true),
                                            service: first, initiallyMuted: true)
        defer { controller.disappeared() }
        controller.open()
        try await waitFor { controller.stage == .choosing }
        controller.choose(sd)
        try await waitFor { controller.playing && controller.caption != nil }
        controller.seek(to: 8)
        try await waitFor { controller.position >= 7.9 }
        var closed = false
        controller.close { closed = true }
        try await waitFor { closed }

        let reopened = ViewerStore(session: fixture, directory: root)
        XCTAssertEqual(try reopened.load(), [main, other])
        let library = DemoService()
        let local = ViewerMediaService(base: library, profile: other, store: reopened)
        let owner = ViewerMediaService(base: library, profile: main, store: reopened)
        let saved = try await local.favorites()
        let recent = try await local.resume()
        let preferred = try await local.versions(itemID: movie.id, refresh: true)
        XCTAssertEqual(saved.map(\.id), [movie.id])
        XCTAssertEqual(recent.first?.id, movie.id)
        XCTAssertGreaterThanOrEqual(recent.first?.position ?? 0, 7.9)
        XCTAssertEqual(preferred.filter(\.preferred).map(\.id), ["sd"])
        let untouched = try await owner.item(id: movie.id)
        XCTAssertFalse(untouched.favorite)
        XCTAssertEqual(untouched.position, 0)
        let original = try await owner.versions(itemID: movie.id, refresh: false)
        XCTAssertFalse(original.contains(where: \.preferred))
    }
}
