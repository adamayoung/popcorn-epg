//
//  TMDbLookupServiceMatchingTests.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
@testable import PopcornEPG
import Testing
import TMDb

/// End-to-end matching through the lookup service, using titles from the live guide in December 2026.
struct TMDbLookupServiceMatchingTests {

    private typealias Fixtures = TMDbFixtures

    private static let movieAppendOptions: MovieAppendOption = [.releaseDates, .keywords, .watchProviders]
    private static let tvSeriesAppendOptions: TVSeriesAppendOption = [.contentRatings, .keywords, .watchProviders]

    @Test
    func breakfastMatchesTheBBCSeriesNotTheBreakfastClub() async {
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

}
