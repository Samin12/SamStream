// SPDX-License-Identifier: AGPL-3.0-only

/// Follow the episode that just played, even if its final progress report
/// hasn't reached the server or the viewer is rewatching an older season.
enum NextEpisode {
    static func after(_ current: MediaItem, service: any MediaService, skipPlayed: Bool = false) async throws -> MediaItem? {
        guard current.kind == .episode, current.playable, !current.id.isEmpty,
              let series = current.seriesID, !series.isEmpty else { return nil }

        func episodes(in seasonID: String, number: Int?) async throws -> [MediaItem] {
            try Task.checkCancellation()
            let page: [MediaItem]
            do {
                page = try await service.episodes(seriesID: series, seasonID: seasonID)
            } catch ServiceError.http(404) { return [] }
            catch ServiceError.unavailable { return [] }
            try Task.checkCancellation()
            // Jellyfin resolves SeasonId before the series in the path. Reject
            // mismatched results, especially for an old ID from watch history.
            var entries = page.filter { entry in
                guard entry.kind == .episode, !entry.id.isEmpty,
                      entry.seriesID == series || (entry.seriesID == nil && entry.seasonID == seasonID)
                else { return false }
                if let number, let actual = entry.seasonNumber { return actual == number }
                return entry.seasonID == nil || entry.seasonID == seasonID
            }
            // Keep server order when a season contains unnumbered entries.
            if entries.allSatisfy({ $0.episodeNumber != nil }) {
                entries.sort { ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0) }
            }
            return entries
        }

        var number = current.seasonNumber
        var located = false
        var visited = Set<String>()
        func followCurrent(in seasonID: String) async throws -> MediaItem? {
            visited.insert(seasonID)
            let page = try await episodes(in: seasonID, number: number)
            let index = page.firstIndex { $0.id == current.id } ?? page.firstIndex {
                number != nil && $0.seasonNumber == number &&
                    current.episodeNumber != nil && $0.episodeNumber == current.episodeNumber
            }
            guard let index else { return nil }
            located = true
            let anchor = page[index]
            number = number ?? anchor.seasonNumber
            let slot = anchor.episodeNumber ?? current.episodeNumber
            return page.dropFirst(index + 1).first { candidate in
                guard candidate.playable, candidate.id != current.id, !skipPlayed || !candidate.played else { return false }
                if let slot, let next = candidate.episodeNumber { return next > slot }
                return true
            }
        }

        // Usually this is the only request.
        if let id = current.seasonID, !id.isEmpty {
            if let next = try await followCurrent(in: id) { return next }
            if located && number == 0 { return nil }
        } else if number == nil { return nil }

        try Task.checkCancellation()
        let seasons = try await service.seasons(seriesID: series).filter {
            $0.kind == .season && !$0.isVirtual && !$0.id.isEmpty &&
                ($0.seriesID == nil || $0.seriesID == series)
        }
        try Task.checkCancellation()
        guard let start = number ?? seasons.first(where: { $0.id == current.seasonID })?.seasonNumber
        else { return nil }

        // A changed or missing season ID can be recovered by number. Don't
        // jump ahead if the series no longer contains the episode we watched.
        if !located {
            guard let season = seasons.first(where: { $0.seasonNumber == start && !visited.contains($0.id) })
            else { return nil }
            if let next = try await followCurrent(in: season.id) { return next }
        }
        guard located, start > 0 else { return nil }
        let later = seasons.filter { ($0.seasonNumber ?? 0) > start }
            .sorted { ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0) }
        for season in later where visited.insert(season.id).inserted {
            let page = try await episodes(in: season.id, number: season.seasonNumber)
            if let next = page.first(where: { $0.playable && $0.id != current.id && (!skipPlayed || !$0.played) }) { return next }
        }
        return nil
    }
}
