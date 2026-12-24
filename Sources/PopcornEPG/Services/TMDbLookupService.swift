//
//  TMDbLookupService.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
import TMDb

struct TMDbLookupService {

    /// ISO 3166-1 country code used for certifications and watch providers.
    private static let region = "GB"

    private let metadataSource: any TMDbMetadataSource
    private let cache: TMDbCache
    private let semaphore: AsyncSemaphore

    init(metadataSource: any TMDbMetadataSource, cache: TMDbCache) {
        self.metadataSource = metadataSource
        self.cache = cache
        self.semaphore = AsyncSemaphore(limit: 10)
    }

    init(apiKey: String, cache: TMDbCache) {
        self.init(metadataSource: TMDbClient(apiKey: apiKey), cache: cache)
    }

    func enrichProgrammes(in epgData: EPGData) async -> EPGData {
        let uniqueTitles = collectUniqueTitles(from: epgData)
        let uncachedTitles = await findUncachedTitles(uniqueTitles)

        if !uncachedTitles.isEmpty {
            await lookupUncachedTitles(uncachedTitles)
        }

        let enrichedChannels = await enrichChannels(epgData.channels)
        return EPGData(dates: epgData.dates, channels: enrichedChannels)
    }

}

// MARK: - Title Collection

extension TMDbLookupService {

    /// One query per cache key (title plus release year). A title is episodic if any of its airings has a
    /// season or episode number, so one airing without them can't turn a series into a film.
    func collectUniqueTitles(from epgData: EPGData) -> [String: TitleQuery] {
        var queries: [String: TitleQuery] = [:]
        for channel in epgData.channels {
            for schedule in channel.schedules {
                for programme in schedule.programmes {
                    let query = Self.query(for: programme)
                    if var existing = queries[query.cacheKey] {
                        existing.isEpisodic = existing.isEpisodic || query.isEpisodic
                        existing.longestAiring = max(existing.longestAiring, query.longestAiring)
                        queries[query.cacheKey] = existing
                    } else {
                        queries[query.cacheKey] = query
                    }
                }
            }
        }

        return queries
    }

    static func query(for programme: Programme) -> TitleQuery {
        TitleQuery(
            title: programme.title,
            year: TitleMatcher.releaseYear(in: programme.description),
            isEpisodic: programme.seasonNumber != nil || programme.episodeNumber != nil,
            longestAiring: programme.duration
        )
    }

    private func findUncachedTitles(_ queries: [String: TitleQuery]) async -> [TitleQuery] {
        var uncached: [TitleQuery] = []
        for (key, query) in queries where await cache.lookup(key) == nil {
            uncached.append(query)
        }

        return uncached
    }

}

// MARK: - TMDb Lookup

extension TMDbLookupService {

    private func lookupUncachedTitles(_ uncachedTitles: [TitleQuery]) async {
        let total = uncachedTitles.count
        print("Looking up \(total) titles on TMDb...")
        let counter = ProgressCounter(total: total, interval: 100)

        await withTaskGroup(of: Void.self) { group in
            for query in uncachedTitles {
                group.addTask {
                    await semaphore.wait()
                    defer { Task { await semaphore.signal() } }

                    let entry = await resolveEntry(for: query)
                    await cache.set(query.cacheKey, entry: entry)
                    await counter.increment()
                }
            }
        }

        print("Looked up \(total) titles on TMDb.")
    }

    /// Finds the title on TMDb and fetches its details. Non-episodic titles try movies first, then TV;
    /// episodic titles only TV. A result is used only if `TitleMatcher` accepts it, so a generic title
    /// ends up with no match rather than a wrong one. A failed search stops the lookup for that title.
    private func resolveEntry(for query: TitleQuery) async -> TMDbCacheEntry {
        do {
            if !query.isEpisodic, let movie = try await findMovie(for: query) {
                let details = await fetchMovieDetails(movie.id, title: query.title)
                if TitleMatcher.runtimeFits(details.runtime, for: query) {
                    return Self.entry(movieID: movie.id, details: details)
                }
            }

            if let series = try await findTVSeries(for: query) {
                let details = await fetchTVSeriesDetails(series.id, title: query.title)
                return Self.entry(tvSeriesID: series.id, details: details)
            }
        } catch {
            print("Warning: TMDb search failed for '\(query.title)': \(error)")
        }

        return Self.entry(details: TMDbDetails())
    }

    /// Searches the full title, then, for "Wallace & Gromit: The Wrong Trousers", the subtitle alone.
    private func findMovie(for query: TitleQuery) async throws -> MovieListItem? {
        let movies = try await metadataSource.searchMovies(query: query.searchText)
        if let movie = TitleMatcher.bestMovie(in: movies.results, for: query) {
            return movie
        }

        guard let subtitle = TitleMatcher.subtitle(in: query.searchText) else {
            return nil
        }
        let subtitleMovies = try await metadataSource.searchMovies(query: subtitle)
        return TitleMatcher.bestMovie(in: subtitleMovies.results, for: query, alternativeTitle: subtitle)
    }

    /// Searches the full title, then, for a special such as "Doctor Who: Joy to the World", the series name.
    private func findTVSeries(for query: TitleQuery) async throws -> TVSeriesListItem? {
        let series = try await metadataSource.searchTVSeries(query: query.searchText)
        if let match = TitleMatcher.bestTVSeries(in: series.results, for: query) {
            return match
        }

        guard let seriesName = TitleMatcher.seriesName(in: query.searchText) else {
            return nil
        }
        let seriesResults = try await metadataSource.searchTVSeries(query: seriesName)
        return TitleMatcher.bestTVSeries(in: seriesResults.results, named: seriesName)
    }

    private static func entry(movieID: Int? = nil, tvSeriesID: Int? = nil, details: TMDbDetails) -> TMDbCacheEntry {
        TMDbCacheEntry(
            tmdbMovieID: movieID,
            tmdbTVSeriesID: tvSeriesID,
            cachedAt: Date(),
            matcherVersion: TitleMatcher.version,
            genres: details.genres,
            certification: details.certification,
            voteAverage: details.voteAverage,
            voteCount: details.voteCount,
            keywords: details.keywords,
            watchProviders: details.watchProviders
        )
    }

}

// MARK: - Detail Fetching

extension TMDbLookupService {

    /// The enriched detail fields fetched from TMDb for a single title.
    private struct TMDbDetails {
        var genres: [String]?
        var certification: String?
        var voteAverage: Double?
        var voteCount: Int?
        var keywords: [String]?
        var watchProviders: [String]?
        var runtime: Int?
    }

    /// Fetches movie details in a single request, appending the release dates,
    /// keywords and watch providers. A failed request leaves every detail
    /// field empty for this title.
    private func fetchMovieDetails(_ movieID: Int, title: String) async -> TMDbDetails {
        do {
            let response = try await metadataSource.movieDetails(
                forMovie: movieID, appending: [.releaseDates, .keywords, .watchProviders]
            )

            return TMDbDetails(
                genres: response.movie.genres?.map(\.name).nonEmptyOrNil,
                certification: response.releaseDates.flatMap(Self.gbCertification(from:)),
                voteAverage: response.movie.voteAverage,
                voteCount: response.movie.voteCount,
                keywords: response.keywords?.map(\.name).nonEmptyOrNil,
                watchProviders: Self.gbWatchProviders(from: response.watchProviders),
                runtime: response.movie.runtime
            )
        } catch {
            print("Warning: TMDb movie details failed for '\(title)': \(error)")
            return TMDbDetails()
        }
    }

    /// Fetches TV series details. Mirrors `fetchMovieDetails` but uses
    /// content ratings (rather than release dates) for the GB certification.
    private func fetchTVSeriesDetails(_ tvSeriesID: Int, title: String) async -> TMDbDetails {
        do {
            let response = try await metadataSource.tvSeriesDetails(
                forTVSeries: tvSeriesID, appending: [.contentRatings, .keywords, .watchProviders]
            )

            return TMDbDetails(
                genres: response.tvSeries.genres?.map(\.name).nonEmptyOrNil,
                certification: response.contentRatings.flatMap(Self.gbCertification(from:)),
                voteAverage: response.tvSeries.voteAverage,
                voteCount: response.tvSeries.voteCount,
                keywords: response.keywords?.map(\.name).nonEmptyOrNil,
                watchProviders: Self.gbWatchProviders(from: response.watchProviders)
            )
        } catch {
            print("Warning: TMDb TV details failed for '\(title)': \(error)")
            return TMDbDetails()
        }
    }

}

// MARK: - GB Field Extraction

extension TMDbLookupService {

    /// The GB/BBFC certification from a movie's release dates: the first
    /// non-empty certification among the GB country's release dates.
    static func gbCertification(from releaseDates: [MovieReleaseDatesByCountry]) -> String? {
        guard let gbReleases = releaseDates.first(where: { $0.countryCode == region }) else {
            return nil
        }

        return gbReleases.releaseDates
            .map(\.certification)
            .first { !$0.isEmpty }
    }

    /// The GB certification from a TV series' content ratings.
    static func gbCertification(from contentRatings: [ContentRating]) -> String? {
        guard let gbRating = contentRatings.first(where: { $0.countryCode == region }) else {
            return nil
        }

        return gbRating.rating.isEmpty ? nil : gbRating.rating
    }

    /// GB streaming provider names — flat-rate (subscription), ad-supported, and
    /// free, in that priority order, deduplicated. Buy/rent are excluded.
    static func gbWatchProviders(from providersByCountry: [String: ShowWatchProvider]?) -> [String]? {
        guard let streaming = providersByCountry?[region] else {
            return nil
        }

        let ordered = (streaming.flatRate ?? []) + (streaming.ads ?? []) + (streaming.free ?? [])

        var seen: Set<String> = []
        let names = ordered.map(\.name).filter { seen.insert($0).inserted }

        return names.nonEmptyOrNil
    }

}

// MARK: - Enrichment

extension TMDbLookupService {

    private func enrichChannels(_ channels: [Channel]) async -> [Channel] {
        var enrichedChannels: [Channel] = []
        for channel in channels {
            var enrichedChannel = channel
            var enrichedSchedules: [DaySchedule] = []
            for schedule in channel.schedules {
                let enrichedProgrammes = await enrichProgrammes(schedule.programmes)
                enrichedSchedules.append(DaySchedule(date: schedule.date, programmes: enrichedProgrammes))
            }
            enrichedChannel.schedules = enrichedSchedules
            enrichedChannels.append(enrichedChannel)
        }

        return enrichedChannels
    }

    private func enrichProgrammes(_ programmes: [Programme]) async -> [Programme] {
        var enrichedProgrammes: [Programme] = []
        for programme in programmes {
            var enrichedProgramme = programme
            if let cached = await cache.lookup(Self.query(for: programme).cacheKey) {
                enrichedProgramme.tmdbMovieID = cached.tmdbMovieID
                enrichedProgramme.tmdbTVSeriesID = cached.tmdbTVSeriesID
                enrichedProgramme.genres = cached.genres
                enrichedProgramme.certification = cached.certification
                // A rating from a handful of votes (often a single 10/10) is noise.
                let hasEnoughVotes = (cached.voteCount ?? 0) >= TitleMatcher.minimumVotesForRating
                enrichedProgramme.voteAverage = hasEnoughVotes ? cached.voteAverage : nil
                enrichedProgramme.voteCount = cached.voteCount
                enrichedProgramme.keywords = cached.keywords
                enrichedProgramme.watchProviders = cached.watchProviders
            }
            enrichedProgrammes.append(enrichedProgramme)
        }

        return enrichedProgrammes
    }

}

// MARK: - ProgressCounter

private actor ProgressCounter {

    private let total: Int
    private let interval: Int
    private var count = 0

    init(total: Int, interval: Int) {
        self.total = total
        self.interval = interval
    }

    func increment() {
        count += 1
        if count % interval == 0 {
            print("TMDb lookup progress: \(count)/\(total)")
        }
    }

}

// MARK: - Helpers

private extension Array {

    /// Returns `nil` for an empty array so optional/`encodeIfPresent` fields are
    /// omitted from output rather than serialised as `[]`.
    var nonEmptyOrNil: [Element]? {
        isEmpty ? nil : self
    }

}
