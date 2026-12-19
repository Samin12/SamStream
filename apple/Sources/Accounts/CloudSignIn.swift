// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Security

/// Separate from the active, device-local login. Only the owner's explicit
/// "Turn on" action can create this item. A receiving device never updates it.
protocol CloudSignInStoring: Sendable {
    func load() async throws -> ServerSession?
    func add(_ session: ServerSession) async throws
    func remove(_ session: ServerSession) async throws
    func isSuppressed() async -> Bool
    func setSuppressed(_ value: Bool) async
}

actor CloudSignInVault: CloudSignInStoring {
    private let slot: String
    private let suppressionKey: String

    init(slot: String = "automatic-sign-in") {
        self.slot = slot
        self.suppressionKey = "account.\(slot).signedOut"
    }

    // The local sign-out preference is the only value stored in defaults.
    func isSuppressed() -> Bool { UserDefaults.standard.bool(forKey: suppressionKey) }
    func setSuppressed(_ value: Bool) { UserDefaults.standard.set(value, forKey: suppressionKey) }

    static var supported: Bool {
        #if os(macOS)
        // The public, profile-free Developer ID build still supports its
        // login keychain. Cross-device access needs a provisioned identity.
        guard let task = SecTaskCreateFromSelf(nil), let bundle = Bundle.main.bundleIdentifier,
              let identifier = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
        else { return false }
        return identifier.hasSuffix("." + bundle)
        #else
        return true
        #endif
    }

    private func query() throws -> [String: Any] {
        guard let bundle = Bundle.main.bundleIdentifier, !bundle.isEmpty else { throw SessionStorageError.read }
        var values: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundle + ".automatic-sign-in.v1",
            kSecAttrAccount as String: slot,
            kSecAttrSynchronizable as String: true
        ]
        #if os(macOS)
        guard Self.supported else { throw SessionStorageError.read }
        values[kSecUseDataProtectionKeychain as String] = true
        #endif
        return values
    }

    /// Leave personal display names out of the synced value. Resolve them
    /// through Users/Me after the server verifies the saved session.
    private struct Login: Codable {
        let server: URL
        let deviceID: String
        let userID: String
        let token: String

        init(_ session: ServerSession) {
            server = session.server
            deviceID = session.deviceID
            userID = session.userID
            token = session.token
        }

        var session: ServerSession {
            ServerSession(server: server, deviceID: deviceID, userID: userID, name: "", token: token)
        }
    }

    func load() throws -> ServerSession? {
        var lookup = try query()
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let session = try? JSONDecoder().decode(Login.self, from: data).session,
              session.validForAutomaticSignIn else { throw SessionStorageError.read }
        return session
    }

    func add(_ session: ServerSession) throws {
        guard session.validForAutomaticSignIn else { throw SessionStorageError.save }
        var entry = try query()
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        entry[kSecValueData as String] = try JSONEncoder().encode(Login(session))
        // Never overwrite a concurrently synced account.
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw SessionStorageError.save }
    }

    func remove(_ session: ServerSession) throws {
        guard let current = try load() else { return }
        guard current.sameLogin(as: session) else { throw SessionStorageError.clear }
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SessionStorageError.clear }
    }
}

extension ServerSession {
    var validForAutomaticSignIn: Bool {
        (try? ServerAddress.parse(server.absoluteString)) == server &&
            !deviceID.isEmpty && !userID.isEmpty && !token.isEmpty
    }

    func sameProfile(as other: ServerSession) -> Bool {
        server == other.server && userID == other.userID
    }

    func sameLogin(as other: ServerSession) -> Bool {
        sameProfile(as: other) && deviceID == other.deviceID && token == other.token
    }
}
