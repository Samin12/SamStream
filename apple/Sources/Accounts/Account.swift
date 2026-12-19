// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

/// Account-level state stays above every navigation stack and display posture.
@MainActor @Observable
final class Account {
    enum Phase: Equatable {
        case restoring, welcome, requesting, waiting(String), saving, reconnect(String), ready
    }
    enum CloudStatus: Equatable { case checking, off, on, otherAccount, unavailable }
    private(set) var cloudStatus: CloudStatus = .checking
    private(set) var changingCloud = false
    private(set) var cloudMessage: String?
    @ObservationIgnored private let cloud: (any CloudSignInStoring)?
    @ObservationIgnored private var waitingForCloud = false
    @ObservationIgnored private var discovery: Task<Void, Never>?
    @ObservationIgnored private var checkingCloud = false
    typealias Factory = @Sendable (URL, String, ServerSession?) -> any ConnectionService
    private(set) var phase: Phase = .restoring
    private(set) var session: ServerSession?
    private(set) var changeID = UUID()
    private(set) var justConnected = false
    var serverText = ServerAddress.community
    var message: String?
    var supportsCloud: Bool { cloud != nil }
    var isDemo: Bool { phase == .ready && session == nil }

    @ObservationIgnored private let vault: any SessionStoring
    @ObservationIgnored private let client: Factory
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let lifetime: Duration
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var restored = false

    init(vault: any SessionStoring = SessionVault(), cloud: (any CloudSignInStoring)? = nil,
         interval: Duration = .seconds(2.5),
         lifetime: Duration = .seconds(600),
         client: @escaping Factory = { JellyfinClient(server: $0, deviceID: $1, session: $2) }) {
        self.vault = vault
        self.cloud = cloud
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
        stopDiscovery()
        work?.cancel()
        phase = .restoring
        message = nil
        work = Task {
            var prior: ServerSession?
            do {
                let saved = try await vault.load()
                prior = saved
                try Task.checkCancellation()
                guard let saved else {
                    await restoreCloud(manual: false)
                    return
                }
                serverText = saved.server.absoluteString
                let valid = try await client(saved.server, saved.deviceID, saved).currentUser()
                try Task.checkCancellation()
                guard saved.sameLogin(as: valid) else { throw ServiceError.unauthorized }
                activate(valid)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? ServiceError == .unauthorized {
                    // After the expired login is cleared there is no longer a
                    // local profile to compare against on the next launch.
                    // Keep other iCloud profiles out until an explicit sign-in.
                    let canRenew = await cloud?.isSuppressed() == false
                    guard !Task.isCancelled else { return }
                    await cloud?.setSuppressed(true)
                    do { try await vault.clear() }
                    catch {
                        if canRenew { await cloud?.setSuppressed(false) }
                        if !Task.isCancelled { phase = .reconnect(displayMessage(error)) }
                        return
                    }
                    guard !Task.isCancelled else { return }
                    if canRenew, let prior {
                        await restoreCloud(manual: false, replacing: prior)
                    } else {
                        phase = .welcome
                        message = displayMessage(error)
                    }
                } else { phase = .reconnect(displayMessage(error)) }
            }
        }
    }

    func beginServerEdit() {
        guard phase == .welcome else { return }
        stopDiscovery()
        work?.cancel()
    }

    func connect() {
        guard phase == .welcome else { return }
        stopDiscovery()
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
                        await cloud?.setSuppressed(false)
                        activate(signed, justConnected: true)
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
        stopDiscovery()
        work?.cancel()
        message = nil
        phase = .welcome
    }

    func useDemo() {
        guard phase == .welcome else { return }
        work?.cancel()
        activate(nil)
    }

    private func activate(_ value: ServerSession?, justConnected: Bool = false) {
        stopDiscovery()
        self.justConnected = justConnected
        cloudMessage = nil
        cloudStatus = .checking
        session = value
        changeID = UUID()
        message = nil
        phase = .ready
    }

    func signOut() async {
        guard !changingCloud, phase != .saving else { return }
        stopDiscovery()
        work?.cancel()
        message = nil
        if !isDemo {
            // A deliberate sign-out must survive relaunch, even if this
            // device still has the shared item in iCloud Keychain.
            let wasSuppressed = await cloud?.isSuppressed() ?? false
            await cloud?.setSuppressed(true)
            do { try await vault.clear() }
            catch {
                await cloud?.setSuppressed(wasSuppressed)
                message = displayMessage(error)
                return
            }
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

extension Account {
    /// Quick Connect is a one-time exchange. The code authorized here comes
    /// only from this call, never the clipboard, a notification or a synced code.
    private func freshSession(from source: ServerSession) async throws -> ServerSession {
        guard source.validForAutomaticSignIn else { throw ServiceError.malformed }
        let authorizer = client(source.server, source.deviceID, source)
        let confirmed = try await authorizer.currentUser()
        try Task.checkCancellation()
        guard confirmed.sameLogin(as: source) else { throw ServiceError.unauthorized }

        let newID = UUID().uuidString
        let receiver = client(source.server, newID, nil)
        let challenge = try await receiver.initiate()
        try Task.checkCancellation()
        guard challenge.code.utf8.count == 6, challenge.code.utf8.allSatisfy({ (48...57).contains($0) }),
              !challenge.secret.isEmpty else { throw ServiceError.malformed }
        try await authorizer.authorize(code: challenge.code)
        for attempt in 0..<4 {
            if attempt != 0 { try await Task.sleep(for: interval) }
            try Task.checkCancellation()
            guard let issued = try await receiver.poll(challenge) else { continue }
            try Task.checkCancellation()
            guard issued.sameProfile(as: source), issued.validForAutomaticSignIn, issued.deviceID == newID,
                  issued.deviceID != source.deviceID, issued.token != source.token else { throw ServiceError.malformed }
            let verified = try await client(issued.server, newID, issued).currentUser()
            try Task.checkCancellation()
            guard issued.sameLogin(as: verified) else { throw ServiceError.unauthorized }
            return verified
        }
        throw ServiceError.expiredCode
    }

    func checkCloud() async {
        guard !changingCloud, let current = session, let cloud else { return }
        let id = changeID
        do {
            let saved = try await cloud.load()
            guard changeID == id, !changingCloud else { return }
            if let saved {
                cloudStatus = saved.sameProfile(as: current) ? .on : .otherAccount
            } else { cloudStatus = .off }
        } catch {
            if changeID == id && !changingCloud { cloudStatus = .unavailable }
        }
    }

    func setCloudEnabled(_ enabled: Bool) async {
        guard !changingCloud, phase == .ready, let current = session, let cloud else { return }
        changingCloud = true
        cloudMessage = nil
        defer { changingCloud = false }
        do {
            let saved = try await cloud.load()
            if let saved, !saved.sameProfile(as: current) {
                cloudStatus = .otherAccount
                return
            }
            if enabled {
                if saved == nil {
                    let separate = try await freshSession(from: current)
                    try Task.checkCancellation()
                    try await cloud.add(separate)
                    guard let readBack = try await cloud.load(), readBack.sameLogin(as: separate) else {
                        throw SessionStorageError.save
                    }
                }
                await cloud.setSuppressed(false)
                cloudStatus = .on
                cloudMessage = "Saved to Keychain. Keep Passwords & Keychain on in iCloud settings on each device."
            } else {
                if let saved { try await cloud.remove(saved) }
                cloudStatus = .off
                cloudMessage = "Automatic sign-in is off. Devices already signed in keep their own sessions."
            }
        } catch {
            // A network or Keychain failure here must never disturb local viewing.
            cloudMessage = displayMessage(error)
            do {
                if let stored = try await cloud.load() {
                    cloudStatus = stored.sameProfile(as: current) ? .on : .otherAccount
                } else { cloudStatus = .off }
            } catch { cloudStatus = .unavailable }
        }
    }

    func useCloud() {
        guard phase == .welcome, session == nil else { return }
        stopDiscovery()
        work?.cancel()
        message = nil
        phase = .restoring
        work = Task { await restoreCloud(manual: true) }
    }

    private func stopDiscovery() {
        waitingForCloud = false
        discovery?.cancel()
        discovery = nil
    }

    /// iCloud can deliver the item after the welcome screen appears. Only
    /// poll the local Keychain, stop when the user chooses another flow.
    private func watchForCloud() {
        guard !waitingForCloud, cloud != nil else { return }
        waitingForCloud = true
        discovery = Task { [weak self] in
            for _ in 0..<24 {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.waitingForCloud else { return }
                self.resumeIfNeeded()
            }
        }
    }

    func resumeIfNeeded() {
        guard waitingForCloud, !checkingCloud, phase == .welcome, session == nil else { return }
        checkingCloud = true
        work = Task {
            defer { checkingCloud = false }
            await restoreCloud(manual: false)
        }
    }

    private func restoreCloud(manual: Bool, replacing prior: ServerSession? = nil) async {
        guard let cloud else { phase = .welcome; return }
        do {
            if !manual, prior == nil, await cloud.isSuppressed() {
                if !Task.isCancelled { phase = .welcome }
                return
            }
            try Task.checkCancellation()
            let source = try await cloud.load()
            try Task.checkCancellation()
            if let prior, source?.sameProfile(as: prior) != true {
                phase = .welcome
                message = ServiceError.unauthorized.localizedDescription
                return
            }
            guard let source else {
                phase = .welcome
                if manual {
                    message = "No saved iCloud sign-in yet. On a signed-in device, turn on Automatic sign-in under You."
                }
                watchForCloud()
                return
            }
            stopDiscovery()
            phase = .restoring
            let issued = try await freshSession(from: source)
            try Task.checkCancellation()
            // Respect a concurrent removal or account change during pairing.
            guard let current = try await cloud.load(), source.sameLogin(as: current) else {
                throw ServiceError.unauthorized
            }
            try Task.checkCancellation()
            phase = .saving
            try await vault.save(issued)
            await cloud.setSuppressed(false)
            serverText = issued.server.absoluteString
            activate(issued)
        } catch {
            guard !Task.isCancelled else { return }
            stopDiscovery()
            phase = .welcome
            if error is SessionStorageError, !manual && error as? SessionStorageError == .read {
                // A new install without a provisioned iCloud Keychain stays
                // usable via normal Quick Connect and the offline demo.
                cloudStatus = .unavailable
            } else if error as? ServiceError == .unauthorized || error as? ServiceError == .expiredCode {
                message = "Your saved sign-in is no longer valid. Use Quick Connect to sign in again."
            } else {
                message = displayMessage(error)
            }
        }
    }
}
