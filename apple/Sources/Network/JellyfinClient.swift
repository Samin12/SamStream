// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The API mount is part of a session's identity. A server edit cannot reuse the
/// previous mount's bearer token, even on another path on the same host.
struct JellyfinClient: ConnectionService, MediaService {
    let server: URL
    let deviceID: String
    private let session: ServerSession?
    private let urlSession: URLSession
    let includeServerActivity: Bool

    init(
        server: URL, deviceID: String, session: ServerSession? = nil,
        urlSession: URLSession = JellyfinClient.makeSession(), includeServerActivity: Bool = true
    ) {
        self.server = server
        self.deviceID = deviceID
        self.session = session
        self.urlSession = urlSession
        self.includeServerActivity = includeServerActivity
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }

    var signedIn: ServerSession {
        get throws {
            guard let session, session.server == server, session.deviceID == deviceID,
                  !session.userID.isEmpty, !session.token.isEmpty else {
                throw ServiceError.unauthorized
            }
            return session
        }
    }

    // AIOStreams profile conditions can select sources by these hints. Use a
    // generic device label, never a user's personal device or computer name.
    #if os(macOS)
    private static let device = "Mac"
    private static let platform = "macos"
    #else
    private static let device = "iPhone or iPad"
    private static let platform = "ios"
    #endif

    /// Jellyfin's MediaBrowser parser form-decodes each value, including '+'.
    private func authorization(authenticated: Bool) throws -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        var fields = [("Client", "SamStream"), ("Device", Self.device), ("DeviceId", deviceID), ("Version", version)]
        if authenticated { fields.append(("Token", try signedIn.token)) }
        let alphabet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return "MediaBrowser " + fields.map { name, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: alphabet) ?? ""
            return "\(name)=\"\(encoded)\""
        }.joined(separator: ", ")
    }

    static func isSecure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
            url.user == nil && url.password == nil
    }

    func endpoint(_ path: [String], query: [String: String] = [:]) throws -> URL {
        guard Self.isSecure(server), server.query == nil, server.fragment == nil,
              var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            throw ServiceError.invalidServer
        }
        guard !path.isEmpty, path.allSatisfy({ segment in
            !segment.isEmpty && segment != "." && segment != ".." &&
                segment.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\%").union(.controlCharacters)) == nil
        }) else { throw ServiceError.unsafeURL }

        if !parts.path.hasSuffix("/") { parts.path += "/" }
        parts.path += path.joined(separator: "/")
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves '+' literal. Express reads it as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw ServiceError.invalidServer }
        return url
    }

    enum ResponseKind { case json, artwork, subtitles }

    @discardableResult
    func send(
        _ path: [String], method: String = "GET", query: [String: String] = [:],
        body: Data? = nil, authenticated: Bool = true, kind: ResponseKind = .json,
        timeout: TimeInterval = 25
    ) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: try endpoint(path, query: query), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(try authorization(authenticated: authenticated), forHTTPHeaderField: "Authorization")
        request.setValue("SamStream", forHTTPHeaderField: "X-AIOStreams-Client")
        request.setValue(Self.device, forHTTPHeaderField: "X-AIOStreams-Device")
        request.setValue(Self.platform, forHTTPHeaderField: "X-AIOStreams-Platform")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        if kind == .json { request.setValue("application/json", forHTTPHeaderField: "Accept") }

        let result: (Data, URLResponse)
        do {
            result = try await urlSession.data(for: request, delegate: RedirectPolicy(artwork: kind == .artwork))
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            // Underlying network errors often contain a complete URL, including
            // the Quick Connect secret. Surface only the category to the UI.
            throw ServiceError.offline
        }
        try Task.checkCancellation()
        guard let response = result.1 as? HTTPURLResponse else { throw ServiceError.malformed }
        switch response.statusCode {
        case 200..<300:
            let maxBytes = kind == .subtitles ? 5 * 1024 * 1024 : 25 * 1024 * 1024
            guard result.0.count <= maxBytes else { throw ServiceError.malformed }
            return result.0
        case 300..<400: throw ServiceError.unsafeURL
        case 401: throw ServiceError.unauthorized
        case 429:
            let retry = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 15
            throw ServiceError.rateLimited(min(max(retry, 1), 86_400))
        case 502, 504, 520...524, 530: throw ServiceError.offline
        default: throw ServiceError.http(response.statusCode)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ServiceError.malformed }
    }
}

/// API redirects could replay a sign-in secret, request body, or Authorization
/// header. The only exception is artwork, which AIOStreams normally redirects
/// to a CDN. Reconstruct an anonymous GET for each hop, including same-origin.
final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    let artwork: Bool
    init(artwork: Bool) { self.artwork = artwork }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard artwork, let url = request.url, JellyfinClient.isSecure(url) else {
            completionHandler(nil)
            return
        }
        var anonymous = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        anonymous.httpShouldHandleCookies = false
        completionHandler(anonymous)
    }
}

extension JellyfinClient {
    private struct Challenge: Decodable {
        let Code: String
        let Secret: String
        let DeviceId: String?
        let Authenticated: Bool?
    }
    private struct PollStatus: Decodable {
        let Authenticated: Bool
        let DeviceId: String?
        let Code: String?
        let Secret: String?
    }
    private struct Approval: Encodable { let Secret: String }
    private struct User: Decodable { let Id: String; let Name: String? }
    private struct SessionInfo: Decodable {
        let DeviceId: String?
        let UserId: String?
    }
    private struct Authentication: Decodable {
        let User: JellyfinClient.User
        let AccessToken: String
        let SessionInfo: JellyfinClient.SessionInfo?
    }

    /// Earlier Jellyfin versions may omit these echoes. A mismatch must
    /// stop the exchange, even if the authorization flag is true.
    private func matchesDevice(_ echoed: String?) -> Bool {
        guard let echoed else { return true }
        return echoed.caseInsensitiveCompare(deviceID) == .orderedSame
    }

    private static func validCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    func initiate() async throws -> ConnectChallenge {
        do {
            let enabled = try await send(["QuickConnect", "Enabled"], authenticated: false, timeout: 12)
            guard try decode(Bool.self, enabled) else { throw ServiceError.disabled }
            let data = try await send(["QuickConnect", "Initiate"], method: "POST", authenticated: false)
            let entry = try decode(Challenge.self, data)
            guard Self.validCode(entry.Code), !entry.Secret.isEmpty, entry.Authenticated != true,
                  matchesDevice(entry.DeviceId) else { throw ServiceError.malformed }
            return ConnectChallenge(code: entry.Code, secret: entry.Secret)
        } catch ServiceError.http(404) { throw ServiceError.disabled }
    }

    func poll(_ challenge: ConnectChallenge) async throws -> ServerSession? {
        do {
            let data = try await send(
                ["QuickConnect", "Connect"], query: ["secret": challenge.secret], authenticated: false
            )
            let status = try decode(PollStatus.self, data)
            guard matchesDevice(status.DeviceId), status.Code == nil || status.Code == challenge.code,
                  status.Secret == nil || status.Secret == challenge.secret else { throw ServiceError.malformed }
            guard status.Authenticated else { return nil }
            let result = try await send(
                ["Users", "AuthenticateWithQuickConnect"], method: "POST",
                body: try JSONEncoder().encode(Approval(Secret: challenge.secret)), authenticated: false
            )
            let auth = try decode(Authentication.self, result)
            guard !auth.AccessToken.isEmpty, !auth.User.Id.isEmpty, matchesDevice(auth.SessionInfo?.DeviceId),
                  auth.SessionInfo?.UserId == nil || auth.SessionInfo?.UserId == auth.User.Id else {
                throw ServiceError.malformed
            }
            return ServerSession(
                server: server, deviceID: deviceID, userID: auth.User.Id,
                name: auth.User.Name ?? "Profile", token: auth.AccessToken
            )
        } catch ServiceError.http(404) { throw ServiceError.expiredCode }
        catch ServiceError.unauthorized { throw ServiceError.expiredCode }
    }

    func currentUser() async throws -> ServerSession {
        let auth = try signedIn
        let user = try decode(User.self, await send(["Users", "Me"]))
        guard user.Id == auth.userID else { throw ServiceError.unauthorized }
        return ServerSession(
            server: server, deviceID: deviceID, userID: user.Id,
            name: user.Name ?? auth.name, token: auth.token
        )
    }

    func authorize(code: String) async throws {
        let digits = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validCode(digits) else { throw ServiceError.invalidCode }
        let data = try await send(["QuickConnect", "Authorize"], method: "POST", query: ["code": digits])
        guard try decode(Bool.self, data) else { throw ServiceError.invalidCode }
    }

    func logout() async throws {
        try await send(["Sessions", "Logout"], method: "POST", timeout: 8)
    }
}
