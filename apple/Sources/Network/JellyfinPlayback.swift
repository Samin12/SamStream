// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

private struct PlaybackInfo: Decodable {
    let MediaSources: [Source]?
    let PlaySessionId: String?
    let ErrorCode: String?
}

private struct Source: Decodable {
    struct Details: Decodable {
        struct UnsupportedSource: Decodable {}
        let id: String?
        let resolution: String?
        let quality: String?
        let encode: String?
        let filename: String?
        let size: Int64?
        let languages: [String]?
        let ytId: String?
        let torrent: UnsupportedSource?
        let usenet: UnsupportedSource?
    }
    /// Accept either a numeric index or its decimal-string representation.
    struct StreamIndex: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let data = try decoder.singleValueContainer()
            if let number = try? data.decode(Int.self) { value = number }
            else { value = (try? data.decode(String.self)).flatMap(Int.init) }
        }
    }
    /// A malformed auxiliary track must not discard the video or other captions.
    struct TrackEntry: Decodable {
        let track: Track?
        init(from decoder: Decoder) { track = try? Track(from: decoder) }
    }
    struct Track: Decodable {
        let `Type`: String?
        let Index: StreamIndex?
        let DisplayTitle: String?
        let Title: String?
        let Language: String?
        let DeliveryMethod: String?
        let IsExternal: Bool?
        let IsExternalUrl: Bool?
        let IsTextSubtitleStream: Bool?
        let IsDefault: Bool?
        let IsForced: Bool?
        let DeliveryUrl: String?
        let DeliveryURL: String?
        let Path: String?

        var label: String? {
            for text in [DisplayTitle, Title, Language].compactMap({ $0 }) {
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty, !line.contains("://"),
                      line.range(of: #"(?i)(api[_-]?key|token|password)\s*[:=]"#, options: .regularExpression) == nil
                else { continue }
                return String(line.prefix(100))
            }
            return nil
        }

        var forced: Bool {
            IsForced == true || PlaybackLanguage.forced([DisplayTitle, Title].compactMap { $0 }.joined(separator: " "))
        }
    }
    let Id: String?
    let Name: String?
    let Path: String?
    let `Type`: String?
    let Container: String?
    let Size: Int64?
    let RunTimeTicks: Double?
    let MediaStreams: [TrackEntry]?
    let DefaultSubtitleStreamIndex: StreamIndex?
    let RequiredHttpHeaders: [String: String?]?
    let SupportsDirectPlay: Bool?
    let aiostreams: Details?

    // The first row's Jellyfin Id is the item ID. Only the extension supplies
    // the actual version identity consistently across listing and selection.
    var sourceID: String? { aiostreams?.id ?? Id }

    var isDirect: Bool {
        Type?.lowercased() != "placeholder" && SupportsDirectPlay != false &&
            RequiredHttpHeaders?.isEmpty != false && aiostreams?.ytId == nil &&
            aiostreams?.torrent == nil && aiostreams?.usenet == nil
    }

    /// AIOStreams sometimes supplies only placeholder Audio rows and an
    /// unordered language list. Prefer actual track tags if any are present.
    private func languages(_ kind: String) -> [String] {
        var result = [String]()
        var tagged = false
        var untagged = false
        for entry in MediaStreams ?? [] {
            guard let track = entry.track, track.Type?.lowercased() == kind else { continue }
            // A synthetic row may concatenate multiple language names in a
            // single display title. It does not describe one particular track.
            let hint = kind == "audio" && (track.DisplayTitle?.contains(",") == true)
                ? track.Title : track.label
            guard let code = PlaybackLanguage.code(track.Language, title: hint ?? "") else {
                untagged = true
                continue
            }
            tagged = true
            guard !PlaybackLanguage.commentary(track.label ?? ""), !PlaybackLanguage.commentary(track.Title ?? ""),
                  kind != "subtitle" || !track.forced else { continue }
            if !result.contains(code) { result.append(code) }
        }
        if !tagged && kind == "audio" {
            untagged = false
            for language in aiostreams?.languages ?? [] {
                guard let code = PlaybackLanguage.code(language) else { untagged = true; continue }
                if !result.contains(code) { result.append(code) }
            }
        }
        // A second track with no tag may still be the requested language.
        if kind == "audio" && untagged && !result.isEmpty { result.append("und") }
        return result
    }

    var audioLanguages: [String] { languages("audio") }
    var subtitleLanguages: [String] { languages("subtitle") }

    var version: MediaVersion? {
        guard isDirect, let id = sourceID, !id.isEmpty else { return nil }
        if let path = Path, !path.isEmpty, let url = URL(string: path), url.scheme != nil,
           !JellyfinClient.isSecure(url) { return nil }
        // Unknown extensions, including HLS, sometimes arrive labeled "mkv".
        let native = ["mp4", "m4v", "mov", "m3u8"]
        let fileExtension = aiostreams?.filename.map { ($0 as NSString).pathExtension.lowercased() }
        let urlExtension = Path.flatMap { URL(string: $0)?.pathExtension.lowercased() }
        let known = native + ["mkv", "avi", "webm", "wmv", "ts", "flv", "m2ts"]
        let container = [urlExtension, fileExtension, Container?.lowercased()].compactMap { $0 }
            .first { known.contains($0) }
        let recommended = container.map { native.contains($0) } ?? false
        let size = (Size ?? aiostreams?.size).flatMap { bytes -> String? in
            guard bytes > 0 else { return nil }
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        let quality = aiostreams?.resolution ?? aiostreams?.quality
        let detail = [container?.uppercased(), aiostreams?.encode, size]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let first = Name?.split(whereSeparator: \.isNewline).first.map(String.init)
        let label = first.flatMap { line -> String? in
            guard !line.contains("://"), line.range(of: #"(?i)(api[_-]?key|token|password)\s*[:=]"#, options: .regularExpression) == nil else {
                return nil
            }
            return String(line.prefix(100))
        }
        return MediaVersion(
            id: id, name: label ?? quality ?? "Video", detail: detail,
            container: container, quality: quality, recommended: recommended,
            audioLanguages: audioLanguages, subtitleLanguages: subtitleLanguages
        )
    }
}

private struct PlaybackOptions: Encodable {
    let UserId: String
    let MediaSourceId: String?
    let IsPlayback: Bool?
    let Fresh: Bool?
    let Refresh: Bool?
    let SkipSubtitles: Bool?
    let AllVersions = true
    let DeviceProfile = [
        "DirectPlayProfiles": [
            ["Type": "Video", "Container": "mp4,m4v,mov", "VideoCodec": "h264,hevc", "AudioCodec": "aac,mp3,ac3,eac3,alac"],
            ["Type": "Video", "Container": "m3u8", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3"],
            ["Type": "Video", "Container": "mkv", "VideoCodec": "h264,hevc,vp9,av1",
             "AudioCodec": "aac,ac3,eac3,mp3,opus,flac,vorbis,dts"]
        ],
        "SubtitleProfiles": [["Format": "vtt", "Method": "External"]]
    ]
}

extension JellyfinClient {
    private func playbackInfo(
        itemID: String, versionID: String? = nil, refresh: Bool = false
    ) async throws -> PlaybackInfo {
        let user = try signedIn.userID
        var query = ["userId": user]
        let listing = versionID == nil
        if listing {
            query["MediaSourceFields"] = "Id,Name,Type,Path,Container,Size,RequiredHttpHeaders,SupportsDirectPlay,MediaStreams,aiostreams"
        }
        let options = PlaybackOptions(
            UserId: user, MediaSourceId: versionID, IsPlayback: listing ? nil : true, Fresh: listing ? true : nil,
            Refresh: refresh ? true : nil, SkipSubtitles: listing ? true : nil
        )
        let data = try await send(
            ["Items", itemID, "PlaybackInfo"], method: "POST", query: query,
            body: JSONEncoder().encode(options), timeout: 90
        )
        let info = try decode(PlaybackInfo.self, data)
        guard info.ErrorCode?.isEmpty != false else { throw ServiceError.noStream }
        return info
    }

    func versions(itemID: String, refresh: Bool) async throws -> [MediaVersion] {
        let info = try await playbackInfo(itemID: itemID, refresh: refresh)
        var seen = Set<String>()
        let versions = (info.MediaSources ?? []).compactMap(\.version).filter { seen.insert($0.id).inserted }
        guard !versions.isEmpty else { throw ServiceError.noStream }
        return versions
    }

    func resolve(itemID: String, versionID: String) async throws -> ResolvedStream {
        let info = try await playbackInfo(itemID: itemID, versionID: versionID)
        // A stale ID may yield the entire current list. Never silently substitute
        // the first result for the exact version the viewer chose.
        guard let source = info.MediaSources?.first(where: { entry in
            guard let id = entry.sourceID else { return false }
            return Self.sameID(id, versionID)
        }) else {
            throw ServiceError.noStream
        }
        guard source.isDirect else { throw ServiceError.unsupported }
        let token = try signedIn.token
        let playID = info.PlaySessionId == token ? "" : (info.PlaySessionId ?? "")
        let url: URL
        if let path = source.Path, !path.isEmpty, let direct = URL(string: path), direct.scheme != nil {
            guard Self.isSecure(direct) else { throw ServiceError.unsafeURL }
            let values = URLComponents(url: direct, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard !values.contains(where: { $0.value == token }) else { throw ServiceError.unsafeURL }
            url = direct
        } else {
            // The AIOStreams stream route locates the selection by its play
            // session and media-source memo. No API key belongs in an AVURLAsset.
            guard !playID.isEmpty else { throw ServiceError.noStream }
            url = try endpoint(["Videos", itemID, "stream"], query: [
                "static": "true", "MediaSourceId": versionID, "PlaySessionId": playID
            ])
        }
        var seen = Set<String>()
        let tracks = (source.MediaStreams ?? []).compactMap { entry -> SubtitleTrack? in
            guard let track = entry.track else { return nil }
            return subtitleTrack(track, itemID: itemID, versionID: versionID, playID: playID,
                                 defaultIndex: source.DefaultSubtitleStreamIndex?.value)
        }.filter { seen.insert($0.id).inserted }
        return ResolvedStream(
            url: url, sourceID: versionID, playSessionID: playID, subtitles: tracks,
            duration: max(0, source.RunTimeTicks ?? 0) / 10_000_000,
            audioLanguages: source.audioLanguages, subtitleLanguages: source.subtitleLanguages
        )
    }

    private func subtitleTrack(
        _ track: Source.Track, itemID: String, versionID: String, playID: String, defaultIndex: Int?
    ) -> SubtitleTrack? {
        guard track.Type?.lowercased() == "subtitle", track.IsTextSubtitleStream != false,
              track.DeliveryMethod?.lowercased() != "embed" else { return nil }

        // AIOStreams' delivery index is stable (usually 1000+). It is independent
        // of the file's stream index, which can change after a media probe.
        let addresses = [track.DeliveryUrl, track.DeliveryURL, track.Path].compactMap { $0 }.filter { !$0.isEmpty }
        let segments: [String]
        if let route = addresses.compactMap(subtitleRoute).first(where: {
            Self.sameID($0[1], itemID) && Self.sameID($0[2], versionID)
        }) {
            segments = route
        } else if addresses.isEmpty, track.IsExternalUrl != true,
                  track.IsExternal == true || track.DeliveryMethod?.lowercased() == "external",
                  let index = track.Index?.value, index >= 0, index < 1_000 {
            // Older responses may give only an external stream index. The
            // server explicitly accepts these below its stable-offset range.
            segments = ["Videos", itemID, versionID, "Subtitles", String(index), "0", "Stream.vtt"]
        } else { return nil }

        // Never forward a supplied query, including the client's echoed ApiKey.
        let query = playID.isEmpty ? [:] : ["PlaySessionId": playID]
        guard let url = try? endpoint(segments, query: query) else { return nil }
        let language = track.Language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = language.flatMap { value in
            value.range(of: #"^[a-zA-Z]{2,12}([_-][a-zA-Z0-9]{1,8})*$"#, options: .regularExpression) == nil
                ? nil : value
        }
        // AIOStreams marks every external IsDefault=false. The profile's
        // selection is a MediaStream.Index, never the URL's 1000+ offset.
        let preferred = defaultIndex.flatMap { $0 >= 0 ? $0 : nil }
        let isDefault = preferred.map { track.Index?.value == $0 } ?? (track.IsDefault == true)
        return SubtitleTrack(
            id: segments[4], name: track.label ?? "Subtitles", url: url, format: "vtt",
            language: code, isForced: track.forced, isDefault: isDefault
        )
    }

    private static func sameID(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        // Jellyfin also writes its 32 hexadecimal IDs as hyphenated UUIDs.
        func hex(_ value: String) -> String? {
            guard value.count == 32 || UUID(uuidString: value) != nil else { return nil }
            let digits = value.replacingOccurrences(of: "-", with: "")
            guard digits.count == 32, digits.allSatisfy(\.isHexDigit) else { return nil }
            return digits.lowercased()
        }
        guard let id = hex(lhs) else { return false }
        return id == hex(rhs)
    }

    /// Accept only the server's caption endpoint. The web client receives
    /// /Videos/... relative to its API mount. Other builds include the mount or
    /// a full HTTPS URL. Reconstruct every request against the signed-in base.
    private func subtitleRoute(_ raw: String) -> [String]? {
        guard let parts = URLComponents(string: raw), parts.fragment == nil,
              parts.user == nil, parts.password == nil, !raw.hasPrefix("//"),
              !parts.path.contains("//"), !parts.path.contains("\\"),
              parts.percentEncodedPath.range(of: #"(?i)%(?:2f|5c|2e|25)"#, options: .regularExpression) == nil
        else { return nil }
        let absolute = parts.scheme != nil || parts.host != nil
        if absolute {
            guard parts.scheme?.lowercased() == "https",
                  parts.host?.lowercased() == server.host?.lowercased(),
                  (parts.port ?? 443) == (server.port ?? 443) else { return nil }
        }
        let mount = server.path.split(separator: "/").map(String.init)
        var route = parts.path.split(separator: "/").map(String.init)
        if route.starts(with: mount) { route.removeFirst(mount.count) }
        else if absolute { return nil }

        func decimal(_ text: String) -> Bool {
            !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) } && Int(text) != nil
        }
        let formats = ["vtt", "webvtt", "srt", "subrip", "ass", "ssa", "js", "json"]
        guard route.count == 6 || route.count == 7, route[0].lowercased() == "videos",
              route[3].lowercased() == "subtitles", decimal(route[4]),
              route.count == 6 || decimal(route[5]),
              formats.contains(where: { route.last?.lowercased() == "stream." + $0 })
        else { return nil }
        route[0] = "Videos"
        route[3] = "Subtitles"
        route[route.count - 1] = "Stream.vtt"
        return route
    }

    func subtitle(_ track: SubtitleTrack) async throws -> Data {
        guard let route = subtitleRoute(track.url.absoluteString), route[4] == track.id else {
            throw ServiceError.unsafeURL
        }
        let items = URLComponents(url: track.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let playID = items.first { $0.name == "PlaySessionId" }?.value
        let query = playID.map { ["PlaySessionId": $0] } ?? [:]
        guard try endpoint(route, query: query) == track.url else { throw ServiceError.unsafeURL }
        return try await send(route, query: query, kind: .subtitles)
    }
}

private struct WatchReport: Encodable {
    let ItemId: String
    let MediaSourceId: String
    let PlaySessionId: String?
    let PositionTicks: Int64
    let RunTimeTicks: Int64?
    let IsPaused: Bool
    let CanSeek = true
    let PlayMethod: String
    let EventName: String?
}

extension JellyfinClient {
    func report(_ update: PlaybackUpdate) async throws {
        func ticks(_ seconds: Double) -> Int64 {
            let raw = (seconds * 10_000_000).rounded()
            guard raw.isFinite, raw > 0, raw < Double(Int64.max) else { return 0 }
            return Int64(raw)
        }
        let duration = ticks(update.duration)
        let position = update.finished && duration > 0 ? duration : ticks(update.position)
        var path = ["Sessions", "Playing"]
        switch update.event {
        case .started: break
        case .progress: path.append("Progress")
        case .stopped: path.append("Stopped")
        }
        let body = WatchReport(
            ItemId: update.itemID, MediaSourceId: update.sourceID,
            PlaySessionId: update.playSessionID.isEmpty ? nil : update.playSessionID,
            PositionTicks: position, RunTimeTicks: duration > 0 ? duration : nil, IsPaused: update.paused,
            PlayMethod: update.playMethod, EventName: update.event == .progress ? update.reason.rawValue : nil
        )
        try await send(path, method: "POST", body: JSONEncoder().encode(body), timeout: 12)
    }
}
