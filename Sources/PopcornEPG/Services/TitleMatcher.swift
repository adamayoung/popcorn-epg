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
    /// Release year from the description, e.g. "(1958)", "[2014]" or "film starring …, 2023."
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
    static let version = 3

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
    /// Sky films: "(1958)" anywhere in the description, often followed by "(103 mins)". BBC channels use
    /// square brackets: "… attempts to find an explorer. [2014]".
    private static let bracketedYearPattern = try! NSRegularExpression(
        pattern: #"\(((?:19|20)\d{2})\)|\[((?:19|20)\d{2})\]"#
    )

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
            guard let match = pattern.firstMatch(in: description, range: range) else {
                continue
            }
            for group in 1 ..< match.numberOfRanges {
                if let yearRange = Range(match.range(at: group), in: description) {
                    return Int(description[yearRange])
                }
            }
        }

        return nil
    }

    // MARK: - Title normalisation

    /// The title without Sky's "New: " prefix or a trailing "..." / ":". A bilingual BBC Alba title
    /// ("Dioghaltas cho Olc!/Wallace & Gromit") is searched by its English half, after the "/".
    static func searchText(for title: String) -> String {
        var text = englishHalf(of: title).trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("new:") {
            text = String(text.dropFirst(4))
        }
        for suffix in ["...", "…", ":"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }

        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The part after the only "/" when both halves have two or more words, so "AC/DC" stays whole.
    private static func englishHalf(of title: String) -> String {
        let halves = title.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2, let first = halves.first, let last = halves.last,
              wordCount(String(first)) >= 2, wordCount(String(last)) >= 2
        else {
            return title
        }

        return String(last)
    }

    /// "Doctor Who" for "Doctor Who: Joy to the World": the series a special or episode belongs to.
    /// Only a prefix of two or more words, so "PL: Fulham v Brentford" gives nothing.
    static func seriesName(in searchText: String) -> String? {
        guard let colon = searchText.range(of: ": ") else {
            return nil
        }
        let prefix = String(searchText[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
        return wordCount(prefix) >= 2 ? prefix : nil
    }

    /// "The Wrong Trousers" for "Wallace & Gromit: The Wrong Trousers": TMDb files many films under the
    /// part after the franchise name. Only a subtitle of two or more words.
    static func subtitle(in searchText: String) -> String? {
        guard let colon = searchText.range(of: ": ") else {
            return nil
        }
        let rest = String(searchText[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
        return wordCount(rest) >= 2 ? rest : nil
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

    /// The first movie result that is this programme, or `nil`. `alternativeTitle` (the subtitle of a
    /// "Franchise: Film" title) is accepted as well as the full title.
    static func bestMovie(
        in results: [MovieListItem],
        for query: TitleQuery,
        alternativeTitle: String? = nil
    ) -> MovieListItem? {
        let wanted = normalized(query.searchText)
        guard !wanted.isEmpty, !query.isEpisodic else {
            return nil
        }

        let names = [wanted] + (alternativeTitle.map(normalized).map { [$0] } ?? [])
        if let year = query.year {
            return results.first { movie in
                guard let released = movie.releaseDate.map(Self.year(of:)), abs(released - year) <= yearTolerance
                else {
                    return false
                }
                return names.contains { titlesAgree($0, [movie.title, movie.originalTitle]) }
            }
        }

        // No year: only an exact title of two or more words with a real audience. A single word
        // ("Breakfast", "Songs", "Queen") is almost always a programme that happens to share a film's name.
        guard wordCount(query.searchText) >= 2 else {
            return nil
        }

        return results.first { movie in
            (movie.voteCount ?? 0) >= minimumMovieVotesWithoutYear
                && [movie.title, movie.originalTitle].contains { names.contains(normalized($0)) }
        }
    }

    /// The first TV result with exactly this name, or `nil`.
    static func bestTVSeries(in results: [TVSeriesListItem], for query: TitleQuery) -> TVSeriesListItem? {
        bestTVSeries(in: results, named: query.searchText)
    }

    /// The first TV result named exactly `name`, or `nil`.
    static func bestTVSeries(in results: [TVSeriesListItem], named name: String) -> TVSeriesListItem? {
        let wanted = normalized(name)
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
