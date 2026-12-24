import SwiftUI

struct RoutesScreen: View {
    @Bindable var store: TrailbookStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.routes.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "mountain.2")
                                .font(.system(size: 36, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("No Alpine Routes Yet")
                                .font(.headline)
                            Text("Import a GPX track or sync a regional valley pack to plan your next ascent.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 56)
                        .padding(.horizontal, 24)
                    } else {
                        Picker("Route Filter", selection: $store.routeFilter) {
                            ForEach(RouteFilterMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        ForEach(store.filteredRoutes) { route in
                            Button {
                                store.activeRouteSheet = route
                            } label: {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(route.title)
                                                .font(.headline)
                                                .foregroundStyle(.primary)
                                            Text(route.valleyName)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        DifficultyBadge(difficulty: route.difficulty)
                                    }

                                    ElevationSparkline(
                                        samplesMeters: route.elevationProfileMeters,
                                        tint: route.difficulty.tintColor
                                    )

                                    HStack(spacing: 16) {
                                        Label(String(format: "%.1f km", route.distanceKm), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                        Label("+\(route.elevationGainMeters) m", systemImage: "arrow.up.right")
                                        Label(route.estimatedHours, systemImage: "clock")
                                        Spacer()
                                    }
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                }
                                .padding(15)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(route.title)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Routes")
        }
    }
}

struct LogbookScreen: View {
    @Bindable var store: TrailbookStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        MetricSummaryCard(
                            label: "Ascents",
                            value: "\(store.ascents.count)",
                            systemImage: "flag.checkered"
                        )
                        MetricSummaryCard(
                            label: "Vertical Gain",
                            value: "+\(store.totalLoggedGainMeters) m",
                            systemImage: "mountain.2.fill"
                        )
                    }

                    if store.ascents.isEmpty {
                        Text("Completed ascents appear here with conditions and split notes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 32)
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        Text("Recent Ascents")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)

                        ForEach(store.ascents) { ascent in
                            if let route = store.route(for: ascent.routeID) {
                                Button {
                                    store.activeRouteSheet = route
                                } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            Text(route.title)
                                                .font(.headline)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Text(ascent.completedDateText)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }

                                        Text(ascent.conditionNote)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.leading)

                                        HStack(spacing: 12) {
                                            DifficultyBadge(difficulty: route.difficulty)
                                            Text("\(ascent.elapsedDurationText) · +\(route.elevationGainMeters) m")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(15)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(route.title)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Logbook")
        }
    }
}

struct GearChecklistScreen: View {
    @Bindable var store: TrailbookStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        MetricSummaryCard(
                            label: "Packed Weight",
                            value: "\(store.packedWeightGrams) g",
                            systemImage: "backpack.fill"
                        )
                        MetricSummaryCard(
                            label: "Ready Items",
                            value: "\(store.gearItems.filter(\.isPacked).count)/\(store.gearItems.count)",
                            systemImage: "checkmark.seal.fill"
                        )
                    }

                    if store.gearItems.isEmpty {
                        Text("Add alpine traction, shell layers, and emergency kit to verify pack weight.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 32)
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        Text("Alpine Pack Checklist")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)

                        ForEach(store.gearItems) { item in
                            HStack(spacing: 10) {
                                Button {
                                    store.togglePacked(gearID: item.id)
                                } label: {
                                    Image(systemName: item.isPacked ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(item.isPacked ? Color.green : Color.secondary)
                                        .frame(width: 36, height: 36)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Toggle \(item.name)")

                                GearRequirementRow(item: item) {
                                    store.activeGearSheet = item
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Pack & Gear")
        }
    }
}

struct RouteDetailSheet: View {
    @Bindable var store: TrailbookStore
    let route: AlpineRoute
    @State private var selectedSection: RouteSheetTab = .overview

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        DifficultyBadge(difficulty: route.difficulty)
                        Text(route.valleyName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    ElevationSparkline(
                        samplesMeters: route.elevationProfileMeters,
                        tint: route.difficulty.tintColor
                    )

                    HStack(spacing: 10) {
                        MetricSummaryCard(
                            label: "Distance",
                            value: String(format: "%.1f km", route.distanceKm),
                            systemImage: "map"
                        )
                        MetricSummaryCard(
                            label: "Climb",
                            value: "+\(route.elevationGainMeters) m",
                            systemImage: "arrow.up.right"
                        )
                    }

                    Picker("Section", selection: $selectedSection) {
                        ForEach(RouteSheetTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    if selectedSection == .overview {
                        Text(route.surfaceSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Text("Required Kit")
                            .font(.subheadline.weight(.semibold))
                            .padding(.top, 4)

                        ForEach(route.requiredGearIDs, id: \.self) { gearID in
                            if let item = store.gearItem(for: gearID) {
                                GearRequirementRow(item: item) {
                                    store.activeRouteSheet = nil
                                    store.activeGearSheet = item
                                }
                            }
                        }
                    } else {
                        ForEach(route.waypoints) { wp in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(wp.title)
                                        .font(.subheadline.weight(.semibold))
                                    Text(String(format: "%.1f km from trailhead", wp.distanceKm))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(wp.elevationMeters) m")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                            }
                            .padding(12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(route.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        store.activeRouteSheet = nil
                    }
                }
            }
        }
    }
}

struct GearItemSheet: View {
    @Bindable var store: TrailbookStore
    let item: GearItem

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        MetricSummaryCard(
                            label: "Weight",
                            value: "\(item.weightGrams) g",
                            systemImage: "scalemass.fill"
                        )
                        MetricSummaryCard(
                            label: "Status",
                            value: item.isPacked ? "Packed" : "On Shelf",
                            systemImage: item.isPacked ? "checkmark.circle.fill" : "tray"
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pack Placement")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(item.pocketLocation)
                            .font(.body.weight(.medium))

                        Divider()

                        Text("Field Notes")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(item.maintenanceNote)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button {
                        store.togglePacked(gearID: item.id)
                    } label: {
                        Text(item.isPacked ? "Unpack Item" : "Mark Packed")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        store.activeGearSheet = nil
                    }
                }
            }
        }
    }
}

struct OfflineMapsSheet: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.largeTitle)
                Text("Offline Contour Tiles")
                    .font(.headline)
                Text("Download 1:25,000 swisstopo contour tiles for valley coverage without cellular signal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .navigationTitle("Offline Maps")
        }
    }
}
