// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

final class ViewerStoreTests: XCTestCase {
    func testNamesLimitsAndMainProfileAreEnforcedByTheStore() throws {
        let store = ViewerStore()
        let initial = try store.load()
        let main = try XCTUnwrap(initial.first)
        XCTAssertTrue(main.isPrimary)
        XCTAssertEqual(main.playback, ViewerPlayback(audioLanguage: "en", captionLanguage: "en", autoplay: true))
        XCTAssertThrowsError(try store.remove(main))
        for name in ["  ", "\n", "hello\nthere", "a\u{0}b", String(repeating: "a", count: 25)] {
            XCTAssertThrowsError(try store.add(name: name, avatar: 1))
        }
        XCTAssertThrowsError(try store.add(name: "One", avatar: 6))
        let second = try store.add(name: "  River  ", avatar: 2)
        XCTAssertEqual(second.name, "River")
        XCTAssertFalse(second.isPrimary)
        XCTAssertThrowsError(try store.add(name: " river ", avatar: 0))
        XCTAssertThrowsError(try store.edit(main, name: "RIVER", avatar: 2))
        try store.edit(second, name: "RIVER", avatar: 1)
        for index in 2..<ViewerStore.capacity { try store.add(name: "Viewer \(index)", avatar: index) }
        XCTAssertThrowsError(try store.add(name: "One more", avatar: 1))
        XCTAssertEqual(try store.load().count, 6)
        try store.remove(second)
        let recreated = try store.add(name: "River", avatar: 1)
        XCTAssertNotEqual(second.id, recreated.id)
        XCTAssertThrowsError(try store.writeActivity(Data([1]), for: second.id))
        XCTAssertNil(try store.readActivity(for: recreated.id))
    }

    func testRelaunchIsScopedToTheMountedServerAndUserWithoutStoringLoginData() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        func reopen(user: String = "fixture-person-unique", mount: String = "mount-a",
                    token: String = "dummy-a") throws -> ViewerStore {
            let address = try XCTUnwrap(URL(string: "https://server.invalid/\(mount)"))
            let session = ServerSession(server: address, deviceID: UUID().uuidString,
                                        userID: user, name: "Fixture Person", token: token)
            return ViewerStore(session: session, directory: root)
        }
        let first = try reopen()
        let main = try XCTUnwrap(first.load().first)
        let viewer = try first.add(name: "Forest", avatar: 4)
        let settings = ViewerPlayback(audioLanguage: "ja", captionLanguage: "en", autoplay: false)
        try first.setPlayback(settings, for: viewer.id)
        try first.writeActivity(Data([12, 25]), for: viewer.id)
        try first.edit(viewer, name: "Sky", avatar: 5)
        let second = try reopen(token: "dummy-b")
        let profiles = try second.load()
        XCTAssertEqual(profiles.first, main)
        let last = try XCTUnwrap(profiles.last)
        XCTAssertEqual(last.name, "Sky")
        XCTAssertEqual(last.avatar, 5)
        XCTAssertEqual(last.playback, settings)
        XCTAssertEqual(last.id, viewer.id)
        XCTAssertEqual(try second.readActivity(for: viewer.id), Data([12, 25]))
        let directory = root.appending(path: "SamStream/Viewers")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let url = try XCTUnwrap(files.first)
        let bytes = try Data(contentsOf: url)
        for forbidden in ["server.invalid", "mount-a", "fixture-person-unique", "Fixture Person", "dummy-a", "dummy-b"] {
            XCTAssertFalse(url.lastPathComponent.contains(forbidden))
            XCTAssertNil(bytes.range(of: Data(forbidden.utf8)))
        }
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        for blank in [try reopen(user: "another-user"), try reopen(mount: "mount-b")] {
            XCTAssertEqual(try blank.load().count, 1)
            XCTAssertNotEqual(try blank.load().first?.id, main.id)
            XCTAssertThrowsError(try blank.readActivity(for: viewer.id))
        }
        try second.remove(last)
        let third = try reopen()
        XCTAssertEqual(try third.load(), [main])
        XCTAssertThrowsError(try third.readActivity(for: viewer.id))
    }

    func testCorruptDocumentFailsWithoutReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = root.appending(path: "profiles.plist")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bad = Data("not a profile document".utf8)
        try bad.write(to: file)
        let damaged = ViewerStore(file: file)
        XCTAssertThrowsError(try damaged.load())
        XCTAssertThrowsError(try damaged.add(name: "New profile", avatar: 0))
        XCTAssertEqual(try Data(contentsOf: file), bad)
    }

    @MainActor func testViewerSwitchRecreatesLibraryAndIsolatesPlaybackPreferences() async throws {
        let store = ViewerStore()
        let viewers = ViewerProfiles(session: nil, store: store)
        viewers.open()
        let main = try XCTUnwrap(viewers.active)
        let original = try XCTUnwrap(viewers.service)
        let ownerFavorites = try await original.favorites()
        XCTAssertFalse(ownerFavorites.isEmpty)
        viewers.showPicker()
        XCTAssertNil(viewers.service)
        try viewers.add(name: "River", avatar: 1)
        let second = try XCTUnwrap(viewers.active)
        let service = try XCTUnwrap(viewers.service)
        let empty = try await service.favorites()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(service !== original)
        let preferences = ViewerPlayback(audioLanguage: "es", captionLanguage: "de", autoplay: false)
        try viewers.updatePlayback(preferences)
        viewers.showPicker()
        viewers.select(main)
        XCTAssertTrue(viewers.service !== original)
        XCTAssertEqual(viewers.active?.playback, ViewerPlayback())
        let favorites = try await viewers.service?.favorites()
        XCTAssertEqual(favorites?.map(\.id), ownerFavorites.map(\.id))
        viewers.showPicker()
        viewers.select(second)
        XCTAssertEqual(viewers.active?.playback, preferences)
        XCTAssertThrowsError(try viewers.updatePlayback(ViewerPlayback(audioLanguage: "invalid")))
        XCTAssertEqual(viewers.active?.playback, preferences)
        let reopened = ViewerProfiles(session: nil, store: store)
        reopened.open()
        XCTAssertNil(reopened.active)
        XCTAssertNil(reopened.service)
        reopened.select(second)
        XCTAssertEqual(reopened.active?.playback, preferences)
        reopened.showPicker()
        try reopened.remove(second)
        XCTAssertNil(reopened.active)
        reopened.select(second)
        XCTAssertNil(reopened.service)
        reopened.select(main)
        XCTAssertEqual(reopened.active, main)
    }

    @MainActor func testFreshQuickConnectWaitsForAViewerBeforeReadingAnyLibrary() async throws {
        let session = ServerSession(server: try XCTUnwrap(URL(string: "https://fixture.invalid/jellyfin")),
                                    deviceID: "test", userID: "test-user", name: "Test", token: "fixture")
        let viewers = ViewerProfiles(session: session, justConnected: true, store: ViewerStore())
        viewers.open()
        XCTAssertEqual(viewers.profiles.count, 1)
        XCTAssertNil(viewers.active)
        XCTAssertNil(viewers.service)
        try viewers.add(name: "River", avatar: 2)
        XCTAssertFalse(try XCTUnwrap(viewers.active).isPrimary)
        XCTAssertEqual(viewers.active?.playback.audioLanguage, "en")
        XCTAssertEqual(viewers.active?.playback.captionLanguage, "en")
    }
}
