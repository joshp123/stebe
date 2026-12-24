
import Foundation
import SwiftUI

/// Multi-region SwiftUI screen exercising every exporter path:
/// - CustomVisualCanvasRegion: vector Circle timer ring + trimmed LinearGradient arc + tabular digits
/// - Rounded card with continuous Apple corners and drop shadow
/// - StandardControlsRegion: real selectable SwiftUI Text + native Button
/// - Embedded JSON `stebeNodeMetadata` via `.accessibilityIdentifier(...)`
struct WorkoutTimerSelfTestScreen: View {
    private static func metadataJson(
        nodeId: String,
        component: String,
        visualOrigin: String,
        copyKey: String = "",
        textSourceKind: String = "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED",
        isInteractive: Bool = false,
        line: UInt32
    ) -> String {
        var dict: [String: Any] = [
            "node_id": nodeId,
            "swift_component_name": component,
            "visual_origin": visualOrigin,
            "text_source_kind": textSourceKind,
            "is_interactive": isInteractive,
            "source_location": [
                "relative_file_path": "swift/StebeLayerExporter/SelfTest/SelfTestScreenRegistry.swift",
                "start_line": line,
            ],
        ]
        if !copyKey.isEmpty {
            dict["copy_key"] = copyKey
        }
        let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Region 1: Custom visual canvas with vector Circle timer ring + LinearGradient arc
                    ZStack {
                        Circle()
                            .stroke(Color(uiColor: .systemGray5), lineWidth: 14)
                            .frame(width: 184, height: 184)

                        Circle()
                            .trim(from: 0, to: 0.72)
                            .stroke(
                                LinearGradient(
                                    colors: [Color(uiColor: .systemOrange), Color(uiColor: .systemRed)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .frame(width: 184, height: 184)

                        VStack(spacing: 4) {
                            Text("00:07")
                                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(Color(uiColor: .label))
                                .accessibilityIdentifier(
                                    Self.metadataJson(
                                        nodeId: "timer-countdown-readout",
                                        component: "WorkoutTimerRing",
                                        visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                                        textSourceKind: "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
                                        line: 58
                                    )
                                )

                            Text("Hang now")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                                .accessibilityIdentifier(
                                    Self.metadataJson(
                                        nodeId: "timer-phase-label",
                                        component: "WorkoutTimerRing",
                                        visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                                        copyKey: "WorkoutTimer.hangPhaseLabel",
                                        textSourceKind: "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY",
                                        line: 71
                                    )
                                )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(
                        Self.metadataJson(
                            nodeId: "workout-timer-ring-stage",
                            component: "WorkoutTimerRing",
                            visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                            line: 40
                        )
                    )

                    // Region 2: Rounded card with continuous corners, shadow, and real copy
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Max Hangs · 20 mm Edge")
                            .font(.headline)
                            .foregroundStyle(Color(uiColor: .label))
                            .accessibilityIdentifier(
                                Self.metadataJson(
                                    nodeId: "session-card-title",
                                    component: "SessionOverviewCard",
                                    visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                                    copyKey: "WorkoutTimer.sessionTitle",
                                    textSourceKind: "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY",
                                    line: 98
                                )
                            )

                        Text("Set 2 of 6 remaining")
                            .font(.body)
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .accessibilityIdentifier(
                                Self.metadataJson(
                                    nodeId: "session-card-subtitle",
                                    component: "SessionOverviewCard",
                                    visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                                    textSourceKind: "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
                                    line: 112
                                )
                            )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(
                        Self.metadataJson(
                            nodeId: "session-overview-card",
                            component: "SessionOverviewCard",
                            visualOrigin: "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT",
                            line: 96
                        )
                    )

                    // Region 3: Native primary action button
                    Button(action: {}) {
                        Text("Start hang")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(uiColor: .systemBlue))
                    .accessibilityIdentifier(
                        Self.metadataJson(
                            nodeId: "start-hang-primary-button",
                            component: "PrimaryActionButton",
                            visualOrigin: "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL",
                            copyKey: "WorkoutTimer.startHangButton",
                            textSourceKind: "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY",
                            isInteractive: true,
                            line: 141
                        )
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Hangboard")
        }
    }
}

@main
struct StebeLayerExporterSelfTestEntry {
    static func main() {
        StebeExporterLauncher.runHeadlessExport {
            [
                ScreenRenderJob(
                    screenSiteId: "training/workout-timer",
                    stateId: "hanging",
                    scenarioId: "activeClimber",
                    deviceProfile: .iphone17Pro,
                    appearance: .light,
                    dynamicTypePreset: .default,
                    viewBuilder: { AnyView(WorkoutTimerSelfTestScreen()) }
                ),
                ScreenRenderJob(
                    screenSiteId: "training/workout-timer",
                    stateId: "hanging",
                    scenarioId: "activeClimber",
                    deviceProfile: .iphone17Pro,
                    appearance: .dark,
                    dynamicTypePreset: .default,
                    viewBuilder: { AnyView(WorkoutTimerSelfTestScreen()) }
                ),
                ScreenRenderJob(
                    screenSiteId: "training/workout-timer",
                    stateId: "hanging",
                    scenarioId: "activeClimber",
                    deviceProfile: .iphone13Mini,
                    appearance: .light,
                    dynamicTypePreset: .accessibilityXxl,
                    viewBuilder: { AnyView(WorkoutTimerSelfTestScreen()) }
                ),
            ]
        }
    }
}
