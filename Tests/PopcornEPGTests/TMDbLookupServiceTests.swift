//
//  TMDbLookupServiceTests.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
@testable import PopcornEPG
import Testing
import TMDb

struct TMDbLookupServiceTests {

    private typealias Fixtures = TMDbFixtures

    private static let movieAppendOptions: MovieAppendOption = [.releaseDates, .keywords, .watchProviders]
    private static let tvSeriesAppendOptions: TVSeriesAppendOption = [.contentRatings, .keywords, .watchProviders]

    // MARK: - collectUniqueTitles

    @Test
    func collectUniqueTitlesTreatsSeasonOrEpisodeNumberAsTVSeries() {
        let service = TMDbLookupService(metadataSource: TMDbMetadataSourceStub(), cache: TMDbCache(fileURL: nil))
        let epgData = Fixtures.epgData(programmes: [
            Fixtures.programme("Season Only", seasonNumber: 2),
            Fixtures.programme("Episode Only", episodeNumber: 5),
            Fixtures.programme("Both", seasonNumber: 1, episodeNumber: 1),
            Fixtures.programme("Neither")
        ])

        let titles = service.collectUniqueTitles(from: epgData).mapValues(\.isEpisodic)

        #expect(titles == ["Season Only": true, "Episode Only": true, "Both": true, "Neither": false])
    }

    /// Law & Order S22E15 was matched to a Western because one of its airings had no episode number.
    @Test
    func collectUniqueTitlesTreatsTitleAsEpisodicIfAnyAiringIs() {
        let service = TMDbLookupService(metadataSource: TMDbMetadataSourceStub(), cache: TMDbCache(fileURL: nil))
        let epgData = Fixtures.epgData([
            Fixtures.channel("1", schedules: [
                DaySchedule(date: "20261006", programmes: [
                    Fixtures.programme("Film Then Show"),
                    Fixtures.programme("Show Then Film", seasonNumber: 1, episodeNumber: 1)
                ])
            ]),
            Fixtures.channel("2", schedules: [
                DaySchedule(date: "20261006", programmes: [
                    Fixtures.programme("Film Then Show", seasonNumber: 3, episodeNumber: 4),
                    Fixtures.programme("Show Then Film")
                ])
            ])
        ])

        let titles = service.collectUniqueTitles(from: epgData).mapValues(\.isEpisodic)

        #expect(titles == ["Film Then Show": true, "Show Then Film": true])
    }

    @Test
    func collectUniqueTitlesKeysByTitleAndYearAndKeepsLongestAiring() {
        let service = TMDbLookupService(metadataSource: TMDbMetadataSourceStub(), cache: TMDbCache(fileURL: nil))
        let epgData = Fixtures.epgData(programmes: [
            Fixtures.programme("Spy Game", description: "Thriller. (2001)(126 mins)", duration: 3360),
            Fixtures.programme("Spy Game", description: "Thriller. (2001)(126 mins)", duration: 6540),
            Fixtures.programme("Spy Game", description: "A 1990s quiz show.")
        ])

        let titles = service.collectUniqueTitles(from: epgData)

        #expect(Set(titles.keys) == ["Spy Game (2001)", "Spy Game"])
        #expect(titles["Spy Game (2001)"]?.year == 2001)
        #expect(titles["Spy Game (2001)"]?.longestAiring == 6540)
        #expect(titles["Spy Game"]?.year == nil)
    }

    @Test
    func collectUniqueTitlesDeduplicatesAcrossChannelsAndDays() {
        let service = TMDbLookupService(metadataSource: TMDbMetadataSourceStub(), cache: TMDbCache(fileURL: nil))
        let epgData = Fixtures.epgData([
            Fixtures.channel("1", schedules: [
                DaySchedule(date: "20261006", programmes: [Fixtures.programme("News"), Fixtures.programme("Film")]),
                DaySchedule(date: "20261007", programmes: [Fixtures.programme("News")])
            ]),
            Fixtures.channel("2", schedules: [
                DaySchedule(date: "20261006", programmes: [Fixtures.programme("Film"), Fixtures.programme("Quiz")])
            ])
        ])

        let titles = service.collectUniqueTitles(from: epgData)

        #expect(Set(titles.keys) == ["News", "Film", "Quiz"])
    }

    // MARK: - Resolution order

    @Test
    func episodicTitleSearchesTVOnly() async {
        let stub = TMDbMetadataSourceStub(
            movieIDsByTitle: ["Doctor Who": 1],
            tvSeriesIDsByTitle: ["Doctor Who": 57243]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Doctor Who", seasonNumber: 1, episodeNumber: 2)]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchTVSeries("Doctor Who"),
            .tvSeriesDetails(57243, Self.tvSeriesAppendOptions)
        ])
        #expect(Fixtures.programmes(in: enriched).first?.tmdbTVSeriesID == 57243)
    }

    @Test
    func nonEpisodicTitleFoundAsMovieDoesNotSearchTV() async {
        let stub = TMDbMetadataSourceStub(
            movieIDsByTitle: ["Heat Wave": 949],
            tvSeriesIDsByTitle: ["Heat Wave": 2]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Heat Wave")]),
            stub: stub
        )

        #expect(stub.calls == [.searchMovies("Heat Wave"), .movieDetails(949, Self.movieAppendOptions)])
        let programme = Fixtures.programmes(in: enriched).first
        #expect(programme?.tmdbMovieID == 949)
        #expect(programme?.tmdbTVSeriesID == nil)
    }

    @Test
    func nonEpisodicTitleFallsBackToTVWhenNoMovieFound() async {
        let stub = TMDbMetadataSourceStub(tvSeriesIDsByTitle: ["Panorama": 3000])

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Panorama")]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchMovies("Panorama"),
            .searchTVSeries("Panorama"),
            .tvSeriesDetails(3000, Self.tvSeriesAppendOptions)
        ])
        let programme = Fixtures.programmes(in: enriched).first
        #expect(programme?.tmdbMovieID == nil)
        #expect(programme?.tmdbTVSeriesID == 3000)
    }

    @Test
    func titleFoundNowhereIsCachedWithoutIDsOrDetails() async throws {
        let stub = TMDbMetadataSourceStub()
        let cache = TMDbCache(fileURL: nil)

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Local Weather")]),
            stub: stub,
            cache: cache
        )

        #expect(stub.calls == [.searchMovies("Local Weather"), .searchTVSeries("Local Weather")])
        let entry = try #require(await cache.lookup("Local Weather"))
        #expect(!entry.hasResult)
        #expect(TMDbFields(entry) == .empty)
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [.empty])
    }

    @Test
    func throwingSearchIsTreatedAsNotFoundAndOtherTitlesContinue() async throws {
        let stub = TMDbMetadataSourceStub(
            movieIDsByTitle: ["Broken Arrow": 1, "Heat Wave": 949],
            failingSearchTitles: ["Broken Arrow"],
            movieDetailsByID: [949: Fixtures.movieDetails(id: 949, voteCount: 10)]
        )
        let cache = TMDbCache(fileURL: nil)

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Broken Arrow"), Fixtures.programme("Heat Wave")]),
            stub: stub,
            cache: cache
        )

        let brokenEntry = try #require(await cache.lookup("Broken Arrow"))
        #expect(TMDbFields(brokenEntry) == .empty)
        // The movie search throwing exits the shared do/catch, so TV is never tried for this title.
        #expect(stub.calls.filter { $0 == .searchMovies("Broken Arrow") || $0 == .searchTVSeries("Broken Arrow") } == [
            .searchMovies("Broken Arrow")
        ])
        let programmes = Fixtures.programmes(in: enriched)
        #expect(programmes.map(\.tmdbMovieID) == [nil, 949])
        #expect(programmes.map(\.voteCount) == [nil, 10])
    }

    // MARK: - Rejected matches

    @Test
    func breakfastMatchesTheBBCSeriesNotTheBreakfastClub() async throws {
        let stub = TMDbMetadataSourceStub(
            tvSeriesDetailsByID: [1: Fixtures.tvSeriesDetails(id: 1, voteAverage: 10, voteCount: 3)],
            movieResultsByTitle: [
                "Breakfast": [Fixtures.movie(id: 2108, title: "The Breakfast Club", year: 1985, voteCount: 8888)]
            ],
            tvSeriesResultsByTitle: ["Breakfast": [Fixtures.tvSeries(id: 1, name: "Breakfast", voteCount: 3)]]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [
                Fixtures.programme("Breakfast", description: "The latest news, sport and weather.", duration: 11700)
            ]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchMovies("Breakfast"),
            .searchTVSeries("Breakfast"),
            .tvSeriesDetails(1, Self.tvSeriesAppendOptions)
        ])
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [TMDbFields(tmdbTVSeriesID: 1, voteCount: 3)])
    }

    @Test
    func genericTitleGetsNoMatchRatherThanAWrongOne() async throws {
        let stub = TMDbMetadataSourceStub(
            movieResultsByTitle: ["Songs": [Fixtures.movie(id: 5, title: "Songs", year: 2015, voteCount: 120)]],
            tvSeriesResultsByTitle: ["Songs": [Fixtures.tvSeries(id: 6, name: "Songs of Praise", voteCount: 20)]]
        )
        let cache = TMDbCache(fileURL: nil)

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Songs", description: "Punjabi music.")]),
            stub: stub,
            cache: cache
        )

        #expect(stub.calls == [.searchMovies("Songs"), .searchTVSeries("Songs")])
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [.empty])
        #expect(try #require(await cache.lookup("Songs")).hasResult == false)
    }

    @Test
    func filmThatDoesNotFitTheSlotFallsBackToTV() async {
        let stub = TMDbMetadataSourceStub(
            tvSeriesIDsByTitle: ["Christmas Gifts": 77],
            movieDetailsByID: [5: Fixtures.movieDetails(id: 5, runtime: 90, voteCount: 248)],
            tvSeriesDetailsByID: [77: Fixtures.tvSeriesDetails(id: 77, voteCount: 12)],
            movieResultsByTitle: [
                "Christmas Gifts": [Fixtures.movie(id: 5, title: "Christmas Gifts", year: 2019, voteCount: 248)]
            ]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Christmas Gifts", duration: 3600)]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchMovies("Christmas Gifts"),
            .movieDetails(5, Self.movieAppendOptions),
            .searchTVSeries("Christmas Gifts"),
            .tvSeriesDetails(77, Self.tvSeriesAppendOptions)
        ])
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [
            TMDbFields(tmdbTVSeriesID: 77, voteCount: 12)
        ])
    }

    @Test
    func datedFilmIsCachedUnderTitleAndYear() async throws {
        let stub = TMDbMetadataSourceStub(
            movieDetailsByID: [1535: Fixtures.movieDetails(id: 1535, runtime: 126, voteCount: 2800)],
            movieResultsByTitle: [
                "Spy Game": [
                    Fixtures.movie(id: 1, title: "Spy Game", year: 1997, voteCount: 5),
                    Fixtures.movie(id: 1535, title: "Spy Game", year: 2001, voteCount: 2800)
                ]
            ]
        )
        let cache = TMDbCache(fileURL: nil)

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [
                Fixtures.programme("Spy Game", description: "Thriller. (2001)(126 mins)", duration: 3360)
            ]),
            stub: stub,
            cache: cache
        )

        #expect(Fixtures.programmes(in: enriched).first?.tmdbMovieID == 1535)
        #expect(try #require(await cache.lookup("Spy Game (2001)")).tmdbMovieID == 1535)
        #expect(await cache.lookup("Spy Game") == nil)
    }

    @Test
    func ratingFromTooFewVotesIsNotPublished() async {
        let stub = TMDbMetadataSourceStub(
            tvSeriesIDsByTitle: ["Evening News": 9],
            tvSeriesDetailsByID: [9: Fixtures.tvSeriesDetails(id: 9, voteAverage: 10, voteCount: 1)]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Evening News", episodeNumber: 1)]),
            stub: stub
        )

        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [
            TMDbFields(tmdbTVSeriesID: 9, voteCount: 1)
        ])
    }

    // MARK: - Details failure

    @Test
    func throwingDetailsRequestKeepsIDButHasNoDetailFields() async throws {
        let stub = TMDbMetadataSourceStub(movieIDsByTitle: ["Heat Wave": 949])
        let cache = TMDbCache(fileURL: nil)

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Heat Wave")]),
            stub: stub,
            cache: cache
        )

        #expect(stub.calls == [.searchMovies("Heat Wave"), .movieDetails(949, Self.movieAppendOptions)])
        let entry = try #require(await cache.lookup("Heat Wave"))
        #expect(TMDbFields(entry) == TMDbFields(tmdbMovieID: 949))
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [TMDbFields(tmdbMovieID: 949)])
    }

    // MARK: - Cache interaction

    @Test
    func cachedTitleIsNotLookedUpAndItsFieldsAreApplied() async {
        let stub = TMDbMetadataSourceStub(movieIDsByTitle: ["Heat Wave": 949])
        let cache = TMDbCache(fileURL: nil)
        await cache.set("Heat Wave", entry: Fixtures.cacheEntry(movieID: 1, cachedAt: Date(), certification: "15"))

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Heat Wave")]),
            stub: stub,
            cache: cache
        )

        #expect(stub.calls.isEmpty)
        #expect(Fixtures.programmes(in: enriched).map(TMDbFields.init) == [
            TMDbFields(tmdbMovieID: 1, certification: "15")
        ])
    }

    @Test
    func expiredCachedTitleIsLookedUpAgain() async throws {
        let stub = TMDbMetadataSourceStub(
            movieIDsByTitle: ["Heat Wave": 949],
            movieDetailsByID: [949: Fixtures.movieDetails(id: 949, voteCount: 7200)]
        )
        let cache = TMDbCache(fileURL: nil)
        let thirtyOneDaysAgo = Date().addingTimeInterval(-31 * 24 * 60 * 60)
        await cache.set("Heat Wave", entry: Fixtures.cacheEntry(movieID: 1, cachedAt: thirtyOneDaysAgo))

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Heat Wave")]),
            stub: stub,
            cache: cache
        )

        #expect(stub.calls == [.searchMovies("Heat Wave"), .movieDetails(949, Self.movieAppendOptions)])
        let programme = try #require(Fixtures.programmes(in: enriched).first)
        #expect(programme.tmdbMovieID == 949)
        #expect(programme.voteCount == 7200)
    }

    // MARK: - Enrichment

    @Test
    func enrichmentAppliesToEveryMatchingProgrammeAndLeavesOthersUntouched() async {
        let stub = TMDbMetadataSourceStub(
            movieIDsByTitle: ["Heat Wave": 949],
            movieDetailsByID: [949: Fixtures.movieDetails(id: 949, genres: ["Crime"], voteCount: 7200)]
        )
        let epgData = Fixtures.epgData([
            Fixtures.channel("1", schedules: [
                DaySchedule(date: "20261006", programmes: [
                    Fixtures.programme("Heat Wave", startTime: 100),
                    Fixtures.programme("Unknown Show", startTime: 200)
                ]),
                DaySchedule(date: "20261007", programmes: [Fixtures.programme("Heat Wave", startTime: 300)])
            ]),
            Fixtures.channel("2", schedules: [
                DaySchedule(date: "20261006", programmes: [Fixtures.programme("Heat Wave", startTime: 400)])
            ])
        ])

        let enriched = await Fixtures.enrich(epgData, stub: stub)

        #expect(enriched.dates == epgData.dates)
        #expect(enriched.channels.map(\.sid) == ["1", "2"])
        #expect(enriched.channels.map { $0.schedules.map(\.date) } == [["20261006", "20261007"], ["20261006"]])

        let programmes = Fixtures.programmes(in: enriched)
        #expect(programmes.map(\.title) == ["Heat Wave", "Unknown Show", "Heat Wave", "Heat Wave"])
        #expect(programmes.map(\.startTime) == [100, 200, 300, 400])
        let heatFields = TMDbFields(tmdbMovieID: 949, genres: ["Crime"], voteCount: 7200)
        #expect(programmes.map(TMDbFields.init) == [heatFields, .empty, heatFields, heatFields])
        #expect(programmes.map(\.description) == programmes.map { "About \($0.title)" })
        // One search per unique title, however many airings it has.
        #expect(stub.calls.filter { $0 == .searchMovies("Heat Wave") }.count == 1)
    }

}
