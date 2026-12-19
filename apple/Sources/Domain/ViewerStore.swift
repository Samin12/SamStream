// SPDX-License-Identifier: AGPL-3.0-only
import CryptoKit
import Foundation

struct ViewerPlayback: Codable, Equatable, Sendable {
    var audioLanguage = "en"
    var captionLanguage = "en"
    var autoplay = true
}

struct ViewerProfile: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var avatar: Int
    let isPrimary: Bool
    var playback = ViewerPlayback()
}

enum ViewerError: LocalizedError, Equatable {
    case invalidName, duplicate, full, unavailable, primary, read, save
    var errorDescription: String? {
        switch self {
        case .invalidName: "Choose a name between 1 and 24 characters."
        case .duplicate: "That name is taken. Try another one."
        case .full: "You can have up to six profiles on this device."
        case .unavailable: "This profile is no longer available."
        case .primary: "The main profile stays with the signed-in account."
        case .read: "Couldn’t open your profiles. Unlock this device and try again."
        case .save: "Couldn’t save to this device. Check your available storage and try again."
        }
    }
}

/// A single atomic document keeps profile removal and activity removal together.
/// Each signed-in account gets one store shared by all of its player callbacks.
/// All access to the document is serialized, including writes after a switch.
final class ViewerStore: @unchecked Sendable {
    static let capacity = 6
    private struct Document: Codable {
        var schema = 1
        var profiles: [ViewerProfile]
        var activity = [String: Data]()
    }

    private let file: URL?
    private let initialPlayback: ViewerPlayback
    private let lock = NSLock()
    private var document: Document?

    /// Demo mode never touches persistent storage.
    init(file: URL? = nil, initialPlayback: ViewerPlayback = ViewerPlayback()) {
        self.file = file
        self.initialPlayback = initialPlayback
    }

    convenience init(session: ServerSession, directory: URL = .applicationSupportDirectory) {
        // A refreshed token or device ID should not create a new library.
        let account = session.server.absoluteString + "\u{0}" + session.userID
        let key = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        var settings = ViewerPlayback()
        if let value = UserDefaults.standard.object(forKey: CaptionChoice.autoplayKey) as? Bool {
            settings.autoplay = value
        }
        self.init(file: directory.appending(path: "SamStream/Viewers/\(key).plist"), initialPlayback: settings)
    }

    func load() throws -> [ViewerProfile] {
        try lock.withLock { try current().profiles }
    }

    @discardableResult
    func add(name: String, avatar: Int) throws -> ViewerProfile {
        try update { state in
            guard state.profiles.count < Self.capacity else { throw ViewerError.full }
            let name = try validate(name, avatar: avatar, in: state)
            let profile = ViewerProfile(id: UUID(), name: name, avatar: avatar, isPrimary: false)
            state.profiles.append(profile)
            return profile
        }
    }

    func edit(_ profile: ViewerProfile, name: String, avatar: Int) throws {
        try update { state in
            let index = try index(of: profile.id, in: state)
            let name = try validate(name, avatar: avatar, in: state, ignoring: profile.id)
            state.profiles[index].name = name
            state.profiles[index].avatar = avatar
        }
    }

    func setPlayback(_ settings: ViewerPlayback, for id: UUID) throws {
        guard CaptionChoice.languages.contains(settings.audioLanguage),
              CaptionChoice.languages.contains(settings.captionLanguage) else { throw ViewerError.unavailable }
        try update { state in
            let index = try index(of: id, in: state)
            state.profiles[index].playback = settings
        }
    }

    func remove(_ profile: ViewerProfile) throws {
        try update { state in
            let index = try index(of: profile.id, in: state)
            guard !state.profiles[index].isPrimary else { throw ViewerError.primary }
            state.profiles.remove(at: index)
            state.activity.removeValue(forKey: profile.id.uuidString)
        }
    }

    func readActivity(for id: UUID) throws -> Data? {
        try lock.withLock {
            let state = try current()
            _ = try index(of: id, in: state)
            return state.activity[id.uuidString]
        }
    }

    func writeActivity(_ data: Data, for id: UUID) throws {
        try update { state in
            _ = try index(of: id, in: state)
            state.activity[id.uuidString] = data
        }
    }

    private func index(of id: UUID, in state: Document) throws -> Int {
        guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { throw ViewerError.unavailable }
        return index
    }

    private func validate(_ name: String, avatar: Int, in state: Document, ignoring id: UUID? = nil) throws -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...24).contains(text.count), text.utf8.count <= 256,
              text.rangeOfCharacter(from: .controlCharacters.subtracting(CharacterSet(charactersIn: "\u{200D}"))) == nil,
              text.contains(where: { !$0.isWhitespace && !$0.isNewline }) else { throw ViewerError.invalidName }
        guard (0..<Self.capacity).contains(avatar) else { throw ViewerError.unavailable }
        guard !state.profiles.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(text) == .orderedSame
        }) else { throw ViewerError.duplicate }
        return text
    }

    /// Called only with the lock held. Never replace unreadable data with a new profile.
    private func current() throws -> Document {
        if let document { return document }
        if let file {
            do {
                let stored = try PropertyListDecoder().decode(Document.self, from: Data(contentsOf: file))
                guard stored.schema == 1, stored.profiles.first?.isPrimary == true,
                      !stored.profiles.dropFirst().contains(where: \.isPrimary),
                      Set(stored.profiles.map(\.id)).count == stored.profiles.count,
                      stored.profiles.count <= Self.capacity else { throw ViewerError.read }
                for profile in stored.profiles {
                    _ = try validate(profile.name, avatar: profile.avatar, in: stored, ignoring: profile.id)
                }
                document = stored
                return stored
            } catch CocoaError.fileReadNoSuchFile {
                // First launch for this server and account.
            } catch { throw ViewerError.read }
        }
        let main = ViewerProfile(id: UUID(), name: "My profile", avatar: 0, isPrimary: true, playback: initialPlayback)
        let state = Document(profiles: [main])
        try persist(state)
        return state
    }

    private func update<T>(_ change: (inout Document) throws -> T) throws -> T {
        try lock.withLock {
            var next = try current()
            let result = try change(&next)
            try persist(next)
            return result
        }
    }

    private func persist(_ state: Document) throws {
        if let file {
            do {
                var directory = file.deletingLastPathComponent()
                let manager = FileManager.default
                if !manager.fileExists(atPath: directory.path) {
                    try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
                }
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                let data = try PropertyListEncoder().encode(state)
                #if os(iOS)
                try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                #else
                try data.write(to: file, options: .atomic)
                #endif
            } catch { throw ViewerError.save }
        }
        document = state
    }
}
