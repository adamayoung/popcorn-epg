//
//  TitleMatcher.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
import TMDb

/// What the guide tells us about a title before it is searched on TMDb.
struct TitleQuery: Equatable {

    let title: String
    /// Release year from the description, e.g. "(1958)" or "film starring …, 2023."
    let year: Int?
    /// Any airing has a season or episode number.
    var isEpisodic: Bool
    /// The longest airing of this title, in seconds.
    var longestAiring: Int

    /// Cache key: the year is part of it so remakes with the same name don't share an entry.
    var cacheKey: String {
        TitleMatcher.cacheKey(title: title, year: year)
    }

    /// The text sent to TMDb search.
    var searchText: String {
        TitleMatcher.searchText(for: title)
    }

}

/// Decides whether a TMDb search result really is the programme in the guide.
///
/// Guide titles are often generic ("Breakfast", "Songs", "Daily Mass"), so the first search result is not
/// trusted. A result must have the same title; a movie must also match the year when the description gives
/// one, and without a year it must be a well-known film whose runtime fits the slot.
enum TitleMatcher {

    /// Bumped whenever the matching rules change, so cached matches made under old rules are looked up again.
    static let version = 2

    /// A movie matched without a year needs at least this many votes.
    static let minimumMovieVotesWithoutYear = 50

    /// Below this many votes a rating is noise (a single 10/10), so it is not published.
    static let minimumVotesForRating = 10

    /// A release year in the description may differ from TMDb's by this many years.
    static let yearTolerance = 1

    /// Without a year, the slot must be at least this fraction of the film's runtime.
    static let minimumRuntimeFraction = 0.75

    static func cacheKey(title: String, year: Int?) -> String {
        year.map { "\(title) (\($0))" } ?? title
    }

    // MARK: - Description parsing

    // swiftlint:disable force_try
    /// Sky films: "(1958)" anywhere in the description, often followed by "(103 mins)".
    private static let bracketedYearPattern = try! NSRegularExpression(pattern: #"\(((?:19|20)\d{2})\)"#)

    /// BBC films: "Comedy film starring Margot Robbie and Ryan Gosling, 2023."
    private static let filmYearPattern = try! NSRegularExpression(
        pattern: #"\b(?:film|movie)\b[^.]*?,\s*((?:19|20)\d{2})\b"#,
        options: [.caseInsensitive]
    )
    // swiftlint:enable force_try

    static func releaseYear(in description: String?) -> Int? {
        guard let description else {
            return nil
        }

        for pattern in [bracketedYearPattern, filmYearPattern] {
            let range = NSRange(description.startIndex..., in: description)
            if let match = pattern.firstMatch(in: description, range: range),
               let yearRange = Range(match.range(at: 1), in: description) {
                return Int(description[yearRange])
            }
        }

        return nil
    }

    // MARK: - Title normalisation

    /// The title without Sky's "New: " prefix or a trailing "..." / ":".
    static func searchText(for title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("new:") {
            text = String(text.dropFirst(4))
        }
        for suffix in ["...", "…", ":"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }

        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Lowercased words with accents, punctuation and a leading "the" removed, and "&" read as "and".
    static func normalized(_ title: String) -> String {
        let folded = title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_GB"))
            .replacingOccurrences(of: "&", with: " and ")
        let words = words(in: folded)
        let withoutArticle = words.first == "the" && words.count > 1 ? Array(words.dropFirst()) : words
        return withoutArticle.joined(separator: " ")
    }

    static func wordCount(_ title: String) -> Int {
        words(in: title).count
    }

    private static func words(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    // MARK: - Matching

    /// The first movie result that is this programme, or `nil`.
    static func bestMovie(in results: [MovieListItem], for query: TitleQuery) -> MovieListItem? {
        let wanted = normalized(query.searchText)
        guard !wanted.isEmpty, !query.isEpisodic else {
            return nil
        }

        if let year = query.year {
            return results.first { movie in
                guard let released = movie.releaseDate.map(Self.year(of:)), abs(released - year) <= yearTolerance
                else {
                    return false
                }
                return titlesAgree(wanted, [movie.title, movie.originalTitle])
            }
        }

        // No year: only an exact title of two or more words with a real audience. A single word
        // ("Breakfast", "Songs", "Queen") is almost always a programme that happens to share a film's name.
        guard wordCount(query.searchText) >= 2 else {
            return nil
        }

        return results.first { movie in
            (movie.voteCount ?? 0) >= minimumMovieVotesWithoutYear
                && [movie.title, movie.originalTitle].contains { normalized($0) == wanted }
        }
    }

    /// The first TV result with exactly this name, or `nil`.
    static func bestTVSeries(in results: [TVSeriesListItem], for query: TitleQuery) -> TVSeriesListItem? {
        let wanted = normalized(query.searchText)
        guard !wanted.isEmpty else {
            return nil
        }

        // Vote counts are not used here: real UK series such as BBC "Breakfast" have very few TMDb votes,
        // and their ratings are hidden by `minimumVotesForRating` instead.
        return results.first { series in
            [series.name, series.originalName].contains { normalized($0) == wanted }
        }
    }

    /// Without a year, a film must fit the slot: a one-hour shopping show called "Christmas Gifts" is not the
    /// 90-minute film of that name. With a year, or with no runtime to check, the match stands.
    static func runtimeFits(_ runtimeMinutes: Int?, for query: TitleQuery) -> Bool {
        guard query.year == nil, let runtimeMinutes, runtimeMinutes > 0 else {
            return true
        }

        return Double(query.longestAiring) >= Double(runtimeMinutes * 60) * minimumRuntimeFraction
    }

    /// With a year, the guide title may be a shortened or extended form of TMDb's
    /// ("Fast & Furious Presents: Hobbs & Shaw" / "Hobbs & Shaw"), so either may start or end with the other.
    private static func titlesAgree(_ wanted: String, _ candidates: [String]) -> Bool {
        candidates.map(normalized).contains { candidate in
            guard !candidate.isEmpty else {
                return false
            }
            return candidate == wanted
                || candidate.hasPrefix(wanted + " ")
                || wanted.hasPrefix(candidate + " ")
                || candidate.hasSuffix(" " + wanted)
                || wanted.hasSuffix(" " + candidate)
        }
    }

    private static func year(of date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar.component(.year, from: date)
    }

}
