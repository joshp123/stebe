import Foundation
import Observation

// Live and deterministic service implementations wired via `provide live` / `provide preview`.

public struct LiveClock: Clock {
    public init() {}

    public func nowIso() -> String {
        Date.now.ISO8601Format()
    }
}

public struct FixedClock: Clock {
    public let iso: String

    public init(_ iso: String) {
        self.iso = iso
    }

    public func nowIso() -> String {
        iso
    }
}

public struct FilePersistence: Persistence {
    public let url: URL?

    public init(url: URL? = FilePersistence.defaultPersistenceURL()) {
        self.url = url
    }

    public static func defaultPersistenceURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let bundleId = Bundle.main.bundleIdentifier ?? "dev.stebe.sample.Flighty"
        return base.appendingPathComponent(bundleId, isDirectory: true).appendingPathComponent("flighty.json")
    }

    public func loadCatalog() throws -> FlightyCatalog? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(FlightyCatalog.self, from: data)
    }

    public func saveCatalog(catalog: FlightyCatalog) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(catalog)
        try data.write(to: url, options: .atomic)
    }
}

public struct InMemoryPersistence: Persistence {
    public init() {}

    public func loadCatalog() throws -> FlightyCatalog? {
        nil
    }

    public func saveCatalog(catalog: FlightyCatalog) throws {}
}

public enum FlightFeedError: Error, LocalizedError, Sendable {
    case notFound(String)
    case calendarSyncFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let query):
            return "No active aviation dispatch schedule matched \"\(query)\"."
        case .calendarSyncFailed(let reason):
            return reason
        }
    }
}

private enum FlightDirectory {
    static func normalizeCode(_ raw: String) -> String {
        raw.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func knownDispatchFlights() -> [String: FlightRecord] {
        let jl44 = FlightRecord(
            id: "jl-44-20261226",
            flightNumber: "JL 44",
            airline: "Japan Airlines",
            airlineCode: "JL",
            aircraftModel: "Airbus A350-1000",
            aircraftRegistration: "JA03WJ",
            aircraftAgeYears: 1.6,
            originCode: "LHR",
            originCity: "London Heathrow",
            originCountry: "GB",
            destCode: "HND",
            destCity: "Tokyo Haneda",
            destCountry: "JP",
            departureIso: "2026-12-26T19:00:00Z",
            arrivalIso: "2026-12-27T08:05:00Z",
            depTimeDisplay: "19:00",
            arrTimeDisplay: "17:05+1",
            dateLabel: "Sat, 26 Dec",
            depTerminal: "T3",
            depGate: "C62",
            arrTerminal: "T3",
            arrGate: "114",
            baggageBelt: "Belt 3",
            seat: "7A",
            status: .onTime,
            delayMinutes: 0,
            distanceMiles: 5974,
            durationMinutes: 785,
            progress: 0.0,
            onTimePercent: 94,
            delayReason: "Inbound JL 43 parked early at Heathrow Terminal 3.",
            inboundFlightNumber: "JL 43",
            inboundRoute: "HND -> LHR · JL 43",
            inboundStatus: "At Gate C62 · Ready for boarding"
        )
        let af1241 = FlightRecord(
            id: "af-1241-20261227",
            flightNumber: "AF 1241",
            airline: "Air France",
            airlineCode: "AF",
            aircraftModel: "Airbus A220-300",
            aircraftRegistration: "F-HZUM",
            aircraftAgeYears: 2.3,
            originCode: "AMS",
            originCity: "Amsterdam",
            originCountry: "NL",
            destCode: "CDG",
            destCity: "Paris Charles de Gaulle",
            destCountry: "FR",
            departureIso: "2026-12-27T16:10:00Z",
            arrivalIso: "2026-12-27T17:35:00Z",
            depTimeDisplay: "16:10",
            arrTimeDisplay: "17:35",
            dateLabel: "Sun, 27 Dec",
            depTerminal: "T1",
            depGate: "C09",
            arrTerminal: "2F",
            arrGate: "F28",
            baggageBelt: "Belt 19",
            seat: "8C",
            status: .onTime,
            delayMinutes: 0,
            distanceMiles: 247,
            durationMinutes: 85,
            progress: 0.0,
            onTimePercent: 91,
            delayReason: "Normal Eurocontrol corridor with clear visibility.",
            inboundFlightNumber: "AF 1240",
            inboundRoute: "CDG -> AMS · AF 1240",
            inboundStatus: "Scheduled on time at Gate C09"
        )
        let lh989 = FlightRecord(
            id: "lh-989-20261230",
            flightNumber: "LH 989",
            airline: "Lufthansa",
            airlineCode: "LH",
            aircraftModel: "Airbus A320neo",
            aircraftRegistration: "D-AINP",
            aircraftAgeYears: 5.4,
            originCode: "AMS",
            originCity: "Amsterdam",
            originCountry: "NL",
            destCode: "FRA",
            destCity: "Frankfurt",
            destCountry: "DE",
            departureIso: "2026-12-30T11:25:00Z",
            arrivalIso: "2026-12-30T12:40:00Z",
            depTimeDisplay: "11:25",
            arrTimeDisplay: "12:40",
            dateLabel: "Wed, 30 Dec",
            depTerminal: "T1",
            depGate: "B22",
            arrTerminal: "T1",
            arrGate: "A19",
            baggageBelt: "Belt 14",
            seat: "10F",
            status: .onTime,
            delayMinutes: 0,
            distanceMiles: 228,
            durationMinutes: 75,
            progress: 0.0,
            onTimePercent: 87,
            delayReason: "No runway restrictions reported at Frankfurt.",
            inboundFlightNumber: "LH 988",
            inboundRoute: "FRA -> AMS · LH 988",
            inboundStatus: "On schedule"
        )
        let vs19 = FlightRecord(
            id: "vs-19-20270108",
            flightNumber: "VS 19",
            airline: "Virgin Atlantic",
            airlineCode: "VS",
            aircraftModel: "Airbus A350-1000",
            aircraftRegistration: "G-VLUX",
            aircraftAgeYears: 6.1,
            originCode: "LHR",
            originCity: "London Heathrow",
            originCountry: "GB",
            destCode: "SFO",
            destCity: "San Francisco",
            destCountry: "US",
            departureIso: "2027-01-08T11:40:00Z",
            arrivalIso: "2027-01-08T22:50:00Z",
            depTimeDisplay: "11:40",
            arrTimeDisplay: "14:50",
            dateLabel: "Fri, 8 Jan",
            depTerminal: "T3",
            depGate: "18",
            arrTerminal: "Intl",
            arrGate: "A6",
            baggageBelt: "Belt 9",
            seat: "6A",
            status: .onTime,
            delayMinutes: 0,
            distanceMiles: 5367,
            durationMinutes: 670,
            progress: 0.0,
            onTimePercent: 90,
            delayReason: "North Atlantic jet stream forecast favourable.",
            inboundFlightNumber: "VS 20",
            inboundRoute: "SFO -> LHR · VS 20",
            inboundStatus: "Scheduled on time"
        )
        return [
            "JL44": jl44,
            "AF1241": af1241,
            "LH989": lh989,
            "VS19": vs19,
        ]
    }
}

public struct LiveFlightFeed: FlightFeed {
    public init() {}

    public func lookupFlight(query: String, referenceIso: String) throws -> FlightRecord {
        let key = FlightDirectory.normalizeCode(query)
        guard let found = FlightDirectory.knownDispatchFlights()[key] else {
            throw FlightFeedError.notFound(query)
        }
        return found
    }

    public func syncCalendar(referenceIso: String) throws -> [FlightRecord] {
        guard let lh = FlightDirectory.knownDispatchFlights()["LH989"] else { return [] }
        return [lh]
    }
}

public struct PreviewFlightFeed: FlightFeed {
    public init() {}

    public func lookupFlight(query: String, referenceIso: String) throws -> FlightRecord {
        let key = FlightDirectory.normalizeCode(query)
        guard let found = FlightDirectory.knownDispatchFlights()[key] else {
            throw FlightFeedError.notFound(query)
        }
        return found
    }

    public func syncCalendar(referenceIso: String) throws -> [FlightRecord] {
        guard let lh = FlightDirectory.knownDispatchFlights()["LH989"] else { return [] }
        return [lh]
    }
}

public struct FailingFlightFeed: FlightFeed {
    public let reason: String

    public init(reason: String = "Calendar importer timed out reaching iCloud.") {
        self.reason = reason
    }

    public func lookupFlight(query: String, referenceIso: String) throws -> FlightRecord {
        throw FlightFeedError.notFound(query)
    }

    public func syncCalendar(referenceIso: String) throws -> [FlightRecord] {
        throw FlightFeedError.calendarSyncFailed(reason)
    }
}

// Pure-Foundation computed view-model structs & Protobuf helpers (zero SwiftUI imports).

public struct PassportRankItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let metricLabel: String
    public let shareFraction: Double

    public init(id: String, title: String, subtitle: String, metricLabel: String, shareFraction: Double) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.metricLabel = metricLabel
        self.shareFraction = shareFraction
    }
}

public struct PassportSummary: Sendable, Equatable {
    public let filter: PassportYearFilter
    public let periodLabel: String
    public let flightCount: Int
    public let onTimeFlightCount: Int
    public let totalMiles: Int
    public let totalMinutes: Int
    public let countriesCount: Int
    public let airportsCount: Int
    public let airlinesCount: Int
    public let totalDelayMinutes: Int
    public let onTimePercent: Int
    public let longestFlightText: String
    public let topAircraft: [PassportRankItem]
    public let topRoutes: [PassportRankItem]

    public var flightCountText: String { "\(flightCount)" }
    public var countriesCountText: String { "\(countriesCount)" }
    public var airportsCountText: String { "\(airportsCount)" }
    public var airlinesCountText: String { "\(airlinesCount)" }
    public var onTimePercentText: String { "\(onTimePercent)%" }

    public var milesFormatted: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        let base = formatter.string(from: NSNumber(value: totalMiles)) ?? "\(totalMiles)"
        return "\(base) mi"
    }

    public var hoursFormatted: String {
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if mins == 0 { return "\(hours)h" }
        return "\(hours)h \(mins)m"
    }

    public var earthLapsFormatted: String {
        let laps = Double(totalMiles) / 24901.0
        return String(format: "%.1fx Around Earth", laps)
    }

    public var delayFormatted: String {
        if totalDelayMinutes <= 0 { return "0m" }
        let hours = totalDelayMinutes / 60
        let mins = totalDelayMinutes % 60
        if hours == 0 { return "\(mins)m" }
        return "\(hours)h \(mins)m"
    }

    public var hasTopAircraft: Bool { !topAircraft.isEmpty }
    public var hasTopRoutes: Bool { !topRoutes.isEmpty }
    public var ringTotal: Int {
        max(flightCount, 1)
    }
}

public extension FlightRecord {
    var routePairLabel: String {
        "\(originCode) -> \(destCode)"
    }

    var routeCitiesLabel: String {
        "\(originCity) to \(destCity)"
    }

    var durationFormatted: String {
        let total = Int(max(durationMinutes, 0))
        let h = total / 60
        let m = total % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }

    var distanceFormatted: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        let base = formatter.string(from: NSNumber(value: distanceMiles)) ?? "\(distanceMiles)"
        return "\(base) mi"
    }

    var aircraftAgeFormatted: String {
        String(format: "%.1f yrs", aircraftAgeYears)
    }

    var onTimeForecastText: String {
        if status == .delayed {
            return "\(onTimePercent)% On-Time · +\(delayMinutes)m Flow Delay"
        }
        if status == .landed {
            if delayMinutes < 0 {
                return "Arrived \(abs(delayMinutes))m early"
            }
            if delayMinutes > 0 {
                return "Arrived \(delayMinutes)m late"
            }
            return "Arrived on schedule"
        }
        return "\(onTimePercent)% On-Time · Low ATC Risk"
    }

    var statusShortLabel: String {
        if status == .delayed && delayMinutes > 0 {
            return "DELAY +\(delayMinutes)M"
        }
        return String(localized: status.paletteLabel)
    }

    var isDelayedStatus: Bool {
        status == .delayed || delayMinutes > 10
    }

    var isCompletedFlight: Bool {
        status == .landed
    }

    var countdownLabel: String {
        switch status {
        case .inFlight:
            let rem = Int(Double(max(durationMinutes, 0)) * (1.0 - min(max(progress, 0.0), 1.0)))
            let h = rem / 60
            let m = rem % 60
            return "\(h)H \(m)M TO LANDING"
        case .boarding:
            return "BOARDING NOW · \(depGate)"
        case .delayed:
            return "DELAYED \(delayMinutes)M · \(dateLabel)"
        case .landed:
            if delayMinutes < 0 { return "EARLY \(abs(delayMinutes))M · \(dateLabel)" }
            if delayMinutes > 0 { return "LATE \(delayMinutes)M · \(dateLabel)" }
            return "ON TIME · \(dateLabel)"
        case .unspecified, .onTime:
            return "\(dateLabel) · \(depTimeDisplay)"
        }
    }

    var depGateSummary: String {
        depTerminal.isEmpty ? depGate : "\(depTerminal) · \(depGate)"
    }

    var arrGateSummary: String {
        arrTerminal.isEmpty ? arrGate : "\(arrTerminal) · \(arrGate)"
    }

    var gateAndSeatSummary: String {
        "\(depGate) · \(seat)"
    }

    var flightAndDateLabel: String {
        "\(flightNumber) · \(dateLabel)"
    }

    var departureYear: Int? {
        guard departureIso.count >= 4 else { return nil }
        return Int(departureIso.prefix(4))
    }

    var onTimeFraction: Double {
        min(max(Double(onTimePercent) / 100.0, 0.0), 1.0)
    }
}

public extension FlightStatus {
    var displayName: LocalizedStringResource {
        switch self {
        case .unspecified, .onTime: return "On Time"
        case .boarding: return "Boarding"
        case .delayed: return "Delayed"
        case .inFlight: return "In Flight"
        case .landed: return "Landed"
        }
    }
}

private enum FlightDateHelper {
    static func parse(_ iso: String) -> Date? {
        guard !iso.isEmpty else { return nil }
        return try? Date(iso, strategy: .iso8601)
    }

    static func syncAgeDescription(lastSyncIso: String, nowIso: String) -> String {
        guard let last = parse(lastSyncIso), let now = parse(nowIso) else {
            return "Not synced yet"
        }
        let deltaSec = max(0, Int(now.timeIntervalSince(last)))
        if deltaSec < 60 { return "Synced just now" }
        let mins = deltaSec / 60
        if mins < 60 { return "Synced \(mins)m ago" }
        let hours = mins / 60
        return "Synced \(hours)h ago"
    }
}

@Observable
@MainActor
public final class FlightyStore {
    public var flights: [FlightRecord]
    public var alertChannels: [AlertChannel]
    public var alertProfile: AlertProfile
    public var lastCalendarSyncIso: String
    public var calendarAccount: String

    public var lastMatchedFlight: FlightRecord? = nil
    public var lookupErrorMessage: String = "No active schedule matched that flight code."
    public var syncErrorMessage: String = "Could not reach the calendar flight importer."
    public var hasLoadError: Bool = false
    public var loadErrorMessage: String = "Saved flights could not be read because the file is corrupted."
    public var persistenceErrorMessage: String? = nil

    private let clock: any Clock
    private let persistence: any Persistence
    private let flightFeed: any FlightFeed

    public init(
        catalog: FlightyCatalog = StebeSample_defaultFlights.value,
        clock: any Clock,
        persistence: any Persistence,
        flightFeed: any FlightFeed
    ) {
        self.clock = clock
        self.persistence = persistence
        self.flightFeed = flightFeed
        do {
            if let loaded = try persistence.loadCatalog() {
                self.flights = loaded.flights
                self.alertChannels = loaded.alertChannels
                self.alertProfile = loaded.alertProfile == .unspecified ? .all : loaded.alertProfile
                self.lastCalendarSyncIso = loaded.lastCalendarSyncIso
                self.calendarAccount = loaded.calendarAccount
            } else {
                self.flights = catalog.flights
                self.alertChannels = catalog.alertChannels
                self.alertProfile = catalog.alertProfile == .unspecified ? .all : catalog.alertProfile
                self.lastCalendarSyncIso = catalog.lastCalendarSyncIso
                self.calendarAccount = catalog.calendarAccount
            }
        } catch {
            // Never silently overwrite unreadable user data on disk.
            self.flights = []
            self.alertChannels = catalog.alertChannels
            self.alertProfile = .all
            self.lastCalendarSyncIso = ""
            self.calendarAccount = catalog.calendarAccount
            self.hasLoadError = true
            self.loadErrorMessage = "Saved flight log could not be read: \(error.localizedDescription)"
        }
    }

    // MARK: - Deterministic Samples for Storyboard Routes & Alerts

    public var sampleFlightId: String {
        activeFlight?.id ?? flights.first?.id ?? "kl-861-20261225"
    }

    public var sampleLookupQuery: String {
        "JL 44"
    }

    public var sampleMatchedFlight: FlightRecord {
        if let lastMatchedFlight { return lastMatchedFlight }
        if let found = try? flightFeed.lookupFlight(query: "JL 44", referenceIso: clock.nowIso()) {
            return found
        }
        return flights.first ?? beginNewFlight()
    }

    // MARK: - Live Flight Board Queries

    public var upcomingFlights: [FlightRecord] {
        flights
            .filter { $0.status != .landed }
            .sorted { $0.departureIso < $1.departureIso }
    }

    public var activeFlight: FlightRecord? {
        upcomingFlights.first
    }

    public var secondaryUpcomingFlights: [FlightRecord] {
        let list = upcomingFlights
        guard list.count > 1 else { return [] }
        return Array(list.dropFirst())
    }

    public var hasSecondaryUpcomingFlights: Bool {
        !secondaryUpcomingFlights.isEmpty
    }

    public struct QuickPickOption: Identifiable, Sendable, Equatable {
        public let id: String
        public let code: String
        public let label: String
    }

    public var quickPickOptions: [QuickPickOption] {
        [
            QuickPickOption(id: "jl44", code: "JL 44", label: "JL 44 · London LHR -> Tokyo HND"),
            QuickPickOption(id: "af1241", code: "AF 1241", label: "AF 1241 · Amsterdam AMS -> Paris CDG"),
            QuickPickOption(id: "vs19", code: "VS 19", label: "VS 19 · London LHR -> San Francisco SFO"),
        ]
    }

    public var pastFlights: [FlightRecord] {
        flights
            .filter { $0.status == .landed }
            .sorted { $0.departureIso > $1.departureIso }
    }

    public func flight(id: String) -> FlightRecord? {
        flights.first { $0.id == id }
    }

    public func hasSearchResults(query: String) -> Bool {
        !searchFlights(query: query).isEmpty
    }

    public func searchFlights(query: String) -> [FlightRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return flights.filter { flight in
            flight.flightNumber.lowercased().contains(needle)
                || flight.airline.lowercased().contains(needle)
                || flight.originCode.lowercased().contains(needle)
                || flight.originCity.lowercased().contains(needle)
                || flight.destCode.lowercased().contains(needle)
                || flight.destCity.lowercased().contains(needle)
                || flight.aircraftModel.lowercased().contains(needle)
        }
    }

    // MARK: - Live Computed Flighty Passport Stats (Zero Hardcoded Counts)

    public func passportSummary(for filter: PassportYearFilter) -> PassportSummary {
        let matching = flights.filter { flight in
            switch filter {
            case .unspecified, .allTime:
                return true
            case .year2026:
                return flight.departureYear == 2026
            case .year2025:
                return flight.departureYear == 2025
            }
        }

        let periodLabel: String = switch filter {
        case .unspecified, .allTime: "All-Time"
        case .year2026: "2026"
        case .year2025: "2025"
        }

        var countries = Set<String>()
        var airports = Set<String>()
        var airlines = Set<String>()
        var totalMiles = 0
        var totalMinutes = 0
        var totalDelayMinutes = 0
        var onTimeCount = 0
        var longestFlight: FlightRecord? = nil
        var aircraftCounts: [String: (count: Int, miles: Int)] = [:]
        var routeCounts: [String: (count: Int, subtitle: String)] = [:]

        for flight in matching {
            if !flight.originCountry.isEmpty { countries.insert(flight.originCountry) }
            if !flight.destCountry.isEmpty { countries.insert(flight.destCountry) }
            if !flight.originCode.isEmpty { airports.insert(flight.originCode) }
            if !flight.destCode.isEmpty { airports.insert(flight.destCode) }
            if !flight.airline.isEmpty { airlines.insert(flight.airline) }

            let dist = Int(max(flight.distanceMiles, 0))
            let dur = Int(max(flight.durationMinutes, 0))
            totalMiles += dist
            totalMinutes += dur

            if flight.delayMinutes > 0 {
                totalDelayMinutes += Int(flight.delayMinutes)
            }
            if flight.delayMinutes <= 15 && flight.status != .delayed {
                onTimeCount += 1
            }

            if longestFlight == nil || flight.distanceMiles > (longestFlight?.distanceMiles ?? 0) {
                longestFlight = flight
            }

            if !flight.aircraftModel.isEmpty {
                let prev = aircraftCounts[flight.aircraftModel] ?? (0, 0)
                aircraftCounts[flight.aircraftModel] = (prev.count + 1, prev.miles + dist)
            }

            let pair = [flight.originCode, flight.destCode].sorted()
            let routeKey = "\(pair[0]) <-> \(pair[1])"
            let routeSub = "\(flight.originCity) · \(flight.destCity)"
            let prevRoute = routeCounts[routeKey] ?? (0, routeSub)
            routeCounts[routeKey] = (prevRoute.count + 1, prevRoute.subtitle)
        }

        let onTimePct = matching.isEmpty ? 100 : Int((Double(onTimeCount) / Double(matching.count) * 100.0).rounded())

        let longestText: String
        if let longest = longestFlight {
            longestText = "\(longest.originCode) -> \(longest.destCode) · \(longest.distanceFormatted)"
        } else {
            longestText = "No flights yet"
        }

        let sortedAircraft = aircraftCounts.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            if lhs.value.miles != rhs.value.miles { return lhs.value.miles > rhs.value.miles }
            return lhs.key < rhs.key
        }
        let maxAircraft = max(sortedAircraft.first?.value.count ?? 1, 1)
        let topAircraft = sortedAircraft.prefix(3).map { entry in
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.locale = Locale(identifier: "en_US")
            let milesStr = formatter.string(from: NSNumber(value: entry.value.miles)) ?? "\(entry.value.miles)"
            let plural = entry.value.count == 1 ? "flight" : "flights"
            return PassportRankItem(
                id: "ac-\(entry.key)",
                title: entry.key,
                subtitle: "\(entry.value.count) \(plural) · \(milesStr) mi",
                metricLabel: "\(entry.value.count)x",
                shareFraction: Double(entry.value.count) / Double(maxAircraft)
            )
        }

        let sortedRoutes = routeCounts.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            return lhs.key < rhs.key
        }
        let maxRoute = max(sortedRoutes.first?.value.count ?? 1, 1)
        let topRoutes = sortedRoutes.prefix(3).map { entry in
            PassportRankItem(
                id: "rt-\(entry.key)",
                title: entry.key,
                subtitle: entry.value.subtitle,
                metricLabel: "\(entry.value.count)x",
                shareFraction: Double(entry.value.count) / Double(maxRoute)
            )
        }

        return PassportSummary(
            filter: filter,
            periodLabel: periodLabel,
            flightCount: matching.count,
            onTimeFlightCount: onTimeCount,
            totalMiles: totalMiles,
            totalMinutes: totalMinutes,
            countriesCount: countries.count,
            airportsCount: airports.count,
            airlinesCount: airlines.count,
            totalDelayMinutes: totalDelayMinutes,
            onTimePercent: onTimePct,
            longestFlightText: longestText,
            topAircraft: topAircraft,
            topRoutes: topRoutes
        )
    }

    // MARK: - Alerts & Calendar Sync State

    public var isAllAlertsProfile: Bool {
        alertProfile != .critical
    }

    public var isCriticalAlertsProfile: Bool {
        alertProfile == .critical
    }

    public var syncStatusSummary: String {
        let age = FlightDateHelper.syncAgeDescription(lastSyncIso: lastCalendarSyncIso, nowIso: clock.nowIso())
        return "\(age) · \(upcomingFlights.count) upcoming"
    }

    public var enabledAlertCountText: String {
        let count = alertChannels.filter(\.isEnabled).count
        return "\(count) of \(alertChannels.count) active"
    }

    public func isChannelEnabled(id: String) -> Bool {
        alertChannels.first { $0.id == id }?.isEnabled ?? false
    }

    public func toggleAlertChannel(id: String) {
        guard let index = alertChannels.firstIndex(where: { $0.id == id }) else { return }
        alertChannels[index].isEnabled.toggle()
        persist()
    }

    public func setAlertChannelEnabled(id: String, isEnabled: Bool) {
        guard let index = alertChannels.firstIndex(where: { $0.id == id }) else { return }
        guard alertChannels[index].isEnabled != isEnabled else { return }
        alertChannels[index].isEnabled = isEnabled
        persist()
    }

    public func setAlertProfile(_ profile: AlertProfile) {
        alertProfile = profile
        for idx in alertChannels.indices {
            if profile == .critical {
                alertChannels[idx].isEnabled = alertChannels[idx].isCritical
            } else {
                alertChannels[idx].isEnabled = true
            }
        }
        persist()
    }

    public func useAllAlertsProfile() {
        setAlertProfile(.all)
    }

    public func useCriticalAlertsProfile() {
        setAlertProfile(.critical)
    }

    // MARK: - Mutations (Add / Lookup / Delete / Sync / Recovery)

    public func beginNewFlight() -> FlightRecord {
        FlightRecord(
            id: "flight-\(UUID().uuidString.prefix(8).lowercased())",
            flightNumber: "BA 438",
            airline: "British Airways",
            airlineCode: "BA",
            aircraftModel: "Airbus A320neo",
            aircraftRegistration: "G-TTNC",
            aircraftAgeYears: 3.9,
            originCode: "LHR",
            originCity: "London Heathrow",
            originCountry: "GB",
            destCode: "AMS",
            destCity: "Amsterdam",
            destCountry: "NL",
            departureIso: clock.nowIso(),
            arrivalIso: clock.nowIso(),
            depTimeDisplay: "18:15",
            arrTimeDisplay: "20:35",
            dateLabel: "Fri, 25 Dec",
            depTerminal: "T5",
            depGate: "A14",
            arrTerminal: "T3",
            arrGate: "D19",
            baggageBelt: "Belt 6",
            seat: "7F",
            status: .onTime,
            delayMinutes: 0,
            distanceMiles: 230,
            durationMinutes: 80,
            progress: 0.0,
            onTimePercent: 90,
            delayReason: "Clear corridor and normal Schiphol arrival spacing.",
            inboundFlightNumber: "BA 437",
            inboundRoute: "AMS -> LHR · BA 437",
            inboundStatus: "Scheduled on time"
        )
    }

    public func addFlight(_ draft: FlightRecord) {
        var record = draft
        let trimmedNum = record.flightNumber.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        record.flightNumber = trimmedNum.isEmpty ? "FL 100" : trimmedNum
        record.originCode = record.originCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        record.destCode = record.destCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if record.originCode.isEmpty { record.originCode = "AMS" }
        if record.destCode.isEmpty { record.destCode = "LHR" }
        if record.airline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            record.airline = "Commercial Carrier"
        }
        if record.id.isEmpty {
            record.id = "flight-\(UUID().uuidString.prefix(8).lowercased())"
        }
        if record.departureIso.isEmpty {
            record.departureIso = clock.nowIso()
        }
        if let existingIdx = flights.firstIndex(where: { $0.id == record.id }) {
            flights[existingIdx] = record
        } else {
            flights.insert(record, at: 0)
        }
        hasLoadError = false
        persist()
    }

    public func addMatchedFlight() {
        let record = sampleMatchedFlight
        addFlight(record)
    }

    public func deleteFlight(id: String) {
        flights.removeAll { $0.id == id }
        persist()
    }

    public func lookupFlight(_ query: String) async throws {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? sampleLookupQuery : trimmed
        do {
            let matched = try flightFeed.lookupFlight(query: candidate, referenceIso: clock.nowIso())
            lastMatchedFlight = matched
        } catch {
            lookupErrorMessage = error.localizedDescription
            throw error
        }
    }

    public func syncCalendar() async throws {
        do {
            let imported = try flightFeed.syncCalendar(referenceIso: clock.nowIso())
            for record in imported where !flights.contains(where: { $0.id == record.id }) {
                flights.append(record)
            }
            lastCalendarSyncIso = clock.nowIso()
            persist()
        } catch {
            syncErrorMessage = error.localizedDescription
            throw error
        }
    }

    public func loadSampleData() {
        let sample = StebeSample_defaultFlights.value
        flights = sample.flights
        alertChannels = sample.alertChannels
        alertProfile = sample.alertProfile == .unspecified ? .all : sample.alertProfile
        lastCalendarSyncIso = sample.lastCalendarSyncIso
        calendarAccount = sample.calendarAccount
        hasLoadError = false
        persist()
    }

    private func persist() {
        let snapshot = FlightyCatalog(
            flights: flights,
            alertChannels: alertChannels,
            alertProfile: alertProfile,
            lastCalendarSyncIso: lastCalendarSyncIso,
            calendarAccount: calendarAccount
        )
        do {
            try persistence.saveCatalog(catalog: snapshot)
            persistenceErrorMessage = nil
        } catch {
            persistenceErrorMessage = "Could not save changes: \(error.localizedDescription)"
        }
    }
}
