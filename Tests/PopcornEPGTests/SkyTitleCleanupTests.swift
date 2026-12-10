//
//  SkyTitleCleanupTests.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
@testable import PopcornEPG
import Testing

/// Title and episode-number clean-up, using titles and descriptions from the live guide in December 2026.
struct SkyTitleCleanupTests {

    // MARK: - Truncated titles

    struct StitchCase: Sendable, CustomTestStringConvertible {
        let title: String
        let description: String
        let expectedTitle: String
        let expectedDescription: String?

        var testDescription: String {
            title
        }
    }

    @Test(arguments: [
        StitchCase(
            title: "Forensics: Catching The...",
            description: "...Killer: A Grave With Two Bodies: When 16-year-old Jayden goes missing.",
            expectedTitle: "Forensics: Catching The Killer",
            expectedDescription: "A Grave With Two Bodies: When 16-year-old Jayden goes missing."
        ),
        StitchCase(
            title: "Times Radio Breakfast with...",
            description: "...Rosie Wright and Calum Macdonald. A fresh take on the morning news.",
            expectedTitle: "Times Radio Breakfast with Rosie Wright and Calum Macdonald",
            expectedDescription: "A fresh take on the morning news."
        ),
        StitchCase(
            title: "The Fast And The Furious: Tokyo",
            description: "...Drift: An American high-school student is sent to Tokyo. (2006)(100 mins)",
            expectedTitle: "The Fast And The Furious: Tokyo Drift",
            expectedDescription: "An American high-school student is sent to Tokyo. (2006)(100 mins)"
        ),
        StitchCase(
            title: "Alvin And The Chipmunks:",
            description: "...Chipwrecked (2011) Animated comedy. The Chipmunks go on a cruise.",
            expectedTitle: "Alvin And The Chipmunks: Chipwrecked",
            expectedDescription: "(2011) Animated comedy. The Chipmunks go on a cruise."
        ),
        StitchCase(
            title: "Pip and Posy's Christmas...",
            description: "... Countdown: Posy tries her best to get on Santa's nice list.",
            expectedTitle: "Pip and Posy's Christmas Countdown",
            expectedDescription: "Posy tries her best to get on Santa's nice list."
        ),
        StitchCase(
            title: "Michael McIntyre's Very",
            description: "...Christmas Special",
            expectedTitle: "Michael McIntyre's Very Christmas Special",
            expectedDescription: nil
        )
    ])
    func truncatedTitleIsStitchedBackTogether(_ stitchCase: StitchCase) {
        let (title, description) = EPGService.stitchTruncatedTitle(
            stitchCase.title, description: stitchCase.description
        )

        #expect(title == stitchCase.expectedTitle)
        #expect(description == stitchCase.expectedDescription)
    }

    @Test(arguments: [
        ("Kimbie Home: Essential Offers &...", "From scented homewares to stylish accessories."),
        ("Morning Show Mysteries:", "Countdown To Murder: Is there danger in store for Billie?"),
        ("Doctor Who", "...and the Doctor returns at last, " + String(repeating: "longer than any title ", count: 5))
    ])
    func titleIsLeftAloneWithoutAShortContinuation(title: String, description: String) {
        let (stitchedTitle, stitchedDescription) = EPGService.stitchTruncatedTitle(title, description: description)

        #expect(stitchedTitle == title)
        #expect(stitchedDescription == description)
    }

    @Test
    func programmesAreBuiltWithTheStitchedTitle() throws {
        let event = try SkyFactory.event(
            title: "Alvin And The Chipmunks:",
            extraFields: ["sy": "...Chipwrecked (2011) The Chipmunks go on a cruise. [AD,S]"]
        )

        let programme = try #require(EPGService.programmes(from: [event]).first)

        #expect(programme.title == "Alvin And The Chipmunks: Chipwrecked")
        #expect(programme.description == "(2011) The Chipmunks go on a cruise.")
    }

    // MARK: - Season and episode numbers

    @Test
    func yearAsSeasonDropsSeasonAndEpisode() {
        let numbers = EPGService.sanitisedNumbers(season: 2026, episode: 568)

        #expect(numbers.season == nil)
        #expect(numbers.episode == nil)
    }

    @Test
    func zeroMeansNoNumber() {
        let numbers = EPGService.sanitisedNumbers(season: 0, episode: 0)

        #expect(numbers.season == nil)
        #expect(numbers.episode == nil)
    }

    @Test
    func realNumbersArePassedThrough() {
        let soap = EPGService.sanitisedNumbers(season: 1, episode: 5372)
        let drama = EPGService.sanitisedNumbers(season: 22, episode: 15)

        #expect(soap.season == 1)
        #expect(soap.episode == 5372)
        #expect(drama.season == 22)
        #expect(drama.episode == 15)
    }

    @Test
    func programmesAreBuiltWithSanitisedNumbers() throws {
        let event = try SkyFactory.event(
            title: "Rivals: Fury v Joshua",
            extraFields: ["seasonnumber": 2026, "episodenumber": 568]
        )

        let programme = try #require(EPGService.programmes(from: [event]).first)

        #expect(programme.seasonNumber == nil)
        #expect(programme.episodeNumber == nil)
    }

}
