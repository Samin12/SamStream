// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

private actor MemoryVault: SessionStoring {
    private(set) var session: ServerSession?
    private(set) var writes = 0
    private(set) var clears = 0
    private let failure: SessionStorageError?

    init(_ session: ServerSession? = nil, failure: SessionStorageError? = nil) {
        self.session = session
        self.failure = failure
    }

    func load() throws -> ServerSession? {
        if failure == .read { throw SessionStorageError.read }
        return session
    }
    func save(_ session: ServerSession) throws {
        if failure == .save { throw SessionStorageError.save }
        writes += 1
        self.session = session
    }
    func clear() throws {
        if failure == .clear { throw SessionStorageError.clear }
        clears += 1
        session = nil
    }
}

/// Simulates a server separately from each device-scoped connection. The
/// suspended reply can arrive after cancellation, just like a delayed network read.
private actor PairingServer {
    enum Reply { case pending, approved, otherServer, otherDevice, delayed, failure(ServiceError) }
    private var replies: [Reply]
    private var validationErrors: [ServiceError]
    private var delayed: CheckedContinuation<Void, Never>?
    private(set) var devices: [String] = []
    private(set) var pollCount = 0
    private(set) var approvals: [String] = []
    private(set) var loggedOut: [ServerSession] = []
    var hasPendingReply: Bool { delayed != nil }

    init(_ replies: [Reply] = [], validationErrors: [ServiceError] = []) {
        self.replies = replies
        self.validationErrors = validationErrors
    }
    func begin(device: String) { devices.append(device) }
    func next() async throws -> Reply {
        pollCount += 1
        guard !replies.isEmpty else { throw ServiceError.malformed }
        let reply = replies.removeFirst()
        switch reply {
        case .failure(let error): throw error
        case .delayed:
            await withCheckedContinuation { delayed = $0 }
            return .approved
        default: return reply
        }
    }
    func release() {
        delayed?.resume()
        delayed = nil
    }
    func validate() throws {
        if !validationErrors.isEmpty { throw validationErrors.removeFirst() }
    }
    func approve(_ code: String) { approvals.append(code) }
    func logout(_ session: ServerSession) throws {
        loggedOut.append(session)
        throw ServiceError.offline
    }
}

private actor FakeConnection: ConnectionService {
    let backend: PairingServer
    let server: URL
    let deviceID: String
    let session: ServerSession?

    init(_ backend: PairingServer, _ server: URL, _ deviceID: String, _ session: ServerSession?) {
        self.backend = backend
        self.server = server
        self.deviceID = deviceID
        self.session = session
    }
    func initiate() async throws -> ConnectChallenge {
        guard session == nil else { throw ServiceError.malformed }
        await backend.begin(device: deviceID)
        return ConnectChallenge(code: "001234", secret: "fixture-" + deviceID)
    }
    func poll(_ challenge: ConnectChallenge) async throws -> ServerSession? {
        guard challenge.secret == "fixture-" + deviceID else { throw ServiceError.invalidCode }
        let address: URL
        let device: String
        switch try await backend.next() {
        case .pending: return nil
        case .otherServer: address = server.appendingPathComponent("other"); device = deviceID
        case .otherDevice: address = server; device = "another-device"
        default: address = server; device = deviceID
        }
        return ServerSession(server: address, deviceID: device, userID: "sample", name: "Demo", token: "fixture")
    }
    func currentUser() async throws -> ServerSession {
        guard let session, session.server == server, session.deviceID == deviceID else {
            throw ServiceError.unauthorized
        }
        try await backend.validate()
        return session
    }
    func authorize(code: String) async throws {
        _ = try await currentUser()
        await backend.approve(code)
    }
    func logout() async throws {
        try await backend.logout(currentUser())
    }
}

@MainActor
final class AccountTests: XCTestCase {
    private let previous = ServerSession(server: URL(string: "https://media.invalid/jellyfin")!,
                                         deviceID: "device", userID: "profile", name: "Sample", token: "fixture")

    private func start(_ vault: MemoryVault, _ backend: PairingServer, lifetime: Duration = .seconds(10)) -> Account {
        let account = Account(vault: vault, interval: .milliseconds(2), lifetime: lifetime) {
            FakeConnection(backend, $0, $1, $2)
        }
        account.start()
        return account
    }

    private func until(_ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !(await condition()) {
            guard ContinuousClock.now < end else {
                XCTFail("Timed out awaiting the expected account state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testNormalizesCommunityOptionWebLinksAndCustomMounts() async throws {
        let hosted = ServerAddress.community
        XCTAssertEqual(try ServerAddress.parse(hosted + "/web/index.html").absoluteString, hosted)
        XCTAssertEqual(try ServerAddress.parse("  MEDIA.invalid/\n"), previous.server)
        XCTAssertEqual(try ServerAddress.parse("HTTPS://MEDIA.invalid:8443/tenant/Video/web/").absoluteString,
                       "https://media.invalid:8443/tenant/Video")
        XCTAssertEqual(try ServerAddress.parse("media.invalid/web"), previous.server)
    }

    func testRejectsCredentialsUntrustedSchemesAndConfigurationURLs() async {
        for invalid in ["", "http://media.invalid", "file:///tmp", "javascript:alert(1)",
                        "https://user:pass@media.invalid", "https://user@media.invalid",
                        "https://media.invalid/jellyfin?api_key=fixture", "media.invalid/#session",
                        "media.invalid/../other", "example.invalid/%2Fmount", "media.invalid:65536",
                        "media.invalid/configure", "media.invalid/stremio/test/manifest.json",
                        "media.invalid/jo in", "https://example.invalid\\@other.invalid"] {
            XCTAssertThrowsError(try ServerAddress.parse(invalid), invalid) { error in
                XCTAssertEqual(error as? ServiceError, .invalidServer)
            }
        }
    }

    func testPollingRetriesThenSavesExactlyOnceAndRestoresSession() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.pending, .failure(.offline), .failure(.rateLimited(0)), .approved])
        let account = start(vault, backend)
        try await until { account.phase == .welcome }
        account.serverText = "media.invalid/web"
        account.connect()
        account.connect()
        try await until { account.phase == .ready }
        let stored = await vault.session
        let devices = await backend.devices
        let writes = await vault.writes
        let polls = await backend.pollCount
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(polls, 4)
        XCTAssertEqual(devices, [try XCTUnwrap(stored?.deviceID)])
        XCTAssertEqual(stored?.server, previous.server)
        XCTAssertEqual(account.session, stored)
        XCTAssertNil(account.message)
        XCTAssertFalse(account.isDemo)

        let relaunched = start(vault, backend)
        try await until { relaunched.phase == .ready }
        XCTAssertEqual(relaunched.session, stored)
        XCTAssertEqual(relaunched.serverText, previous.server.absoluteString)
    }

    func testExpiredChallengeCanBeReplacedWithFreshDevice() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.failure(.expiredCode), .approved])
        let account = start(vault, backend)
        try await until { account.phase == .welcome }
        account.connect()
        try await until { account.phase == .welcome }
        XCTAssertEqual(account.message, ServiceError.expiredCode.localizedDescription)
        XCTAssertNil(account.session)
        account.connect()
        try await until { account.phase == .ready }
        let devices = await backend.devices
        XCTAssertEqual(Set(devices).count, 2)
        XCTAssertEqual(account.session?.deviceID, devices.last)
    }

    func testRetryAfterCannotKeepAnExpiredChallengeAlive() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.failure(.rateLimited(86400))])
        let account = start(vault, backend, lifetime: .milliseconds(100))
        try await until { account.phase == .welcome }
        account.connect()
        try await until { account.phase == .welcome }
        let polls = await backend.pollCount
        XCTAssertEqual(polls, 1)
        XCTAssertEqual(account.message, ServiceError.expiredCode.localizedDescription)
    }

    func testLocalDeadlineExpiresWithoutExchangingCode() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.approved])
        let account = start(vault, backend, lifetime: .zero)
        try await until { account.phase == .welcome }
        account.connect()
        try await until { account.phase == .welcome }
        let polls = await backend.pollCount
        XCTAssertEqual(polls, 0)
        XCTAssertEqual(account.message, ServiceError.expiredCode.localizedDescription)
    }

    func testCancelledReplyCannotReplaceNewLogin() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.delayed, .approved])
        let account = start(vault, backend)
        try await until { account.phase == .welcome }
        account.connect()
        try await until { await backend.hasPendingReply }
        XCTAssertEqual(account.phase, .waiting("001234"))
        account.cancel()
        XCTAssertEqual(account.phase, .welcome)
        account.serverText = "second.invalid"
        account.connect()
        try await until { account.phase == .ready }
        await backend.release()
        let restored = start(vault, backend)
        try await until { restored.phase == .ready }
        let writes = await vault.writes
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(restored.session?.server.host, "second.invalid")
        XCTAssertEqual(account.session, restored.session)
    }

    func testMismatchedServerOrDeviceNeverReachesStorage() async throws {
        let vault = MemoryVault()
        let backend = PairingServer([.otherServer, .otherDevice])
        let account = start(vault, backend)
        try await until { account.phase == .welcome }
        for _ in 0..<2 {
            account.connect()
            try await until { account.phase == .welcome }
            XCTAssertEqual(account.message, ServiceError.malformed.localizedDescription)
            XCTAssertNil(account.session)
        }
        let writes = await vault.writes
        XCTAssertEqual(writes, 0)
    }

    func testTransientRestoreFailurePreservesSessionUntilRetry() async throws {
        let vault = MemoryVault(previous)
        let backend = PairingServer(validationErrors: [.offline])
        let account = start(vault, backend)
        try await until { account.phase == .reconnect(ServiceError.offline.localizedDescription) }
        let stored = await vault.session
        XCTAssertEqual(stored, previous)
        account.restore()
        try await until { account.phase == .ready }
        XCTAssertEqual(account.session, previous)
    }

    func testUnauthorizedRestoreClearsOnlyExpiredSession() async throws {
        let vault = MemoryVault(previous)
        let account = start(vault, PairingServer(validationErrors: [.unauthorized]))
        try await until { account.phase == .welcome }
        let stored = await vault.session
        let clears = await vault.clears
        XCTAssertNil(stored)
        XCTAssertEqual(clears, 1)
        XCTAssertNil(account.session)
        XCTAssertEqual(account.message, ServiceError.unauthorized.localizedDescription)
    }

    func testApprovalValidatesCodeAndSignOutWorksEvenWhenOffline() async throws {
        let vault = MemoryVault(previous)
        let backend = PairingServer()
        let account = start(vault, backend)
        try await until { account.phase == .ready }
        for bad in ["12345", "1234567", "12345a", "１２３４５６"] {
            do { try await account.authorize(bad); XCTFail("Invalid code accepted") }
            catch { XCTAssertEqual(error as? ServiceError, .invalidCode) }
        }
        try await account.authorize(" 001 234 ")
        let approvals = await backend.approvals
        XCTAssertEqual(approvals, ["001234"])
        await account.signOut()
        let loggedOut = await backend.loggedOut
        let stored = await vault.session
        XCTAssertEqual(loggedOut, [previous])
        XCTAssertNil(stored)
        XCTAssertNil(account.session)
        XCTAssertEqual(account.phase, .welcome)
        do { try await account.authorize("123456"); XCTFail("Signed-out approval attempted") }
        catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
    }

    func testDemoNeverPairsApprovesOrClearsSessions() async throws {
        let backend = PairingServer()
        let vault = MemoryVault()
        let account = start(vault, backend)
        try await until { account.phase == .welcome }
        account.useDemo()
        XCTAssertTrue(account.isDemo)
        account.connect()
        do { try await account.authorize("001234"); XCTFail("Demo approved a device") }
        catch { XCTAssertEqual(error as? ServiceError, .unauthorized) }
        await account.signOut()
        let clears = await vault.clears
        let devices = await backend.devices
        XCTAssertEqual(clears, 0)
        XCTAssertTrue(devices.isEmpty)
        XCTAssertFalse(account.isDemo)
    }

    func testStorageErrorsPreventFalseSignInAndSignOut() async throws {
        let backend = PairingServer([.approved])
        let account = start(MemoryVault(failure: .save), backend)
        try await until { account.phase == .welcome }
        account.connect()
        try await until { account.phase == .welcome }
        XCTAssertNil(account.session)
        XCTAssertEqual(account.message, SessionStorageError.save.localizedDescription)
        let locked = start(MemoryVault(previous, failure: .clear), backend)
        try await until { locked.phase == .ready }
        await locked.signOut()
        XCTAssertEqual(locked.session, previous)
        XCTAssertEqual(locked.message, SessionStorageError.clear.localizedDescription)
        let loggedOut = await backend.loggedOut
        XCTAssertTrue(loggedOut.isEmpty)
    }
}
