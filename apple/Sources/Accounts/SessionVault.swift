// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Security

protocol SessionStoring: Sendable {
    func load() async throws -> ServerSession?
    func save(_ session: ServerSession) async throws
    func clear() async throws
}

/// One device-local Keychain entry. The server, opaque profile ID and token
/// change atomically. This active session never syncs to another device.
actor SessionVault: SessionStoring {
    private let account: String

    init(account: String = "current-profile") {
        self.account = account
    }

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.saminyasar.samstream") + ".session",
            kSecAttrAccount as String: account
        ]
    }

    func load() throws -> ServerSession? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let session = try? JSONDecoder().decode(ServerSession.self, from: data),
              try ServerAddress.parse(session.server.absoluteString) == session.server,
              !session.token.isEmpty, !session.userID.isEmpty, !session.deviceID.isEmpty
        else { throw SessionStorageError.read }
        return session
    }

    func save(_ session: ServerSession) throws {
        let bytes = try JSONEncoder().encode(session)
        var changes: [String: Any] = [kSecValueData as String: bytes]
        #if os(iOS)
        changes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let status = SecItemUpdate(identity as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let newItem = identity.merging(changes) { _, new in new }
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw SessionStorageError.save }
        } else if status != errSecSuccess { throw SessionStorageError.save }
    }

    func clear() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SessionStorageError.clear }
    }
}
