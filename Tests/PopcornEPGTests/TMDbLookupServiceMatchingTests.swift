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

    // MARK: - Christmas 2026 misses

    /// BBC Three gives the year in square brackets; without it the film fell through to a TV series.
    @Test
    func paddingtonWithSquareBracketYearIsTheFilm() async {
        let stub = TMDbMetadataSourceStub(
            movieDetailsByID: [116_149: Fixtures.movieDetails(id: 116_149, runtime: 95, voteCount: 4490)],
            movieResultsByTitle: [
                "Paddington": [Fixtures.movie(id: 116_149, title: "Paddington", year: 2014, voteCount: 4490)]
            ],
            tvSeriesResultsByTitle: ["Paddington": [Fixtures.tvSeries(id: 309_097, name: "Paddington", voteCount: 0)]]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [
                Fixtures.programme("Paddington", description: "A young Peruvian bear. [2014]", duration: 5100)
            ]),
            stub: stub
        )

        #expect(stub.calls == [.searchMovies("Paddington"), .movieDetails(116_149, Self.movieAppendOptions)])
        #expect(Fixtures.programmes(in: enriched).first?.tmdbMovieID == 116_149)
    }

    @Test
    func doctorWhoSpecialMatchesTheSeries() async {
        let stub = TMDbMetadataSourceStub(
            tvSeriesIDsByTitle: ["Doctor Who": 57243],
            tvSeriesDetailsByID: [57243: Fixtures.tvSeriesDetails(id: 57243, voteCount: 3539)]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [Fixtures.programme("Doctor Who: The Church on Ruby Road", seasonNumber: 1)]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchTVSeries("Doctor Who: The Church on Ruby Road"),
            .searchTVSeries("Doctor Who"),
            .tvSeriesDetails(57243, Self.tvSeriesAppendOptions)
        ])
        #expect(Fixtures.programmes(in: enriched).first?.tmdbTVSeriesID == 57243)
    }

    /// TMDb files the Wallace & Gromit shorts under their own names ("A Matter of Loaf and Death").
    @Test
    func wallaceAndGromitShortMatchesBySubtitle() async {
        let stub = TMDbMetadataSourceStub(
            movieDetailsByID: [14447: Fixtures.movieDetails(id: 14447, runtime: 29, voteCount: 1100)],
            movieResultsByTitle: [
                "A Matter of Loaf and Death": [
                    Fixtures.movie(id: 14447, title: "A Matter of Loaf and Death", year: 2008, voteCount: 1100)
                ]
            ]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [
                Fixtures.programme("Wallace & Gromit: A Matter of Loaf and Death", duration: 1800)
            ]),
            stub: stub
        )

        #expect(stub.calls == [
            .searchMovies("Wallace & Gromit: A Matter of Loaf and Death"),
            .searchMovies("A Matter of Loaf and Death"),
            .movieDetails(14447, Self.movieAppendOptions)
        ])
        #expect(Fixtures.programmes(in: enriched).first?.tmdbMovieID == 14447)
    }

    @Test
    func bilingualTitleIsSearchedInEnglish() async {
        let stub = TMDbMetadataSourceStub(
            movieDetailsByID: [929_204: Fixtures.movieDetails(id: 929_204, runtime: 79, voteCount: 700)],
            movieResultsByTitle: [
                "Wallace & Gromit": [
                    Fixtures.movie(id: 533, title: "Wallace & Gromit: The Curse of the Were-Rabbit", year: 2005),
                    Fixtures.movie(id: 929_204, title: "Wallace & Gromit: Vengeance Most Fowl", year: 2024)
                ]
            ]
        )

        let enriched = await Fixtures.enrich(
            Fixtures.epgData(programmes: [
                Fixtures.programme(
                    "Dioghaltas cho Olc!/Wallace & Gromit",
                    description: "Vengeance Most Fowl. Wallace invents a helper for Gromit. [2025]",
                    duration: 4500
                )
            ]),
            stub: stub
        )

        #expect(Fixtures.programmes(in: enriched).first?.tmdbMovieID == 929_204)
    }

}
