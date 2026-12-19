// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Small, offline fixtures. Only these identifiers map to packaged resources.
/// Film and episode entries intentionally have separate playback histories.
struct DemoCatalog: Sendable {
    struct Short: Sendable {
        var id: String
        var title: String
        var subject: String
        var seconds: Double
        var summary: String
        var matroskaDetail: String? = nil

        var movie: MediaItem {
            MediaItem(
                id: id, name: title, kind: .movie,
                overview: summary,
                genres: ["Science", subject], duration: seconds,
                posterID: id, backdropID: id, trailer: preview
            )
        }

        var preview: URL? { DemoCatalog.file(id + "-sd", "mp4") }
    }

    struct Collection: Sendable {
        var id: String
        var title: String
        var summary: String
        var seasons: [[Short]]
    }

    let movies: [MediaItem]
    let shows: [MediaItem]
    let seasons: [MediaItem]
    let episodes: [MediaItem]
    let clips: [String: Short]

    static func file(_ name: String, _ ext: String) -> URL? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        return bundle.url(forResource: "demo-" + name, withExtension: ext)
    }

    init() {
        let disk = Short(
            id: "disk", title: "Lightfall", subject: "Black holes", seconds: 15,
            summary: "Circle a black hole and watch its gravity bend a disk of glowing gas into a ring."
        )
        let moon = Short(
            id: "moon", title: "Earthbound", subject: "Spaceflight", seconds: 30,
            summary: "Fly over the Moon’s far side, slip under its south pole and follow a tiny blue dot home.",
            matroskaDetail: "H.264 · AAC · English SRT and ASS"
        )
        let night = Short(
            id: "night", title: "Night Atlas", subject: "Earth", seconds: 20,
            summary: "A trail of city lights traces the shape of continents as Earth turns in the dark."
        )
        let flare = Short(
            id: "flare", title: "Fireline", subject: "The Sun", seconds: 20,
            summary: "A bright arc breaks across the face of the Sun in a time-lapse of the January 2012 solar flare."
        )
        let mars = Short(
            id: "mars", title: "Red Planet", subject: "Mars", seconds: 16,
            summary: "Skim craters and ridges on Mars in a flyover that uses color to show changes in elevation."
        )
        let pole = Short(
            id: "pole", title: "Shadowlands", subject: "The Moon", seconds: 24,
            summary: "Watch the Sun skim the horizon and throw long shadows across the Moon’s south pole."
        )
        let rising = Short(
            id: "rising", title: "Earthrise", subject: "Apollo", seconds: 20,
            summary: "On December 24, 1968, Earth rose above the lunar horizon. See the view recreated from Apollo 8.",
            matroskaDetail: "HEVC Main 10 · AC-3 · English ASS"
        )
        let shorts = [disk, moon, night, flare, mars, pole, rising]
        let collections = [
            Collection(
                id: "worlds", title: "Worlds in Motion",
                summary: "Visit Earth by day and by night, then head out to the rugged landscapes of Mars and the Moon.",
                seasons: [[moon, night], [mars, pole]]
            ),
            Collection(
                id: "light", title: "Extreme Light",
                summary: "Follow light from the surface of our star to the edge of a black hole.",
                seasons: [[flare, disk]]
            ),
            Collection(
                id: "lunar", title: "Lunar Stories",
                summary: "See Earth rise from lunar orbit and follow the shadows as the Sun circles the south pole.",
                seasons: [[rising, pole]]
            )
        ]
        var shows: [MediaItem] = []
        var seasons: [MediaItem] = []
        var episodes: [MediaItem] = []
        var clips = Dictionary(uniqueKeysWithValues: shorts.map { ($0.id, $0) })
        for series in collections {
            let show = MediaItem(
                id: series.id, name: series.title, kind: .series,
                overview: series.summary,
                genres: ["Science", "Anthology"], posterID: series.id, backdropID: series.id,
                trailer: series.seasons.first?.first?.preview
            )
            shows.append(show)
            for (s, selections) in series.seasons.enumerated() {
                let season = MediaItem(
                    id: "\(series.id)-s\(s + 1)", name: "Season \(s + 1)", kind: .season,
                    seriesID: series.id, seriesName: show.name, seasonNumber: s + 1,
                    posterID: series.id, backdropID: series.id
                )
                seasons.append(season)
                for (e, short) in selections.enumerated() {
                    let episode = MediaItem(
                        id: "\(season.id)-e\(e + 1)", name: short.title, kind: .episode,
                        overview: short.movie.overview, genres: short.movie.genres, duration: short.seconds,
                        seriesID: series.id, seriesName: show.name, seasonID: season.id,
                        seasonNumber: s + 1, episodeNumber: e + 1,
                        posterID: series.id, backdropID: short.id, trailer: short.preview
                    )
                    clips[episode.id] = short
                    episodes.append(episode)
                }
            }
        }
        movies = shorts.map(\.movie)
        self.shows = shows
        self.seasons = seasons
        self.episodes = episodes
        self.clips = clips
    }
}
