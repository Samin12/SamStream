// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import XCTest
@testable import SamStreamCore

actor LocalSessions: SessionStoring {
    private(set) var value: ServerSession?
    private(set) var writes = 0
    init(_ value: ServerSession? = nil) { self.value = value }
    func load() -> ServerSession? { value }
    func save(_ session: ServerSession) { writes += 1; value = session }
    func clear() { value = nil }
}

actor SyncedSessions: CloudSignInStoring {
    private(set) var value: ServerSession?
    private(set) var mutations = 0
    private var suppressed: Bool
    private let unavailable: Bool

    init(_ value: ServerSession? = nil, suppressed: Bool = false, unavailable: Bool = false) {
        self.value = value
        self.suppressed = suppressed
        self.unavailable = unavailable
    }

    func load() throws -> ServerSession? {
        if unavailable { throw SessionStorageError.read }
        return value
    }
    func add(_ session: ServerSession) {
        mutations += 1
        value = session
    }
    func remove(_ session: ServerSession) {
        mutations += 1
        if value == session { value = nil }
    }
    func isSuppressed() -> Bool { suppressed }
    func setSuppressed(_ value: Bool) { suppressed = value }
}

/// Only a previously validated device can approve a new, anonymous client's
/// challenge. No test connects to a host or uses the system Keychain.
private actor SignInServer {
    enum Scenario {
        case success, invalidSource, invalidDestination, otherProfile, otherMount, otherDevice
        case reusedToken, rateLimited, delayed
    }
    let source: ServerSession
    let scenario: Scenario
    private(set) var validated: [ServerSession] = []
    private(set) var issued = 0
    private(set) var approvals = 0
    private(set) var logouts: [ServerSession] = []
    private var applicant: String?
    private var pending: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { pending != nil }
    private(set) var didReturn = false

    init(_ source: ServerSession, _ scenario: Scenario = .success) {
        self.source = source
        self.scenario = scenario
    }

    func validate(_ session: ServerSession) throws -> ServerSession {
        if session == source ? scenario == .invalidSource : scenario == .invalidDestination {
            throw ServiceError.unauthorized
        }
        validated.append(session)
        return session
    }

    func request(_ device: String) throws -> ConnectChallenge {
        issued += 1
        if scenario == .rateLimited { throw ServiceError.rateLimited(30) }
        guard device != source.deviceID, !device.isEmpty else { throw ServiceError.malformed }
        applicant = device
        return ConnectChallenge(code: "000321", secret: "challenge-" + device)
    }

    func approve(_ code: String, as session: ServerSession) throws {
        guard session == source, validated.contains(source), applicant != nil,
              code == "000321" else { throw ServiceError.invalidCode }
        approvals += 1
    }

    func consume(_ challenge: ConnectChallenge, device: String) async throws -> ServerSession {
        guard applicant == device, approvals > 0, challenge.secret == "challenge-" + device else {
            throw ServiceError.invalidCode
        }
        applicant = nil
        if scenario == .delayed {
            await withCheckedContinuation { pending = $0 }
        }
        didReturn = true
        return ServerSession(
            server: scenario == .otherMount ? source.server.appendingPathComponent("other") : source.server,
            deviceID: scenario == .otherDevice ? source.deviceID : device,
            userID: scenario == .otherProfile ? "different-profile" : source.userID,
            name: "Fixture", token: scenario == .reusedToken ? source.token : UUID().uuidString
        )
    }

    func release() { pending?.resume(); pending = nil }
    func recordLogout(_ session: ServerSession) { logouts.append(session) }
}

private struct SignInClient: ConnectionService {
    let backend: SignInServer
    let server: URL
    let device: String
    let session: ServerSession?

    private func authenticated() throws -> ServerSession {
        guard let session, session.server == server, session.deviceID == device else {
            throw ServiceError.unauthorized
        }
        return session
    }

    func currentUser() async throws -> ServerSession {
        try await backend.validate(authenticated())
    }

    func initiate() async throws -> ConnectChallenge {
        guard session == nil, server == backend.source.server else { throw ServiceError.malformed }
        return try await backend.request(device)
    }

    func authorize(code: String) async throws {
        try await backend.approve(code, as: authenticated())
    }

    func poll(_ challenge: ConnectChallenge) async throws -> ServerSession? {
        guard session == nil, server == backend.source.server else { throw ServiceError.malformed }
        return try await backend.consume(challenge, device: device)
    }

    func logout() async throws { try await backend.recordLogout(authenticated()) }
}

@MainActor
final class AutomaticSignInTests: XCTestCase {
    private let source = ServerSession(server: URL(string: "https://media.invalid/tenant/jellyfin")!,
                                       deviceID: "origin", userID: "profile", name: "Fixture", token: "fixture")

    private func start(_ local: LocalSessions, _ cloud: SyncedSessions, _ backend: SignInServer) -> Account {
        let account = Account(vault: local, cloud: cloud, interval: .milliseconds(1)) {
            SignInClient(backend: backend, server: $0, device: $1, session: $2)
        }
        account.start()
        return account
    }

    private func until(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for account state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testNewInstallationGetsItsOwnVerifiedSessionOnce() async throws {
        let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source)
        let account = start(local, cloud, server)
        account.start()
        try await until { account.phase == .ready }
        let signed = try XCTUnwrap(account.session)
        let saved = await local.value, shared = await cloud.value, writes = await local.writes
        let validations = await server.validated, requests = await server.issued, approvals = await server.approvals
        XCTAssertEqual(signed.server, source.server)
        XCTAssertEqual(signed.userID, source.userID)
        XCTAssertNotEqual(signed.token, source.token)
        XCTAssertNotEqual(signed.deviceID, source.deviceID)
        XCTAssertEqual(saved, signed)
        XCTAssertEqual(shared, source)
        XCTAssertEqual(validations.first, source)
        XCTAssertEqual(validations.last, signed)
        XCTAssertEqual([requests, approvals, writes], [1, 1, 1])
    }

    func testExistingSessionWorksWhenCloudIsUnavailable() async throws {
        let local = LocalSessions(source), server = SignInServer(source)
        let account = start(local, SyncedSessions(unavailable: true), server)
        try await until { account.phase == .ready }
        XCTAssertEqual(account.session, source)
        let requests = await server.issued, writes = await local.writes
        XCTAssertEqual([requests, writes], [0, 0])
    }

    func testInvalidSourceCannotAuthorizeOrEraseAnything() async throws {
        let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source, .invalidSource)
        let account = start(local, cloud, server)
        try await until { account.phase != .restoring }
        let requests = await server.issued, writes = await local.writes, edits = await cloud.mutations
        XCTAssertNil(account.session)
        XCTAssertEqual([requests, writes, edits], [0, 0, 0])
    }

    func testProfileMountDeviceAndTokenMustMatchExpectedExchange() async throws {
        for scenario in [SignInServer.Scenario.otherProfile, .otherMount, .otherDevice, .reusedToken, .invalidDestination] {
            let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source, scenario)
            let account = start(local, cloud, server)
            try await until { account.phase != .restoring && account.phase != .saving }
            let writes = await local.writes, edits = await cloud.mutations, approvals = await server.approvals
            XCTAssertNil(account.session, "\(scenario)")
            XCTAssertEqual([approvals, writes, edits], [1, 0, 0], "\(scenario)")
        }
    }

    func testRateLimitDoesNotLoopOrSaveTheSourceSession() async throws {
        let local = LocalSessions(), server = SignInServer(source, .rateLimited)
        let account = start(local, SyncedSessions(source), server)
        try await until { account.phase != .restoring }
        let requests = await server.issued, approvals = await server.approvals, writes = await local.writes
        XCTAssertNil(account.session)
        XCTAssertEqual([requests, approvals, writes], [1, 0, 0])
    }

    func testSignOutPersistsAcrossRelaunchUntilExplicitCloudSignIn() async throws {
        let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source)
        let first = start(local, cloud, server)
        try await until { first.phase == .ready }
        let previous = try XCTUnwrap(first.session)
        await first.signOut()
        let second = start(local, cloud, server)
        try await until { second.phase == .welcome }
        let loggedOut = await server.logouts, shared = await cloud.value, requests = await server.issued
        XCTAssertEqual(loggedOut, [previous])
        XCTAssertEqual(shared, source)
        XCTAssertEqual(requests, 1)
        second.useCloud()
        try await until { second.phase == .ready }
        let suppression = await cloud.isSuppressed()
        XCTAssertFalse(suppression)
        XCTAssertNotEqual(second.session?.deviceID, previous.deviceID)
    }

    func testCancelledExchangeCannotReplaceDemoWithLateReply() async throws {
        let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source, .delayed)
        let account = start(local, cloud, server)
        try await until { await server.isWaiting }
        account.cancel()
        account.useDemo()
        await server.release()
        try await until { await server.didReturn }
        await Task.yield()
        let writes = await local.writes
        XCTAssertTrue(account.isDemo)
        XCTAssertEqual(writes, 0)
    }

    func testKeychainDeliveryAfterLaunchStartsOnlyOneExchange() async throws {
        let cloud = SyncedSessions(), server = SignInServer(source)
        let account = start(LocalSessions(), cloud, server)
        try await until { account.phase == .welcome }
        await cloud.add(source)
        account.resumeIfNeeded()
        account.resumeIfNeeded()
        try await until { account.phase == .ready }
        let issued = await server.issued
        XCTAssertEqual(issued, 1)
        XCTAssertEqual(account.session?.userID, source.userID)
    }

    func testRemovalDuringPairingPreventsLocalSignIn() async throws {
        let local = LocalSessions(), cloud = SyncedSessions(source), server = SignInServer(source, .delayed)
        let account = start(local, cloud, server)
        try await until { await server.isWaiting }
        await cloud.remove(source)
        await server.release()
        try await until { account.phase == .welcome }
        let writes = await local.writes
        XCTAssertEqual(writes, 0)
        XCTAssertNil(account.session)
    }

    func testEnablingAndDisablingTouchesOnlyDedicatedSyncedSession() async throws {
        let local = LocalSessions(source), cloud = SyncedSessions(), server = SignInServer(source)
        let account = start(local, cloud, server)
        try await until { account.phase == .ready }
        await account.checkCloud()
        XCTAssertEqual(account.cloudStatus, .off)
        let before = await cloud.mutations
        XCTAssertEqual(before, 0)
        await account.setCloudEnabled(true)
        XCTAssertEqual(account.cloudStatus, .on)
        let entry = await cloud.value
        let synced = try XCTUnwrap(entry)
        XCTAssertEqual(synced.server, source.server)
        XCTAssertEqual(synced.userID, source.userID)
        XCTAssertNotEqual(synced.deviceID, source.deviceID)
        XCTAssertNotEqual(synced.token, source.token)
        await account.setCloudEnabled(false)
        let remaining = await cloud.value, localEntry = await local.value
        XCTAssertEqual(account.cloudStatus, .off)
        XCTAssertNil(remaining)
        XCTAssertEqual(localEntry, source)
        XCTAssertEqual(account.session, source)
    }

    func testCannotReplaceOrRemoveAnotherProfileOrMount() async throws {
        let other = source.server.appendingPathComponent("other")
        for (url, profile) in [(source.server, "another"), (other, source.userID)] {
            let saved = ServerSession(server: url, deviceID: "other", userID: profile, name: "Fixture", token: "different")
            let cloud = SyncedSessions(saved), server = SignInServer(source)
            let account = start(LocalSessions(source), cloud, server)
            try await until { account.phase == .ready }
            await account.checkCloud()
            XCTAssertEqual(account.cloudStatus, .otherAccount)
            await account.setCloudEnabled(true)
            await account.setCloudEnabled(false)
            let changes = await cloud.mutations, requests = await server.issued
            XCTAssertEqual([changes, requests], [0, 0])
            XCTAssertEqual(account.session, source)
        }
    }

    func testDemoCannotPublishOrImportASession() async throws {
        let cloud = SyncedSessions(source, suppressed: true), server = SignInServer(source)
        let account = start(LocalSessions(), cloud, server)
        try await until { account.phase == .welcome }
        account.useDemo()
        await account.setCloudEnabled(true)
        await account.setCloudEnabled(false)
        account.useCloud()
        let edits = await cloud.mutations, requests = await server.issued
        XCTAssertTrue(account.isDemo)
        XCTAssertEqual([edits, requests], [0, 0])
    }
}
