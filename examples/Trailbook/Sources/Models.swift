import Foundation
import Observation
import SwiftUI

enum TrailDifficulty: String, CaseIterable, Identifiable {
    case moderate = "Moderate"
    case alpine = "Alpine"
    case ridge = "Exposed Ridge"

    var id: String { rawValue }

    var tintColor: Color {
        switch self {
        case .moderate: return .teal
        case .alpine: return .blue
        case .ridge: return .orange
        }
    }
}

struct GearItem: Identifiable, Hashable {
    let id: String
    let name: String
    let category: String
    let weightGrams: Int
    let pocketLocation: String
    let maintenanceNote: String
    var isPacked: Bool
}

struct WaypointStop: Identifiable, Hashable {
    let id: String
    let title: String
    let distanceKm: Double
    let elevationMeters: Int
}

struct AlpineRoute: Identifiable, Hashable {
    let id: String
    let title: String
    let valleyName: String
    let distanceKm: Double
    let elevationGainMeters: Int
    let estimatedHours: String
    let difficulty: TrailDifficulty
    let surfaceSummary: String
    let elevationProfileMeters: [Double]
    let waypoints: [WaypointStop]
    let requiredGearIDs: [String]
    var isSaved: Bool
}

struct LoggedAscent: Identifiable, Hashable {
    let id: String
    let routeID: String
    let completedDateText: String
    let elapsedDurationText: String
    let conditionNote: String
}

enum RouteFilterMode: String, CaseIterable, Identifiable {
    case all = "All Routes"
    case saved = "Saved"

    var id: String { rawValue }
}

enum RouteSheetTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case waypoints = "Waypoints"

    var id: String { rawValue }
}

@MainActor
@Observable
final class TrailbookStore {
    var routes: [AlpineRoute]
    var ascents: [LoggedAscent]
    var gearItems: [GearItem]

    var routeFilter: RouteFilterMode = .all
    var activeRouteSheet: AlpineRoute?
    var activeGearSheet: GearItem?
    var showingOfflineMapsSheet: Bool = false

    init(routes: [AlpineRoute], ascents: [LoggedAscent], gearItems: [GearItem]) {
        self.routes = routes
        self.ascents = ascents
        self.gearItems = gearItems
    }

    var filteredRoutes: [AlpineRoute] {
        switch routeFilter {
        case .all:
            return routes
        case .saved:
            return routes.filter(\.isSaved)
        }
    }

    var totalLoggedGainMeters: Int {
        ascents.compactMap { ascent in
            routes.first(where: { $0.id == ascent.routeID })?.elevationGainMeters
        }.reduce(0, +)
    }

    var packedWeightGrams: Int {
        gearItems.filter(\.isPacked).map(\.weightGrams).reduce(0, +)
    }

    var totalPackWeightGrams: Int {
        gearItems.map(\.weightGrams).reduce(0, +)
    }

    func route(for id: String) -> AlpineRoute? {
        routes.first(where: { $0.id == id })
    }

    func gearItem(for id: String) -> GearItem? {
        gearItems.first(where: { $0.id == id })
    }

    func toggleSaved(routeID: String) {
        guard let idx = routes.firstIndex(where: { $0.id == routeID }) else { return }
        routes[idx].isSaved.toggle()
    }

    func togglePacked(gearID: String) {
        guard let idx = gearItems.firstIndex(where: { $0.id == gearID }) else { return }
        gearItems[idx].isPacked.toggle()
        if activeGearSheet?.id == gearID {
            activeGearSheet = gearItems[idx]
        }
    }

    static func alpineSeasonSample() -> TrailbookStore {
        let gear: [GearItem] = [
            GearItem(
                id: "microspikes",
                name: "Chain Microspikes",
                category: "Traction",
                weightGrams: 332,
                pocketLocation: "Side mesh pocket",
                maintenanceNote: "Chains sharpened before early-morning neve crossings.",
                isPacked: true
            ),
            GearItem(
                id: "hardshell",
                name: "3L Alpine Shell",
                category: "Weather Protection",
                weightGrams: 385,
                pocketLocation: "Top lid",
                maintenanceNote: "DWR reproofed after autumn storm week.",
                isPacked: true
            ),
            GearItem(
                id: "headlamp",
                name: "USB-C Headlamp",
                category: "Navigation & Light",
                weightGrams: 92,
                pocketLocation: "Hipbelt zip",
                maintenanceNote: "Battery charged to 100% (lockout mode active).",
                isPacked: true
            ),
            GearItem(
                id: "water-filter",
                name: "Hollow-Fiber Filter",
                category: "Hydration",
                weightGrams: 68,
                pocketLocation: "Shoulder flask sleeve",
                maintenanceNote: "Backflushed; keep inside jacket pocket below freezing.",
                isPacked: false
            ),
        ]

        let routes: [AlpineRoute] = [
            AlpineRoute(
                id: "granite-col-traverse",
                title: "Granite Col Traverse",
                valleyName: "Upper Arolla Basin",
                distanceKm: 16.4,
                elevationGainMeters: 1280,
                estimatedHours: "5h 40m",
                difficulty: .ridge,
                surfaceSummary: "Firm moraine trail to col, granite slabs along the west crest.",
                elevationProfileMeters: [1820, 1960, 2190, 2450, 2780, 3040, 3100, 2890, 2540, 2180, 1940],
                waypoints: [
                    WaypointStop(id: "wp-1", title: "Larch Timberline Bridge", distanceKm: 3.2, elevationMeters: 2080),
                    WaypointStop(id: "wp-2", title: "Glacier Tarn Refuge", distanceKm: 7.8, elevationMeters: 2690),
                    WaypointStop(id: "wp-3", title: "Granite Col Saddle", distanceKm: 10.6, elevationMeters: 3100),
                ],
                requiredGearIDs: ["microspikes", "hardshell", "headlamp"],
                isSaved: true
            ),
            AlpineRoute(
                id: "tarn-circuit",
                title: "High Tarn Circuit",
                valleyName: "Val d'Anniviers",
                distanceKm: 11.8,
                elevationGainMeters: 740,
                estimatedHours: "3h 50m",
                difficulty: .alpine,
                surfaceSummary: "Open balcony singletrack linking three glacial lakes.",
                elevationProfileMeters: [1950, 2120, 2340, 2560, 2690, 2620, 2480, 2210, 1950],
                waypoints: [
                    WaypointStop(id: "wp-4", title: "East Balcony Overlook", distanceKm: 4.1, elevationMeters: 2380),
                    WaypointStop(id: "wp-5", title: "Upper Tarn Outlet", distanceKm: 6.9, elevationMeters: 2690),
                ],
                requiredGearIDs: ["hardshell", "water-filter"],
                isSaved: true
            ),
            AlpineRoute(
                id: "pine-bench-loop",
                title: "Larch Bench Loop",
                valleyName: "Ferpecle Meadow",
                distanceKm: 8.2,
                elevationGainMeters: 410,
                estimatedHours: "2h 25m",
                difficulty: .moderate,
                surfaceSummary: "Sheltered forest switchbacks ideal for high-wind days.",
                elevationProfileMeters: [1680, 1790, 1940, 2090, 2040, 1880, 1680],
                waypoints: [
                    WaypointStop(id: "wp-6", title: "Old Stone Shepherd Hut", distanceKm: 4.4, elevationMeters: 2090),
                ],
                requiredGearIDs: ["water-filter"],
                isSaved: false
            ),
        ]

        let ascents: [LoggedAscent] = [
            LoggedAscent(
                id: "log-1",
                routeID: "granite-col-traverse",
                completedDateText: "Sat 18 Oct",
                elapsedDurationText: "5h 22m",
                conditionNote: "Clear frost above 2,700m; microspikes used on north descent."
            ),
            LoggedAscent(
                id: "log-2",
                routeID: "tarn-circuit",
                completedDateText: "Tue 14 Oct",
                elapsedDurationText: "3h 38m",
                conditionNote: "Light ridge breeze, golden larches below the refuge."
            ),
        ]

        return TrailbookStore(routes: routes, ascents: ascents, gearItems: gear)
    }

    static func emptyFirstLaunchSample() -> TrailbookStore {
        TrailbookStore(routes: [], ascents: [], gearItems: [])
    }
}
