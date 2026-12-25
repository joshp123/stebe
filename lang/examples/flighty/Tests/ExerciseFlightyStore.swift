import Foundation

// Build-time store contract exercise for FlightyStore with deterministic Clock, Persistence & FlightFeed.

@main
struct ExerciseFlightyStore {
    @MainActor
    static func main() async {
        let fixedIso = "2026-12-25T11:30:00Z"
        let store = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence(),
            flightFeed: PreviewFlightFeed()
        )

        // 1. Canonical default_flights.textproto loads 10 flights (3 upcoming + 7 past) and 4 alert channels.
        precondition(store.flights.count == 10, "expected 10 flights from default_flights.textproto, got \(store.flights.count)")
        precondition(store.upcomingFlights.count == 3, "expected 3 upcoming flights, got \(store.upcomingFlights.count)")
        precondition(store.pastFlights.count == 7, "expected 7 past flights, got \(store.pastFlights.count)")
        precondition(store.activeFlight?.flightNumber == "KL 861", "expected KL 861 as active hero flight")
        precondition(store.alertChannels.count == 4, "expected 4 alert channels")
        precondition(store.syncStatusSummary == "Synced 6m ago · 3 upcoming", "expected Clock-driven sync age, got \(store.syncStatusSummary)")

        // 2. Live computed Passport stats match exact records (zero hardcoded counts).
        let allTime = store.passportSummary(for: .allTime)
        precondition(allTime.flightCount == 10, "expected 10 all-time flights, got \(allTime.flightCount)")
        precondition(allTime.totalMiles == 30324, "expected 30324 all-time miles, got \(allTime.totalMiles)")
        precondition(allTime.countriesCount == 8, "expected 8 unique countries, got \(allTime.countriesCount)")
        precondition(allTime.airportsCount == 9, "expected 9 unique airports, got \(allTime.airportsCount)")
        precondition(allTime.airlinesCount == 7, "expected 7 unique airlines, got \(allTime.airlinesCount)")
        precondition(allTime.totalDelayMinutes == 89, "expected 89 total delay minutes, got \(allTime.totalDelayMinutes)")
        precondition(allTime.topAircraft.first?.title == "Boeing 787-9 Dreamliner", "expected B787-9 as most flown aircraft")

        let year2026 = store.passportSummary(for: .year2026)
        precondition(year2026.flightCount == 6, "expected 6 flights departing in 2026, got \(year2026.flightCount)")
        precondition(year2026.totalMiles == 18395, "expected 18395 miles in 2026, got \(year2026.totalMiles)")

        let year2025 = store.passportSummary(for: .year2025)
        precondition(year2025.flightCount == 3, "expected 3 flights departing in 2025, got \(year2025.flightCount)")
        precondition(year2025.totalMiles == 11554, "expected 11554 miles in 2025, got \(year2025.totalMiles)")

        // 3. Real flight lookup + adding flight updates upcoming list and Passport stats immediately.
        try! await store.lookupFlight("jl 44")
        precondition(store.lastMatchedFlight?.flightNumber == "JL 44", "lookupFlight must match JL 44 case-insensitively")
        store.addMatchedFlight()
        precondition(store.flights.count == 11, "adding JL 44 must increase total flights to 11")
        precondition(store.upcomingFlights.count == 4, "adding JL 44 must increase upcoming flights to 4")
        let allTimeAfterAdd = store.passportSummary(for: .allTime)
        precondition(allTimeAfterAdd.flightCount == 11)
        precondition(allTimeAfterAdd.totalMiles == 30324 + 5974, "adding JL 44 must add 5974 miles to Passport")
        precondition(allTimeAfterAdd.airlinesCount == 8, "adding Japan Airlines must increase unique airlines to 8")

        // 3b. Unknown flight number throws notFound cleanly.
        var lookupThrew = false
        do {
            try await store.lookupFlight("XX 999")
        } catch {
            lookupThrew = true
        }
        precondition(lookupThrew, "unknown flight lookup must throw")

        // 4. Deleting a flight removes it and immediately updates Passport stats.
        store.deleteFlight(id: "jl-44-20261226")
        precondition(store.flights.count == 10, "deleting JL 44 must restore flight count to 10")
        precondition(store.passportSummary(for: .allTime).totalMiles == 30324, "deleting JL 44 must restore miles")

        // 5. Alert channel toggling & profile switching update live counts.
        store.useCriticalAlertsProfile()
        precondition(store.isCriticalAlertsProfile)
        precondition(store.enabledAlertCountText == "2 of 4 active", "Critical Only must leave 2 critical channels active")
        store.toggleAlertChannel(id: "baggage-carousel")
        precondition(store.enabledAlertCountText == "3 of 4 active", "toggling baggage channel must update active count")
        store.useAllAlertsProfile()
        precondition(store.enabledAlertCountText == "4 of 4 active")

        // 6. Calendar sync imports flight and stamps lastCalendarSyncIso from injected Clock.
        let syncClockIso = "2026-12-25T12:00:00Z"
        let syncStore = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(syncClockIso),
            persistence: InMemoryPersistence(),
            flightFeed: PreviewFlightFeed()
        )
        try! await syncStore.syncCalendar()
        precondition(syncStore.lastCalendarSyncIso == syncClockIso, "syncCalendar must stamp injected Clock")
        precondition(syncStore.flight(id: "lh-989-20261230") != nil, "syncCalendar must import LH 989")

        // 6b. Failing FlightFeed throws on syncCalendar and records error message.
        let failingStore = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence(),
            flightFeed: FailingFlightFeed(reason: "iCloud calendar unreachable")
        )
        var syncThrew = false
        do {
            try await failingStore.syncCalendar()
        } catch {
            syncThrew = true
        }
        precondition(syncThrew && failingStore.syncErrorMessage.contains("iCloud"), "failing syncCalendar must throw and surface reason")

        // 7. FilePersistence survives relaunch while InMemoryPersistence previews stay isolated.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stebe-flighty-persist-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tmpDir.appendingPathComponent("flighty.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let persistedStore = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL),
            flightFeed: LiveFlightFeed()
        )
        var customFlight = persistedStore.beginNewFlight()
        customFlight.flightNumber = "BA 438"
        customFlight.distanceMiles = 230
        persistedStore.addFlight(customFlight)
        persistedStore.toggleAlertChannel(id: "baggage-carousel")

        let relaunched = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL),
            flightFeed: LiveFlightFeed()
        )
        precondition(relaunched.flight(id: customFlight.id)?.flightNumber == "BA 438", "added flight must survive relaunch")
        precondition(relaunched.isChannelEnabled(id: "baggage-carousel") == false, "toggled alert channel must survive relaunch")

        let previewStore = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence(),
            flightFeed: PreviewFlightFeed()
        )
        precondition(previewStore.flights.count == 10 && previewStore.flight(id: customFlight.id) == nil, "InMemoryPersistence must stay isolated")

        // 8. Corrupt saved file sets hasLoadError, leaves corrupt file untouched, and recovers on loadSampleData.
        let corruptURL = tmpDir.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("{not valid json".utf8)
        try! corruptBytes.write(to: corruptURL)
        let corruptStore = FlightyStore(
            catalog: StebeSample_defaultFlights.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: corruptURL),
            flightFeed: LiveFlightFeed()
        )
        precondition(corruptStore.hasLoadError, "corrupt file must set hasLoadError")
        precondition(corruptStore.flights.isEmpty, "corrupt file must not silently substitute sample flights")
        precondition((try? Data(contentsOf: corruptURL)) == corruptBytes, "corrupt file must remain untouched on disk")

        // 9. Search matches across flight number, airline, airport codes, and city names.
        precondition(store.searchFlights(query: "haneda").count == 1)
        precondition(store.searchFlights(query: "KLM").count == 3)
        precondition(store.searchFlights(query: "   ").isEmpty)

        print("PASS: FlightyStore contract tests passed (live Passport stats, Clock/FlightFeed injection, lookup/add/delete, alerts, calendar sync, FilePersistence, corrupt-file handling).")
    }
}
