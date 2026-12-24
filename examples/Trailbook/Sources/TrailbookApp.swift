import SwiftUI

struct TrailbookRootView: View {
    var store: TrailbookStore

    var body: some View {
        @Bindable var store = store
        TabView {
            RoutesScreen(store: store)
                .tabItem {
                    Label("Routes", systemImage: "map.fill")
                }

            LogbookScreen(store: store)
                .tabItem {
                    Label("Logbook", systemImage: "mountain.2.fill")
                }

            GearChecklistScreen(store: store)
                .tabItem {
                    Label("Gear", systemImage: "backpack.fill")
                }
        }
        .sheet(item: $store.activeRouteSheet) { route in
            RouteDetailSheet(store: store, route: route)
        }
        .sheet(item: $store.activeGearSheet) { gear in
            GearItemSheet(store: store, item: gear)
        }
        .sheet(isPresented: $store.showingOfflineMapsSheet) {
            OfflineMapsSheet()
        }
    }
}

@main
struct TrailbookApp: App {
    @State private var store = TrailbookStore.alpineSeasonSample()

    var body: some Scene {
        WindowGroup {
            TrailbookRootView(store: store)
        }
    }
}
