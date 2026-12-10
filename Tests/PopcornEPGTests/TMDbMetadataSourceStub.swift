//
//  TMDbMetadataSourceStub.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation
@testable import PopcornEPG
import TMDb

/// Returns canned search results and details keyed by title/ID, and records every call.
/// `movieIDsByTitle` / `tvSeriesIDsByTitle` answer with one well-known result named exactly as the query;
/// `movieResultsByTitle` / `tvSeriesResultsByTitle` give the full result list instead.
/// A details request for an ID with no canned response throws.
final class TMDbMetadataSourceStub: TMDbMetadataSource, @unchecked Sendable {

    enum Call: Equatable {
        case searchMovies(String)
        case searchTVSeries(String)
        case movieDetails(Int, MovieAppendOption)
        case tvSeriesDetails(Int, TVSeriesAppendOption)
    }

    struct StubError: Error {}

    private let movieIDsByTitle: [String: Int]
    private let tvSeriesIDsByTitle: [String: Int]
    private let failingSearchTitles: Set<String>
    private let movieDetailsByID: [Int: MovieDetailsResponse]
    private let tvSeriesDetailsByID: [Int: TVSeriesDetailsResponse]
    private let movieResultsByTitle: [String: [MovieListItem]]
    private let tvSeriesResultsByTitle: [String: [TVSeriesListItem]]

    private let lock = NSLock()
    private var recordedCalls: [Call] = []

    init(
        movieIDsByTitle: [String: Int] = [:],
        tvSeriesIDsByTitle: [String: Int] = [:],
        failingSearchTitles: Set<String> = [],
        movieDetailsByID: [Int: MovieDetailsResponse] = [:],
        tvSeriesDetailsByID: [Int: TVSeriesDetailsResponse] = [:],
        movieResultsByTitle: [String: [MovieListItem]] = [:],
        tvSeriesResultsByTitle: [String: [TVSeriesListItem]] = [:]
    ) {
        self.movieIDsByTitle = movieIDsByTitle
        self.tvSeriesIDsByTitle = tvSeriesIDsByTitle
        self.failingSearchTitles = failingSearchTitles
        self.movieDetailsByID = movieDetailsByID
        self.tvSeriesDetailsByID = tvSeriesDetailsByID
        self.movieResultsByTitle = movieResultsByTitle
        self.tvSeriesResultsByTitle = tvSeriesResultsByTitle
    }

    var calls: [Call] {
        lock.withLock { recordedCalls }
    }

    func searchMovies(query: String) async throws -> MoviePageableList {
        record(.searchMovies(query))
        if failingSearchTitles.contains(query) {
            throw StubError()
        }

        let results = movieResultsByTitle[query]
            ?? movieIDsByTitle[query].map { [TMDbFixtures.movie(id: $0, title: query, voteCount: 1000)] }
            ?? []
        return MoviePageableList(results: results)
    }

    func searchTVSeries(query: String) async throws -> TVSeriesPageableList {
        record(.searchTVSeries(query))
        if failingSearchTitles.contains(query) {
            throw StubError()
        }

        let results = tvSeriesResultsByTitle[query]
            ?? tvSeriesIDsByTitle[query].map { [TMDbFixtures.tvSeries(id: $0, name: query, voteCount: 1000)] }
            ?? []
        return TVSeriesPageableList(results: results)
    }

    func movieDetails(forMovie id: Int, appending: MovieAppendOption) async throws -> MovieDetailsResponse {
        record(.movieDetails(id, appending))
        guard let response = movieDetailsByID[id] else {
            throw StubError()
        }

        return response
    }

    func tvSeriesDetails(forTVSeries id: Int, appending: TVSeriesAppendOption) async throws -> TVSeriesDetailsResponse {
        record(.tvSeriesDetails(id, appending))
        guard let response = tvSeriesDetailsByID[id] else {
            throw StubError()
        }

        return response
    }

    private func record(_ call: Call) {
        lock.withLock { recordedCalls.append(call) }
    }

}
