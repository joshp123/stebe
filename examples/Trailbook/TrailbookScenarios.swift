import SwiftUI

struct TrailbookScenarios: StebeApplicationScenarios {
    var applicationIdentifier: String { "dev.stebe.trailbook" }
    var applicationDisplayName: String { "Trailbook" }
    var defaultScenarioIdentifier: String { "alpine-season" }

    var scenarios: [StebeScenario] {
        [
            StebeScenario(
                id: "alpine-season",
                title: "Alpine Season (3 Routes & Pack)",
                description: "Populated routes, summit logbook, elevation profiles, and alpine gear checklist.",
                exploreTransitions: true,
                maxExplorationDepth: 4,
                maxExploredStates: 24,
                makeSession: {
                    StebeScenarioSession(
                        rootView: { TrailbookRootView(store: .alpineSeasonSample()) }
                    )
                }
            ),
            StebeScenario(
                id: "first-launch",
                title: "First Launch (Empty)",
                description: "Fresh install with zero saved routes, zero logged ascents, and an empty pack.",
                exploreTransitions: true,
                maxExplorationDepth: 2,
                maxExploredStates: 6,
                makeSession: {
                    StebeScenarioSession(
                        rootView: { TrailbookRootView(store: .emptyFirstLaunchSample()) }
                    )
                }
            ),
        ]
    }
}
