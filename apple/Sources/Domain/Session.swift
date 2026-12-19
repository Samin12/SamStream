// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

struct ServerSession: Codable, Equatable, Sendable {
    let server: URL
    let deviceID: String
    let userID: String
    let name: String
    let token: String
}

struct ConnectChallenge: Sendable {
    let code: String
    let secret: String
}

protocol ConnectionService: Sendable {
    func initiate() async throws -> ConnectChallenge
    /// nil while the user is entering the code on their other device.
    func poll(_ challenge: ConnectChallenge) async throws -> ServerSession?
    func currentUser() async throws -> ServerSession
    func authorize(code: String) async throws
    func logout() async throws
}

enum ServiceError: LocalizedError, Equatable {
    case invalidServer, offline, unauthorized, expiredCode, invalidCode, disabled
    case unavailable, noStream, malformed, unsafeURL, unsupported, missingArt
    case http(Int), rateLimited(Int)

    var errorDescription: String? {
        switch self {
        case .invalidServer: "Enter an HTTPS server address, including the Jellyfin path."
        case .offline: "Can’t reach the server. Check your connection and try again."
        case .unauthorized: "This session has expired. Sign in again to continue."
        case .expiredCode: "This code expired. Request a new code."
        case .invalidCode: "That code wasn’t recognized. Check the other device and try again."
        case .disabled: "Quick Connect isn’t available on this server."
        case .unavailable: "This title is no longer available on your server."
        case .noStream: "Your server didn’t return any playable versions. Try refreshing the list."
        case .malformed: "The server returned an unexpected response. Check the address and try again."
        case .unsafeURL: "The server returned an insecure address. Try another version."
        case .unsupported: "This format can’t be played on this device. Choose another version."
        case .missingArt: "No artwork available."
        case .http(let code): "The server couldn’t complete this request (\(code)). Try again."
        case .rateLimited(let seconds): "The server is busy. Try again in \(seconds) seconds."
        }
    }
}
