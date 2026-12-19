// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

/// The signed-in session stays above the picker. Each viewing session receives
/// a new library and a service permanently bound to the selected profile.
@Observable @MainActor
final class ViewerProfiles {
    private let session: ServerSession?
    private let store: ViewerStore
    private let askOnConnect: Bool
    @ObservationIgnored private lazy var sampleLibrary = DemoService()

    private(set) var profiles: [ViewerProfile] = []
    private(set) var active: ViewerProfile?
    private(set) var service: ViewerMediaService?
    private(set) var problem: String?
    var isDemo: Bool { session == nil }
    var canAdd: Bool { profiles.count < ViewerStore.capacity }

    init(session: ServerSession?, justConnected: Bool = false, store: ViewerStore? = nil) {
        self.session = session
        self.askOnConnect = justConnected
        self.store = store ?? session.map { ViewerStore(session: $0) } ?? ViewerStore()
    }

    func open() {
        guard profiles.isEmpty else { return }
        problem = nil
        do {
            profiles = try store.load()
            if !askOnConnect, profiles.count == 1, let main = profiles.first { select(main) }
        } catch { problem = displayMessage(error) }
    }

    func showPicker() {
        // The last selected viewer gets a check mark, but its library is gone.
        service = nil
    }

    func select(_ profile: ViewerProfile) {
        guard let chosen = profiles.first(where: { $0.id == profile.id }) else { return }
        let base: any MediaService
        if let session {
            base = JellyfinClient(server: session.server, deviceID: session.deviceID, session: session,
                                  includeServerActivity: chosen.isPrimary)
        } else { base = sampleLibrary }
        active = chosen
        service = ViewerMediaService(base: base, profile: chosen, store: store)
    }

    func add(name: String, avatar: Int) throws {
        let added = try store.add(name: name, avatar: avatar)
        profiles = try store.load()
        select(added)
    }

    func edit(_ profile: ViewerProfile, name: String, avatar: Int) throws {
        try store.edit(profile, name: name, avatar: avatar)
        profiles = try store.load()
        if profile.id == active?.id { active = profiles.first { $0.id == profile.id } }
    }

    func remove(_ profile: ViewerProfile) throws {
        try store.remove(profile)
        profiles = try store.load()
        if profile.id == active?.id {
            service = nil
            active = nil
        }
    }

    func updatePlayback(_ value: ViewerPlayback) throws {
        guard let id = active?.id else { throw ViewerError.unavailable }
        try store.setPlayback(value, for: id)
        profiles = try store.load()
        active = profiles.first { $0.id == id }
    }
}
