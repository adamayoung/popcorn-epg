//
//  EPGService.swift
//  PopcornEPG
//
//  Copyright © 2026 Adam Young.
//

import Foundation

struct EPGService {

    private static let maxSubbouquetID = 20
    /// The schedule endpoint rejects requests for more than 20 SIDs with HTTP 400 ("Invalid sid count").
    private static let maxSIDsPerScheduleRequest = 20

    private let apiClient: any SkyAPI
    private let maxConcurrentRequests: Int

    init(apiClient: any SkyAPI, maxConcurrentRequests: Int = SkyAPIClient.maxConnectionsPerHost) {
        self.apiClient = apiClient
        self.maxConcurrentRequests = maxConcurrentRequests
    }

    init() {
        self.init(apiClient: SkyAPIClient())
    }

    func fetchAllChannels() async -> [Channel] {
        let allServices = await fetchAllServices()
        return buildChannels(from: allServices)
    }

    func fetchSchedules(for channels: [Channel], dates: [String]) async -> EPGData {
        let schedulesBySID = await fetchAllSchedules(for: channels, dates: dates)
        let epgChannels = assembleChannels(channels, schedulesBySID: schedulesBySID, dates: dates)
        return EPGData(dates: dates, channels: epgChannels)
    }

}

// MARK: - Channel Fetching

extension EPGService {

    private func fetchAllServices() async -> [(service: SkyServicesResponse.Service, region: RegionRef)] {
        await withTaskGroup(
            of: [(service: SkyServicesResponse.Service, region: RegionRef)].self
        ) { group in
            for bouquet in Bouquet.all {
                for subbouquetID in 1 ... Self.maxSubbouquetID {
                    group.addTask {
                        do {
                            let response = try await apiClient.fetchServices(
                                bouquetID: bouquet.id, subbouquetID: subbouquetID
                            )
                            let region = RegionRef(bouquet: bouquet.id, subBouquet: subbouquetID)
                            return response.services.map { (service: $0, region: region) }
                        } catch {
                            return []
                        }
                    }
                }
            }

            var results: [(service: SkyServicesResponse.Service, region: RegionRef)] = []
            for await batch in group {
                results.append(contentsOf: batch)
            }

            return results
        }
    }

    func buildChannels(
        from allServices: [(service: SkyServicesResponse.Service, region: RegionRef)]
    ) -> [Channel] {
        var channelsBySID: [String: (service: SkyServicesResponse.Service, numbersByRegion: [RegionRef: String])] = [:]

        for (service, region) in allServices {
            guard !service.isAdult else {
                continue
            }

            if var existing = channelsBySID[service.sid] {
                existing.numbersByRegion[region] = service.c
                channelsBySID[service.sid] = existing
            } else {
                channelsBySID[service.sid] = (service: service, numbersByRegion: [region: service.c])
            }
        }

        return channelsBySID.values.map { service, numbersByRegion in
            var grouped: [String: [RegionRef]] = [:]
            for (region, channelNumber) in numbersByRegion {
                grouped[channelNumber, default: []].append(region)
            }

            let channelNumbers = grouped.map { channelNumber, regions in
                ChannelNumberMapping(
                    channelNumber: channelNumber,
                    regions: regions.sorted { ($0.bouquet, $0.subBouquet) < ($1.bouquet, $1.subBouquet) }
                )
            }.sorted { $0.channelNumber < $1.channelNumber }

            return Channel(
                sid: service.sid,
                name: service.t,
                logoURL: "https://epgstatic.sky.com/epgdata/1.0/newchanlogos/600/600/skychb\(service.sid).png",
                isHD: service.isHD,
                type: service.isRadio ? .radio : .tv,
                channelNumbers: channelNumbers,
                schedules: []
            )
        }
    }

}

// MARK: - Schedule Fetching

extension EPGService {

    private func fetchAllSchedules(
        for channels: [Channel],
        dates: [String]
    ) async -> [String: [String: [Programme]]] {
        let semaphore = AsyncSemaphore(limit: maxConcurrentRequests)

        var schedulesBySID: [String: [String: [Programme]]] = [:]
        for channel in channels {
            schedulesBySID[channel.sid] = [:]
        }

        let channelBatches = Self.scheduleRequestBatches(of: channels)

        for date in dates {
            await withTaskGroup(of: [(String, [Programme])].self) { group in
                for batch in channelBatches {
                    group.addTask {
                        await semaphore.wait()
                        defer { Task { await semaphore.signal() } }
                        return await self.fetchBatchSchedules(channels: batch, date: date)
                    }
                }

                for await results in group {
                    for (sid, programmes) in results {
                        schedulesBySID[sid]?[date] = programmes
                    }
                }
            }

            print("Fetched schedule for \(date).")
        }

        return schedulesBySID
    }

    static func scheduleRequestBatches(of channels: [Channel]) -> [[Channel]] {
        stride(from: 0, to: channels.count, by: maxSIDsPerScheduleRequest).map { start in
            Array(channels[start ..< min(start + maxSIDsPerScheduleRequest, channels.count)])
        }
    }

    private func fetchBatchSchedules(channels: [Channel], date: String) async -> [(String, [Programme])] {
        if channels.count == 1, let channel = channels.first {
            return await [fetchChannelSchedule(channel: channel, date: date)]
        }

        do {
            let response = try await apiClient.fetchSchedule(date: date, sids: channels.map(\.sid))
            let eventsBySID = Self.eventsBySID(in: response)
            return channels.map { channel in
                (channel.sid, Self.programmes(from: eventsBySID[channel.sid] ?? []))
            }
        } catch {
            print("Warning: Failed to fetch schedule batch of \(channels.count) channels on \(date): \(error)")
            var results: [(String, [Programme])] = []
            for channel in channels {
                await results.append(fetchChannelSchedule(channel: channel, date: date))
            }
            return results
        }
    }

    private func fetchChannelSchedule(channel: Channel, date: String) async -> (String, [Programme]) {
        let programmes: [Programme]
        do {
            let response = try await apiClient.fetchSchedule(date: date, sids: [channel.sid])
            programmes = Self.programmes(from: response.schedule?.first?.events ?? [])
        } catch {
            print("Warning: Failed to fetch schedule for \(channel.name) (\(channel.sid)) on \(date): \(error)")
            programmes = []
        }

        return (channel.sid, programmes)
    }

    static func eventsBySID(in response: SkyScheduleResponse) -> [String: [SkyScheduleResponse.Event]] {
        let entries = (response.schedule ?? []).map { ($0.sid, $0.events ?? []) }
        return Dictionary(entries) { first, _ in first }
    }

    static func programmes(from events: [SkyScheduleResponse.Event]) -> [Programme] {
        events.map { event in
            let imageUUID = event.programmeuuid
                ?? event.seasonuuid
                ?? event.seriesuuid

            let (title, description) = stitchTruncatedTitle(event.t, description: cleanDescription(event.sy))
            let (seasonNumber, episodeNumber) = sanitisedNumbers(
                season: event.seasonnumber, episode: event.episodenumber
            )

            return Programme(
                title: title,
                description: description,
                startTime: event.st,
                duration: event.d,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                isPremiere: event.new ?? false,
                imageURL: imageUUID.map {
                    "https://images.metadata.sky.com/pd-image/\($0)/cover"
                }
            )
        }
    }

    private func assembleChannels(
        _ channels: [Channel],
        schedulesBySID: [String: [String: [Programme]]],
        dates: [String]
    ) -> [Channel] {
        channels.compactMap { channel -> Channel? in
            guard let dateSchedules = schedulesBySID[channel.sid] else {
                return nil
            }

            let daySchedules = dates.compactMap { date -> DaySchedule? in
                guard let programmes = dateSchedules[date], !programmes.isEmpty else {
                    return nil
                }
                return DaySchedule(date: date, programmes: programmes)
            }

            guard !daySchedules.isEmpty else {
                return nil
            }

            var channelWithSchedules = channel
            channelWithSchedules.schedules = daySchedules
            return channelWithSchedules
        }
    }

}

// MARK: - Description Cleanup

extension EPGService {

    // swiftlint:disable:next force_try
    private static let featureTagPattern = try! NSRegularExpression(
        pattern: #"\s*\[(AD|HD|S|SL|W|BSL|3D|UHD|PG|CE|,\s*)*\]\s*"#
    )

    static func cleanDescription(_ description: String?) -> String? {
        guard let description, !description.isEmpty else {
            return nil
        }

        let range = NSRange(description.startIndex..., in: description)
        let cleaned = featureTagPattern.stringByReplacingMatches(
            in: description, range: range, withTemplate: ""
        ).trimmingCharacters(in: .whitespaces)

        return cleaned.isEmpty ? nil : cleaned
    }

}

// MARK: - Title and Episode Cleanup

extension EPGService {

    /// Longest title continuation accepted from a description; anything longer is prose, not a title.
    static let maxTitleContinuationLength = 80

    /// Sky cuts long titles and carries the rest at the start of the description:
    /// "Forensics: Catching The..." / "...Killer: A Grave With Two Bodies: When 16-year-old...". The
    /// continuation runs to the first ": ", ". " or " (" (a year such as "(2011)" stays in the description).
    /// Titles cut without a continuation ("Kimbie Home: Essential Offers &...") are left alone.
    static func stitchTruncatedTitle(_ title: String, description: String?) -> (String, String?) {
        guard let description,
              let continuation = dropLeadingEllipsis(description)
        else {
            return (title, description)
        }

        let separators = [": ", ". ", " ("]
        let firstSeparator = separators
            .compactMap { continuation.range(of: $0) }
            .min { $0.lowerBound < $1.lowerBound }

        let titleEnd = firstSeparator?.lowerBound ?? continuation.endIndex
        let rest: Substring
        if let firstSeparator {
            // Keep the "(" of a bracketed year; drop ": " and ". ".
            let restStart = continuation[firstSeparator].hasSuffix("(")
                ? continuation.index(before: firstSeparator.upperBound)
                : firstSeparator.upperBound
            rest = continuation[restStart...]
        } else {
            rest = ""
        }

        let tail = continuation[..<titleEnd].trimmingCharacters(in: .whitespaces)
        guard !tail.isEmpty, tail.count <= maxTitleContinuationLength else {
            return (title, description)
        }

        var head = title.trimmingCharacters(in: .whitespaces)
        for ellipsis in ["...", "…"] where head.hasSuffix(ellipsis) {
            head = String(head.dropLast(ellipsis.count)).trimmingCharacters(in: .whitespaces)
        }

        let remaining = rest.trimmingCharacters(in: .whitespaces)
        return ("\(head) \(tail)", remaining.isEmpty ? nil : remaining)
    }

    private static func dropLeadingEllipsis(_ text: String) -> Substring? {
        for ellipsis in ["...", "…"] where text.hasPrefix(ellipsis) {
            return text.dropFirst(ellipsis.count)
        }
        return nil
    }

    /// Sky uses 0 for "no number", and on sport and news puts the year in the season and a running count
    /// in the episode ("Rivals: Fury v Joshua", season 2026, episode 568). Neither is a real season or
    /// episode, so both are dropped.
    static func sanitisedNumbers(season: Int?, episode: Int?) -> (season: Int?, episode: Int?) {
        if let season, (1900 ... 2100).contains(season) {
            return (nil, nil)
        }

        return (season == 0 ? nil : season, episode == 0 ? nil : episode)
    }

}

// MARK: - AsyncSemaphore

actor AsyncSemaphore {

    private let limit: Int
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
        self.permits = limit
    }

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func signal() {
        if waiters.isEmpty {
            permits += 1
        } else {
            let waiter = waiters.removeFirst()
            waiter.resume()
        }
    }

}
