//
//  TitleMatcherTests.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
@testable import PopcornEPG
import Testing
import TMDb

/// Cases taken from the live guide in December 2026, where the first TMDb search result was used blindly.
struct TitleMatcherTests {

    private typealias Fixtures = TMDbFixtures

    private static func query(
        _ title: String,
        description: String? = nil,
        isEpisodic: Bool = false,
        longestAiring: Int = 3600
    ) -> TitleQuery {
        TitleQuery(
            title: title,
            year: TitleMatcher.releaseYear(in: description),
            isEpisodic: isEpisodic,
            longestAiring: longestAiring
        )
    }

    // MARK: - Release year

    @Test(arguments: [
        ("Western. A Confederate veteran struggles with his son's muteness. (1958)", 1958),
        ("(2019) M. Night Shyamalan directs an all-star cast in this superhero sequel.", 2019),
        ("Vin Diesel is back behind the wheel with FBI man Paul Walker. (2009)(103 mins)", 2009),
        ("A young Peruvian bear is befriended by the Brown family. [2014]", 2014),
        ("Fantasy comedy film starring Margot Robbie and Ryan Gosling, 2023. Barbie and Ken", 2023)
    ])
    func releaseYearIsReadFromSkyAndBBCDescriptions(description: String, year: Int) {
        #expect(TitleMatcher.releaseYear(in: description) == year)
    }

    @Test(arguments: [
        "The latest news, sport, business and weather from the BBC's Breakfast team.",
        "Coverage of the 2026 final from Wembley.",
        "Call free on 0800 200 66 66 (lines open 24 hours)."
    ])
    func releaseYearIsNilWithoutABracketedOrFilmYear(description: String) {
        #expect(TitleMatcher.releaseYear(in: description) == nil)
    }

    // MARK: - Normalisation

    @Test
    func normalisationIgnoresCaseAccentsPunctuationAmpersandsAndLeadingThe() {
        #expect(TitleMatcher.normalized("Law & Order") == TitleMatcher.normalized("Law and Order"))
        #expect(TitleMatcher.normalized("The Meg") == "meg")
        #expect(TitleMatcher.normalized("Amélie!") == "amelie")
        #expect(TitleMatcher.normalized("Wham!: Last Christmas") == "wham last christmas")
    }

    @Test
    func searchTextDropsNewPrefixAndTrailingTruncation() {
        #expect(TitleMatcher.searchText(for: "New: Bettany Hughes' Lost Worlds") == "Bettany Hughes' Lost Worlds")
        #expect(TitleMatcher.searchText(for: "Kimbie Home: Essential Offers &...") == "Kimbie Home: Essential Offers &")
        #expect(TitleMatcher.searchText(for: "Morning Show Mysteries:") == "Morning Show Mysteries")
    }

    @Test
    func searchTextUsesTheEnglishHalfOfABilingualTitle() {
        #expect(TitleMatcher.searchText(for: "Dioghaltas cho Olc!/Wallace & Gromit") == "Wallace & Gromit")
        #expect(TitleMatcher.searchText(for: "AC/DC: Live at River Plate") == "AC/DC: Live at River Plate")
    }

    @Test
    func seriesNameAndSubtitleSplitAtTheFirstColon() {
        #expect(TitleMatcher.seriesName(in: "Doctor Who: Joy to the World") == "Doctor Who")
        #expect(TitleMatcher.subtitle(in: "Wallace & Gromit: The Wrong Trousers") == "The Wrong Trousers")
        #expect(TitleMatcher.seriesName(in: "PL: Fulham v Brentford") == nil)
        #expect(TitleMatcher.subtitle(in: "Gladiator: Redux") == nil)
        #expect(TitleMatcher.seriesName(in: "Doctor Who") == nil)
    }

    // MARK: - Movies

    @Test
    func breakfastIsNotTheBreakfastClub() {
        let results = [Fixtures.movie(id: 2108, title: "The Breakfast Club", year: 1985, voteCount: 8888)]
        let query = Self.query("Breakfast", description: "The latest news, sport, business and weather.")

        #expect(TitleMatcher.bestMovie(in: results, for: query) == nil)
    }

    @Test
    func singleWordTitleWithoutYearNeverMatchesAMovie() {
        let results = [
            Fixtures.movie(id: 1, title: "Songs", year: 2015, voteCount: 120),
            Fixtures.movie(id: 2, title: "Queen", year: 2014, voteCount: 900)
        ]

        #expect(TitleMatcher.bestMovie(in: results, for: Self.query("Songs")) == nil)
        #expect(TitleMatcher.bestMovie(in: results, for: Self.query("Queen")) == nil)
    }

    @Test
    func singleWordTitleWithMatchingYearMatches() {
        let results = [Fixtures.movie(id: 346_698, title: "Barbie", year: 2023, voteCount: 11883)]
        let query = Self.query("Barbie", description: "Fantasy comedy film starring Margot Robbie, 2023. Barbie")

        #expect(TitleMatcher.bestMovie(in: results, for: query)?.id == 346_698)
    }

    @Test
    func episodicTitleNeverMatchesAMovie() {
        let results = [Fixtures.movie(id: 1, title: "Law & Order", year: 1959, voteCount: 100)]

        #expect(TitleMatcher.bestMovie(in: results, for: Self.query("Law & Order", isEpisodic: true)) == nil)
    }

    @Test
    func yearInDescriptionPicksTheReleaseFromThatYear() {
        let results = [
            Fixtures.movie(id: 1, title: "Spy Game", year: 1997, voteCount: 5),
            Fixtures.movie(id: 1535, title: "Spy Game", year: 2001, voteCount: 2800)
        ]
        let query = Self.query("Spy Game", description: "Robert Redford and Brad Pitt. (2001)(126 mins)")

        #expect(TitleMatcher.bestMovie(in: results, for: query)?.id == 1535)
    }

    @Test
    func yearMoreThanOneYearOutIsRejected() {
        let results = [Fixtures.movie(id: 1, title: "They Came to Cordura", year: 1964, voteCount: 40)]
        let query = Self.query("They Came To Cordura", description: "Western with Gary Cooper. (1958)")

        #expect(TitleMatcher.bestMovie(in: results, for: query) == nil)
    }

    @Test
    func yearMatchAcceptsALongerOrShorterFormOfTheTitle() {
        let results = [Fixtures.movie(id: 384_018, title: "Fast & Furious Presents: Hobbs & Shaw", year: 2019)]
        let query = Self.query("Hobbs & Shaw", description: "Spin-off from the iconic franchise. (2019)(137 mins)")

        #expect(TitleMatcher.bestMovie(in: results, for: query)?.id == 384_018)
    }

    @Test
    func yearMatchStillNeedsTheTitleToAgree() {
        let results = [Fixtures.movie(id: 1, title: "The Fast and the Furious", year: 2001)]
        let query = Self.query("Furious Grandma", description: "Comedy. (2001)")

        #expect(TitleMatcher.bestMovie(in: results, for: query) == nil)
    }

    @Test
    func withoutYearAnExactTitleNeedsEnoughVotes() {
        let obscure = [Fixtures.movie(id: 1, title: "Daily Mass", year: 2020, voteCount: 2)]
        let wellKnown = [Fixtures.movie(id: 1573, title: "Die Hard 2", year: 1990, voteCount: 6752)]

        #expect(TitleMatcher.bestMovie(in: obscure, for: Self.query("Daily Mass")) == nil)
        #expect(TitleMatcher.bestMovie(in: wellKnown, for: Self.query("Die Hard 2"))?.id == 1573)
    }

    @Test
    func withoutYearALooseTitleIsRejected() {
        let results = [Fixtures.movie(id: 1, title: "The 700 Club Christmas Special", year: 2010, voteCount: 60)]

        #expect(TitleMatcher.bestMovie(in: results, for: Self.query("The 700 Club")) == nil)
    }

    @Test
    func withoutYearTheFilmMustFitTheSlot() {
        let shoppingSlot = Self.query("Christmas Gifts", longestAiring: 3600)
        let filmSlot = Self.query("Die Hard 2", longestAiring: 8400)
        let datedFilm = Self.query("Spy Game", description: "(2001)", longestAiring: 3360)

        #expect(!TitleMatcher.runtimeFits(90, for: shoppingSlot))
        #expect(TitleMatcher.runtimeFits(124, for: filmSlot))
        #expect(TitleMatcher.runtimeFits(126, for: datedFilm))
        #expect(TitleMatcher.runtimeFits(nil, for: shoppingSlot))
    }

    // MARK: - TV

    @Test
    func tvSeriesNeedsTheSameName() {
        let results = [
            Fixtures.tvSeries(id: 1, name: "Law & Order: Special Victims Unit", voteCount: 4000),
            Fixtures.tvSeries(id: 549, name: "Law & Order", voteCount: 1200)
        ]

        #expect(TitleMatcher.bestTVSeries(in: results, for: Self.query("Law & Order", isEpisodic: true))?.id == 549)
        #expect(TitleMatcher.bestTVSeries(in: results, for: Self.query("Law", isEpisodic: true)) == nil)
    }

    @Test
    func tvSeriesWithTheSameNameMatchesHoweverFewVotesItHas() {
        let results = [Fixtures.tvSeries(id: 1, name: "Breakfast", voteCount: 3)]

        #expect(TitleMatcher.bestTVSeries(in: results, for: Self.query("Breakfast"))?.id == 1)
    }

}
