// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

/// Account-level state stays above every navigation stack and display posture.
@MainActor @Observable
final class Account {
    enum Phase: Equatable {
        case restoring, welcome, requesting, waiting(String), saving, reconnect(String), ready
    }
    typealias Factory = @Sendable (URL, String, ServerSession?) -> any ConnectionService
    private(set) var phase: Phase = .restoring
    private(set) var session: ServerSession?
    private(set) var changeID = UUID()
    var serverText = ServerAddress.community
    var message: String?
    var isDemo: Bool { phase == .ready && session == nil }

    @ObservationIgnored private let vault: any SessionStoring
    @ObservationIgnored private let client: Factory
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let lifetime: Duration
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var restored = false

    init(vault: any SessionStoring = SessionVault(), interval: Duration = .seconds(2.5),
         lifetime: Duration = .seconds(600),
         client: @escaping Factory = { JellyfinClient(server: $0, deviceID: $1, session: $2) }) {
        self.vault = vault
        self.client = client
        self.interval = interval
        self.lifetime = lifetime
    }

    func start() {
        guard !restored else { return }
        restored = true
        restore()
    }

    func restore() {
        work?.cancel()
        phase = .restoring
        message = nil
        work = Task {
            do {
                let saved = try await vault.load()
                try Task.checkCancellation()
                guard let saved else { phase = .welcome; return }
                serverText = saved.server.absoluteString
                let valid = try await client(saved.server, saved.deviceID, saved).currentUser()
                try Task.checkCancellation()
                activate(valid)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? ServiceError == .unauthorized {
                    do { try await vault.clear() }
                    catch { phase = .reconnect(displayMessage(error)); return }
                    phase = .welcome
                    message = displayMessage(error)
                } else { phase = .reconnect(displayMessage(error)) }
            }
        }
    }

    func connect() {
        guard phase == .welcome else { return }
        message = nil
        let server: URL
        do { server = try ServerAddress.parse(serverText) }
        catch { message = displayMessage(error); return }
        serverText = server.absoluteString
        work?.cancel()
        let device = UUID().uuidString
        let connection = client(server, device, nil)
        phase = .requesting
        work = Task {
            do {
                let challenge = try await connection.initiate()
                try Task.checkCancellation()
                phase = .waiting(challenge.code)
                let deadline = ContinuousClock.now + lifetime
                while ContinuousClock.now < deadline {
                    try await Task.sleep(for: interval)
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { break }
                    do {
                        guard let signed = try await connection.poll(challenge) else {
                            message = nil
                            continue
                        }
                        try Task.checkCancellation()
                        guard signed.server == server, signed.deviceID == device else { throw ServiceError.malformed }
                        phase = .saving
                        try await vault.save(signed)
                        activate(signed)
                        return
                    } catch ServiceError.rateLimited(let seconds) {
                        message = "Waiting for the server. We’ll try again shortly."
                        try await Task.sleep(until: min(deadline, ContinuousClock.now + .seconds(seconds)), clock: .continuous)
                    } catch ServiceError.offline {
                        message = "Connection lost. Retrying while this code is valid."
                    }
                }
                throw ServiceError.expiredCode
            } catch {
                guard !Task.isCancelled else { return }
                phase = .welcome
                message = displayMessage(error)
            }
        }
    }

    func cancel() {
        guard phase != .saving else { return }
        work?.cancel()
        message = nil
        phase = .welcome
    }

    func useDemo() {
        guard phase == .welcome else { return }
        work?.cancel()
        activate(nil)
    }

    private func activate(_ value: ServerSession?) {
        session = value
        changeID = UUID()
        message = nil
        phase = .ready
    }

    func signOut() async {
        work?.cancel()
        message = nil
        if !isDemo {
            do { try await vault.clear() }
            catch { message = displayMessage(error); return }
        }
        let oldSession = session
        session = nil
        changeID = UUID()
        phase = .welcome
        if let oldSession {
            // End only this app's session. A network outage must not block local sign-out.
            try? await client(oldSession.server, oldSession.deviceID, oldSession).logout()
        }
    }

    func authorize(_ input: String) async throws {
        guard let session else { throw ServiceError.unauthorized }
        let code = input.filter { !$0.isWhitespace }
        guard code.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw ServiceError.invalidCode }
        try await client(session.server, session.deviceID, session).authorize(code: code)
    }
}
