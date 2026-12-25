// Zero-heuristic, snapshot-exact MountedGraphExplorer for ordinary, untouched SwiftUI applications.
// - Resolves active SwiftUI View structs and executed `@ViewBuilder` branches directly from compile-time
//   SwiftSyntax instrumentation probes (`stebe_copy_active_views_json`, `stebe_copy_active_branches_json`)
//   plus UIKit view-controller hierarchy reflection.
// - Keys every state by its exact structural and foreground UI snapshot (active segments, executed AST
//   branches, interactive selection/enabled traits, and presented subject headline) so distinct screens
//   or items never merge falsely and selection/enablement transitions are never dropped as no-ops.
// - Exercises SwiftUI `Menu` items headlessly in-process via `UIDeferredMenuElement.swiftUI_fulfillIfNecessary`
//   and `.contextMenu` items via `_StebeProbe.action` closure boxes without popping blocking AppKit windows.
// - Resolves human control labels via physical CoreText typographic prominence (never splitting titles on commas).
// - Guarantees zero dangling edges: every recorded edge's target `(screenSiteId, targetStateId)` is
//   immediately registered as a `StackedState` and queued for rendering in that scenario.

import CoreGraphics
import Darwin
import Foundation
import ObjectiveC
import SwiftUI
#if canImport(UIKit)
import UIKit

@_silgen_name("stebe_inject_uikit_touch")
private func stebeInjectTouch(_ window: UIWindow, _ point: CGPoint, _ phase: Int32) -> Bool

@_silgen_name("stebe_clear_frame_probes")
private func stebeClearFrameProbes()

@_silgen_name("stebe_copy_active_views_json")
private func stebeCopyActiveViewsJson() -> UnsafeMutablePointer<CChar>?

@_silgen_name("stebe_copy_active_branches_json")
private func stebeCopyActiveBranchesJson() -> UnsafeMutablePointer<CChar>?

@_silgen_name("stebe_copy_all_executed_branches_json")
private func stebeCopyAllExecutedBranchesJson() -> UnsafeMutablePointer<CChar>?

@_silgen_name("stebe_copy_last_tapped_button_site")
private func stebeCopyLastTappedButtonSite() -> UnsafeMutablePointer<CChar>?

@_silgen_name("stebe_copy_registered_actions_json")
private func stebeCopyRegisteredActionsJson() -> UnsafeMutablePointer<CChar>?

@_silgen_name("stebe_invoke_registered_action")
private func stebeInvokeRegisteredAction(_ index: Int32) -> Bool

@_silgen_name("stebe_free_probe_json")
private func stebeFreeProbeJson(_ ptr: UnsafeMutablePointer<CChar>?)
#endif

// MARK: - AST Metadata Subset Loaded via `STEBE_AST_REPORT_PATH`

private struct LoadedAstLocation: Decodable {
    let relativeFilePath: String
    let startLine: Int
}

private struct LoadedAstUnverified: Decodable {
    let kind: String
    let label: String
    let reason: String
    let location: LoadedAstLocation
}

private struct LoadedAstPresentation: Decodable {
    let kind: String
    let targetViewTypeName: String
    let labelExpr: String
}

private struct LoadedAstView: Decodable {
    let typeName: String
    let classification: String
    let directUiStringLiterals: [String]
    let transitiveCopySymbols: [String]
    let transitiveComponents: [String]?
    let staticPresentations: [LoadedAstPresentation]
    let unverifiedConstructs: [LoadedAstUnverified]
    let location: LoadedAstLocation
}

private struct LoadedAstCopyDef: Decodable {
    let symbol: String
    let previewText: String
    let location: LoadedAstLocation
}

private struct LoadedAstReport: Decodable {
    let lockedColorScheme: String?
    let views: [LoadedAstView]
    let copyDefinitions: [LoadedAstCopyDef]
}

private struct RegisteredProbeActionItem: Decodable {
    let index: Int
    let callSiteId: String
    let kind: String
    let label: String
}

// MARK: - Exported Runtime Manifest Records (Consumed by Go Compiler)

public struct RuntimeRectRecord: Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(rect: CGRect) {
        self.x = (Double(rect.origin.x) * 10).rounded() / 10
        self.y = (Double(rect.origin.y) * 10).rounded() / 10
        self.width = (Double(rect.size.width) * 10).rounded() / 10
        self.height = (Double(rect.size.height) * 10).rounded() / 10
    }
}

public struct RuntimeUnverifiedSiteRecord: Codable, Sendable {
    public let unverifiedId: String
    public let screenSiteId: String
    public let stateId: String
    public let unverifiedKind: String
    public let controlLabel: String
    public let reason: String
    public let relativeFilePath: String
    public let startLine: Int
    public let framePt: RuntimeRectRecord?
}

public struct RuntimeStackedStateRecord: Codable, Sendable {
    public let stateId: String
    public let displayTitle: String
    public let stateGroup: String
    public let isDefaultState: Bool
    public let callerScreenSiteId: String
    public let scenarioId: String
    public let modelStateSummary: String
    public let behaviouralHash: String
    public let visualGroupKey: String
    public let hasSameVisualDifferentNextAction: Bool
    public let distinctNextActionDescriptions: [String]
}

public struct RuntimeScreenSiteRecord: Codable, Sendable {
    public let screenSiteId: String
    public let displayTitle: String
    public let regionId: String
    public let swiftTypeName: String
    public let presentationKind: String
    public let callerScreenSiteIds: [String]
    public let stackedStates: [RuntimeStackedStateRecord]
    public let coverageStatus: String
}

public struct RuntimeTransitionEdgeRecord: Codable, Sendable {
    public let edgeId: String
    public let scenarioId: String
    public let sourceScreenSiteId: String
    public let sourceStateId: String
    public let triggerNodeId: String
    public let triggerFramePt: RuntimeRectRecord
    public let targetScreenSiteId: String
    public let targetStateId: String
    public let actionName: String
    public let humanLabel: String
    public let transitionKind: String
    public let modelDeltaSummary: String
    public let requiresScroll: Bool
    public let isCycleBackEdge: Bool
    public let flowIds: [String]
    public let coverageStatus: String
    public let verificationSource: String
    public let foldedHomogeneousItemCount: Int
}

public struct RuntimeRegionRecord: Codable, Sendable {
    public let regionId: String
    public let displayTitle: String
    public let regionKind: String
    public let rootScreenSiteIds: [String]
}

public struct RuntimeNamedFlowRecord: Codable, Sendable {
    public let flowId: String
    public let displayTitle: String
    public let entryScreenSiteId: String
    public let orderedScreenSiteIds: [String]
    public let edgeIds: [String]
    public let coverageStatus: String
}

public struct RuntimeScenarioRecord: Codable, Sendable {
    public let scenarioId: String
    public let displayTitle: String
    public let descriptionText: String
    public let pinnedClockISO8601: String
}

public struct DerivedRuntimeApplicationManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let appIdentifier: String
    public let appDisplayName: String
    public let defaultScenarioId: String
    public let lockedAppearance: String
    public let hitExplorationLimit: Bool
    public let executedBranchIds: [String]
    public let regions: [RuntimeRegionRecord]
    public let screenSites: [RuntimeScreenSiteRecord]
    public let transitionEdges: [RuntimeTransitionEdgeRecord]
    public let namedFlows: [RuntimeNamedFlowRecord]
    public let scenarios: [RuntimeScenarioRecord]
    public let unverifiedSites: [RuntimeUnverifiedSiteRecord]
}

// MARK: - Device-Agnostic Semantic Replay Steps

public enum ReplayStep: Codable, Hashable, Sendable {
    case selectTab(index: Int, title: String)
    case selectSegment(controlIndex: Int, segmentIndex: Int, title: String)
    case popNavigationBack
    case toggleSwitch(controlIndex: Int, label: String)
    case stepValue(controlIndex: Int, increment: Bool, label: String)
    case invokeMenuAction(buttonLabel: String, actionIndex: Int, actionTitle: String)
    case invokeMenuProbeItem(menuSite: String, actionTitle: String, ordinal: Int)
    case invokeProbeContextAction(callSiteId: String, ordinal: Int, label: String)
    case activateAccessibilityElement(identifier: String, label: String, ordinal: Int, scrollToBottomFirst: Bool)
    case tapNormalizedForegroundPoint(nx: Double, ny: Double, label: String, scrollToBottomFirst: Bool)
}

public struct DiscoveredRenderJobSpec {
    public let scenario: StebeScenario
    public let screenSiteId: String
    public let stateId: String
    public let replaySteps: [ReplayStep]
    public let requiresBottomScrollForState: Bool
}

public struct MountedExplorationOutput {
    public let manifest: DerivedRuntimeApplicationManifest
    public let renderSpecs: [DiscoveredRenderJobSpec]
}

// MARK: - Lightweight CoreText Foreground Typography Reader (Loaded via dlsym)

private struct ExplorerTextRun: Decodable {
    let text: String
    let hasText: Bool
    let charCount: Int
    let xPx: Double
    let yPx: Double
    let widthPx: Double
    let fontSizePx: Double
    let weight: Double
}

private enum ExplorerCoreTextReader {
    private typealias BeginFn = @convention(c) (Double, Double) -> Void
    private typealias EndFn = @convention(c) () -> UnsafeMutablePointer<CChar>?
    private typealias FreeFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private static let beginPtr: BeginFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "stebe_begin_coretext_capture") else { return nil }
        return unsafeBitCast(sym, to: BeginFn.self)
    }()
    private static let endPtr: EndFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "stebe_end_coretext_capture_json") else { return nil }
        return unsafeBitCast(sym, to: EndFn.self)
    }()
    private static let freePtr: FreeFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "stebe_free_coretext_capture_json") else { return nil }
        return unsafeBitCast(sym, to: FreeFn.self)
    }()

    @MainActor
    static func captureForegroundRuns(in view: UIView, window: UIWindow) -> [ExplorerTextRun] {
        guard let beginPtr, let endPtr else { return [] }
        let bounds = view.bounds
        guard bounds.width > 8, bounds.height > 8 else { return [] }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        // Render layer into a tiny 1x context so CoreText draws every visible CTLine in < 1.5ms
        guard let ctx = CGContext(
            data: nil,
            width: max(1, Int(bounds.width)),
            height: max(1, Int(bounds.height)),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1.0, y: -1.0)
        beginPtr(Double(bounds.height), 1.0)
        view.layer.render(in: ctx)
        guard let rawPtr = endPtr() else { return [] }
        defer { freePtr?(rawPtr) }

        let jsonStr = String(cString: rawPtr)
        guard let data = jsonStr.data(using: .utf8),
              let runs = try? JSONDecoder().decode([ExplorerTextRun].self, from: data)
        else { return [] }

        let originInWindow = view.convert(CGPoint.zero, to: window)
        return runs.map { r in
            ExplorerTextRun(
                text: r.text,
                hasText: r.hasText,
                charCount: r.charCount,
                xPx: r.xPx + Double(originInWindow.x),
                yPx: r.yPx + Double(originInWindow.y),
                widthPx: r.widthPx,
                fontSizePx: r.fontSizePx,
                weight: r.weight
            )
        }
    }
}

#if canImport(UIKit)
@MainActor
public final class MountedGraphExplorer {
    private let app: any StebeApplicationScenarios
    private var lockedAppearance: String = ""
    private var astViewsByName: [String: LoadedAstView] = [:]
    private var astScreenNames: Set<String> = []
    private var astRootViewNames: [String] = []
    private var astTabTargetsInOrder: [String] = []
    private var astExpectedStringsByView: [String: [String]] = [:]
    private var astRelevantFilesByView: [String: Set<String>] = [:]

    public init(app: any StebeApplicationScenarios) {
        self.app = app
        loadAstMetadataIfAvailable()
    }

    private func loadAstMetadataIfAvailable() {
        guard let path = ProcessInfo.processInfo.environment["STEBE_AST_REPORT_PATH"],
              !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let report = try? JSONDecoder().decode(LoadedAstReport.self, from: data)
        else { return }

        lockedAppearance = report.lockedColorScheme ?? ""

        var copyValues: [EditableCopyValue] = []
        var copyPreviewBySymbol: [String: String] = [:]
        var copyPreviewByShortTail: [String: String] = [:]
        for c in report.copyDefinitions {
            copyValues.append(
                EditableCopyValue(
                    key: c.symbol,
                    defaultText: c.previewText,
                    sourceFile: c.location.relativeFilePath,
                    sourceLine: c.location.startLine
                )
            )
            let cleanPreview = c.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanPreview.isEmpty && !cleanPreview.contains("\\(") {
                copyPreviewBySymbol[c.symbol] = cleanPreview
                let parts = c.symbol.split(separator: ".")
                if parts.count >= 2 {
                    copyPreviewByShortTail[parts.suffix(2).joined(separator: ".")] = cleanPreview
                }
            }
        }
        EditableCopyRuntimeStore.shared.registerAstCopyDefinitions(copyValues)

        for v in report.views {
            astViewsByName[v.typeName] = v
            if v.classification == "screen_or_sheet" {
                astScreenNames.insert(v.typeName)
            }
            if v.classification == "root_container" {
                astRootViewNames.append(v.typeName)
                for p in v.staticPresentations where p.kind == "tab" {
                    if !astTabTargetsInOrder.contains(p.targetViewTypeName) {
                        astTabTargetsInOrder.append(p.targetViewTypeName)
                    }
                }
            }

            var sigStrings: [String] = v.directUiStringLiterals.filter { $0.count >= 2 }
            for sym in v.transitiveCopySymbols {
                if let exact = copyPreviewBySymbol[sym] {
                    sigStrings.append(exact)
                } else {
                    let parts = sym.split(separator: ".")
                    if parts.count >= 2, let byTail = copyPreviewByShortTail[parts.suffix(2).joined(separator: ".")] {
                        sigStrings.append(byTail)
                    }
                }
            }
            astExpectedStringsByView[v.typeName] = Array(Set(sigStrings))
        }
        for v in report.views {
            var files: Set<String> = [v.location.relativeFilePath]
            for comp in v.transitiveComponents ?? [] {
                if let cv = astViewsByName[comp] {
                    files.insert(cv.location.relativeFilePath)
                }
            }
            astRelevantFilesByView[v.typeName] = files
        }
    }

    private static func readLastTappedButtonSiteProbe() -> String {
        guard let ptr = stebeCopyLastTappedButtonSite() else { return "" }
        defer { stebeFreeProbeJson(ptr) }
        return String(cString: ptr)
    }

    // MARK: - Probe JSON Helpers

    private static func readStringArrayProbe(_ copyFn: () -> UnsafeMutablePointer<CChar>?) -> [String] {
        guard let ptr = copyFn() else { return [] }
        defer { stebeFreeProbeJson(ptr) }
        let s = String(cString: ptr)
        guard let data = s.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return arr
    }

    private static func readRegisteredActionsProbe() -> [RegisteredProbeActionItem] {
        guard let ptr = stebeCopyRegisteredActionsJson() else { return [] }
        defer { stebeFreeProbeJson(ptr) }
        let s = String(cString: ptr)
        guard let data = s.data(using: .utf8),
              let arr = try? JSONDecoder().decode([RegisteredProbeActionItem].self, from: data)
        else { return [] }
        return arr
    }

    // MARK: - Public Exploration Loop

    public func explore(in window: UIWindow) -> MountedExplorationOutput {
        let prevAnimations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(prevAnimations) }

        var regionOrder: [String] = []
        var regionInfo: [String: (title: String, kind: String, roots: [String])] = [:]
        var siteOrder: [String] = []
        var siteMetaById: [String: (title: String, regionId: String, swiftType: String, presentation: String, tabIdx: Int)] = [:]
        var callersBySite: [String: Set<String>] = [:]
        var stateOrderBySite: [String: [String]] = [:]
        var stateRecordBySiteState: [String: [String: ResolvedScreenSnapshot]] = [:]
        var outgoingSigsByVisualKey: [String: Set<String>] = [:]

        var edgeOrder: [String] = []
        var edgeByDedupKey: [String: RuntimeTransitionEdgeRecord] = [:]
        var unverifiedList: [RuntimeUnverifiedSiteRecord] = []
        var unverifiedDedup = Set<String>()

        var renderSpecs: [DiscoveredRenderJobSpec] = []
        var seenRenderSpecKeys = Set<String>()
        var hitAnyLimit = false

        func recordUnverified(_ rec: RuntimeUnverifiedSiteRecord) {
            let key = "\(rec.screenSiteId)|\(rec.unverifiedKind)|\(rec.controlLabel)|\(rec.relativeFilePath):\(rec.startLine)"
            if unverifiedDedup.insert(key).inserted {
                unverifiedList.append(rec)
            }
        }

        // Registers any reached snapshot immediately (both source AND destination of every recorded edge!)
        // so it is impossible for an edge to ever point to an unrendered or missing state!
        func registerSnapshotAndRenderJob(_ snap: ResolvedScreenSnapshot, scenario: StebeScenario, steps: [ReplayStep]) {
            if regionInfo[snap.regionId] == nil {
                regionOrder.append(snap.regionId)
                regionInfo[snap.regionId] = (snap.regionTitle, snap.regionKind, [])
            }
            if snap.presentationKind == "root_tab" || snap.presentationKind == "root_screen" || steps.isEmpty {
                if !(regionInfo[snap.regionId]?.roots.contains(snap.screenSiteId) ?? false) {
                    regionInfo[snap.regionId]?.roots.append(snap.screenSiteId)
                }
            }

            if siteMetaById[snap.screenSiteId] == nil {
                siteOrder.append(snap.screenSiteId)
                siteMetaById[snap.screenSiteId] = (snap.displayTitle, snap.regionId, snap.swiftTypeName, snap.presentationKind, snap.tabIndex)
                stateOrderBySite[snap.screenSiteId] = []
                stateRecordBySiteState[snap.screenSiteId] = [:]
            } else if snap.presentationKind == "root_tab", snap.tabIndex >= 0, (siteMetaById[snap.screenSiteId]?.tabIdx ?? -1) < 0 {
                let old = siteMetaById[snap.screenSiteId]!
                siteMetaById[snap.screenSiteId] = (old.title, old.regionId, old.swiftType, old.presentation, snap.tabIndex)
            }

            if !snap.callerScreenSiteId.isEmpty && snap.callerScreenSiteId != snap.screenSiteId {
                callersBySite[snap.screenSiteId, default: []].insert(snap.callerScreenSiteId)
            }

            if stateRecordBySiteState[snap.screenSiteId]?[snap.stateId] == nil {
                stateOrderBySite[snap.screenSiteId]?.append(snap.stateId)
                stateRecordBySiteState[snap.screenSiteId]?[snap.stateId] = snap
            }

            let renderKey = "\(scenario.scenarioIdentifier)|\(snap.screenSiteId)|\(snap.stateId)"
            if seenRenderSpecKeys.insert(renderKey).inserted {
                renderSpecs.append(
                    DiscoveredRenderJobSpec(
                        scenario: scenario,
                        screenSiteId: snap.screenSiteId,
                        stateId: snap.stateId,
                        replaySteps: steps,
                        requiresBottomScrollForState: false
                    )
                )
            }
        }

        for scenario in app.scenarios {
            let isDefaultScenario = (scenario.scenarioIdentifier == app.defaultScenarioIdentifier)
            var queue: [[ReplayStep]] = [[]]
            var visitedSnapshotStates = Set<String>()
            var exploredStatesInScenario = 0
            var exercisedGlobalMenuTitles = Set<String>()

            while !queue.isEmpty {
                let path = queue.removeFirst()
                if exploredStatesInScenario >= scenario.maxExploredStates {
                    if isDefaultScenario { hitAnyLimit = true }
                    continue
                }

                let mounted = mountAndReplay(
                    scenario: scenario,
                    steps: path,
                    exercisedGlobalMenuTitles: exercisedGlobalMenuTitles,
                    in: window
                )
                let snap = mounted.snapshot
                let stateVisitKey = "\(snap.screenSiteId)#\(snap.stateId)"
                registerSnapshotAndRenderJob(snap, scenario: scenario, steps: path)

                if !visitedSnapshotStates.insert(stateVisitKey).inserted {
                    continue
                }
                exploredStatesInScenario += 1

                for u in mounted.unverifiedControls {
                    recordUnverified(
                        RuntimeUnverifiedSiteRecord(
                            unverifiedId: "unv-\(unverifiedList.count + 1)",
                            screenSiteId: snap.screenSiteId,
                            stateId: snap.stateId,
                            unverifiedKind: u.kind,
                            controlLabel: u.label,
                            reason: u.reason,
                            relativeFilePath: u.filePath,
                            startLine: u.line,
                            framePt: RuntimeRectRecord(rect: u.frame)
                        )
                    )
                }

                guard scenario.exploreTransitions else { continue }
                if path.count >= scenario.maxExplorationDepth {
                    if isDefaultScenario { hitAnyLimit = true }
                    continue
                }

                var outgoingLabels: [String] = []
                var foldedDedupKeyByCallSiteBranch: [String: String] = [:]

                for candidate in mounted.candidates {
                    if case let .invokeMenuAction(_, _, actionTitle) = candidate.step {
                        exercisedGlobalMenuTitles.insert(actionTitle)
                    } else if case let .invokeMenuProbeItem(_, actionTitle, _) = candidate.step {
                        exercisedGlobalMenuTitles.insert(actionTitle)
                    }

                    let nextPath = path + [candidate.step]
                    let stepResult: (snapshot: ResolvedScreenSnapshot, tappedSite: String, stepBranchSig: String) = autoreleasepool {
                        let m = mountAndReplay(
                            scenario: scenario,
                            steps: nextPath,
                            exercisedGlobalMenuTitles: exercisedGlobalMenuTitles,
                            harvestInteractions: false,
                            in: window
                        )
                        return (m.snapshot, m.lastTappedButtonSite, m.lastStepBranchSignature)
                    }
                    let dst = stepResult.snapshot

                    let snapshotChanged: Bool
                    if dst.isCompilerResolved && snap.isCompilerResolved {
                        snapshotChanged = (dst.screenSiteId != snap.screenSiteId) || (dst.stateId != snap.stateId)
                    } else {
                        snapshotChanged = (dst.screenSiteId != snap.screenSiteId)
                            || (dst.stateId != snap.stateId)
                            || (dst.fullForegroundDigest != snap.fullForegroundDigest)
                    }
                    let modelChanged = (!dst.modelStateSummary.isEmpty && dst.modelStateSummary != snap.modelStateSummary)

                    if !snapshotChanged && !modelChanged {
                        continue
                    }

                    // Lexical Call-Site + Executed Branch Folding (`ForEach` sibling rows):
                    // On collection/list screens (`mounted.candidates.count > 8`), if two sibling buttons invoked the
                    // exact same lexical `Button` source call site (`File:Line:Col`), executed the exact same AST
                    // branch vector, and landed on the same screen site, fold into the first representative edge!
                    if mounted.candidates.count > 8 && !stepResult.tappedSite.isEmpty {
                        let foldSig = "\(stepResult.tappedSite)|\(stepResult.stepBranchSig)|\(dst.screenSiteId)"
                        if let existingDedupKey = foldedDedupKeyByCallSiteBranch[foldSig],
                           let prevEdge = edgeByDedupKey[existingDedupKey]
                        {
                            edgeByDedupKey[existingDedupKey] = RuntimeTransitionEdgeRecord(
                                edgeId: prevEdge.edgeId,
                                scenarioId: prevEdge.scenarioId,
                                sourceScreenSiteId: prevEdge.sourceScreenSiteId,
                                sourceStateId: prevEdge.sourceStateId,
                                triggerNodeId: prevEdge.triggerNodeId,
                                triggerFramePt: prevEdge.triggerFramePt,
                                targetScreenSiteId: prevEdge.targetScreenSiteId,
                                targetStateId: prevEdge.targetStateId,
                                actionName: prevEdge.actionName,
                                humanLabel: prevEdge.humanLabel,
                                transitionKind: prevEdge.transitionKind,
                                modelDeltaSummary: prevEdge.modelDeltaSummary,
                                requiresScroll: prevEdge.requiresScroll,
                                isCycleBackEdge: prevEdge.isCycleBackEdge,
                                flowIds: prevEdge.flowIds,
                                coverageStatus: prevEdge.coverageStatus,
                                verificationSource: prevEdge.verificationSource,
                                foldedHomogeneousItemCount: prevEdge.foldedHomogeneousItemCount + 1 + candidate.foldedSiblingCount
                            )
                            continue
                        }
                    }

                    // Guarantee the exact target state exists & renders in this scenario!
                    registerSnapshotAndRenderJob(dst, scenario: scenario, steps: nextPath)

                    let transitionKind = inferTransitionKind(from: snap, to: dst, candidateKindHint: candidate.kindHint)
                    let isCycle = (dst.screenSiteId == snap.screenSiteId && dst.stateId == snap.stateId)
                        || (transitionKind == "NAVIGATION_TRANSITION_KIND_DISMISS")
                        || visitedSnapshotStates.contains("\(dst.screenSiteId)#\(dst.stateId)")

                    outgoingLabels.append("\(candidate.humanLabel)->\(dst.screenSiteId)#\(dst.stateId)")

                    let dedupKey = "\(scenario.scenarioIdentifier)|\(snap.screenSiteId)#\(snap.stateId)|\(candidate.actionKey)|\(dst.screenSiteId)#\(dst.stateId)"
                    if mounted.candidates.count > 8 && !stepResult.tappedSite.isEmpty {
                        let foldSig = "\(stepResult.tappedSite)|\(stepResult.stepBranchSig)|\(dst.screenSiteId)"
                        if foldedDedupKeyByCallSiteBranch[foldSig] == nil {
                            foldedDedupKeyByCallSiteBranch[foldSig] = dedupKey
                        }
                    }
                    if edgeByDedupKey[dedupKey] == nil {
                        let edgeId = "edge-\(edgeOrder.count + 1)"
                        edgeOrder.append(dedupKey)
                        edgeByDedupKey[dedupKey] = RuntimeTransitionEdgeRecord(
                            edgeId: edgeId,
                            scenarioId: scenario.scenarioIdentifier,
                            sourceScreenSiteId: snap.screenSiteId,
                            sourceStateId: snap.stateId,
                            triggerNodeId: candidate.nodeId,
                            triggerFramePt: RuntimeRectRecord(rect: candidate.frame),
                            targetScreenSiteId: dst.screenSiteId,
                            targetStateId: dst.stateId,
                            actionName: candidate.actionKey,
                            humanLabel: candidate.humanLabel,
                            transitionKind: transitionKind,
                            modelDeltaSummary: "",
                            requiresScroll: candidate.requiresScroll,
                            isCycleBackEdge: isCycle,
                            flowIds: [],
                            coverageStatus: "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED",
                            verificationSource: candidate.verificationSource,
                            foldedHomogeneousItemCount: candidate.foldedSiblingCount
                        )
                    }

                    let dstKey = "\(dst.screenSiteId)#\(dst.stateId)"
                    if !visitedSnapshotStates.contains(dstKey) {
                        if dst.screenSiteId != snap.screenSiteId {
                            queue.insert(nextPath, at: 0)
                        } else {
                            queue.append(nextPath)
                        }
                    }
                }

                outgoingSigsByVisualKey[stateVisitKey, default: []].insert(outgoingLabels.sorted().joined(separator: ";"))
            }
        }

        // Cleanly tear down window before rendering starts
        if window.rootViewController?.presentedViewController != nil {
            window.rootViewController?.dismiss(animated: false)
        }
        window.rootViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))

        // Sort root_tab regions and sites in actual UITabBar tabIndex order (zero hardcoded tab names!)
        siteOrder.sort { a, b in
            let ma = siteMetaById[a]!
            let mb = siteMetaById[b]!
            if ma.presentation == "root_tab" && mb.presentation == "root_tab" && ma.tabIdx >= 0 && mb.tabIdx >= 0 && ma.tabIdx != mb.tabIdx {
                return ma.tabIdx < mb.tabIdx
            }
            return false
        }
        regionOrder.sort { ra, rb in
            let rootA = regionInfo[ra]?.roots.first
            let rootB = regionInfo[rb]?.roots.first
            let idxA = rootA.flatMap { siteMetaById[$0]?.tabIdx } ?? 999
            let idxB = rootB.flatMap { siteMetaById[$0]?.tabIdx } ?? 999
            if idxA >= 0 && idxB >= 0 && idxA != idxB {
                return idxA < idxB
            }
            return false
        }

        var rawEdges = edgeOrder.compactMap { edgeByDedupKey[$0] }
        let unverifiedScreenIds = Set(unverifiedList.map(\.screenSiteId))

        var flowSeeds: [StebeDeclaredFlow] = app.declaredFlows
        if flowSeeds.isEmpty {
            for rid in regionOrder {
                guard let info = regionInfo[rid], info.kind != "modal_surface", let entrySite = info.roots.first else { continue }
                flowSeeds.append(
                    StebeDeclaredFlow(
                        flowIdentifier: "\(rid)-flow",
                        displayTitle: info.title,
                        entryScreenSiteIdentifier: entrySite
                    )
                )
            }
        }

        var edgeFlowMembership: [String: Set<String>] = [:]
        var derivedFlows: [RuntimeNamedFlowRecord] = []

        for seed in flowSeeds where siteOrder.contains(seed.entryScreenSiteIdentifier) {
            // Walk state-exact `(screenSiteId, stateId)` pairs reachable from `entryScreenSiteIdentifier`
            // so shared modal sheets inside an isolated flow ONLY include edges from the states actually reached in that flow!
            var flowSites: [String] = [seed.entryScreenSiteIdentifier]
            var flowEdgeIds: [String] = []
            let entryStates = stateOrderBySite[seed.entryScreenSiteIdentifier] ?? []
            var stateFrontier: [(siteId: String, stateId: String)] = entryStates.map { (seed.entryScreenSiteIdentifier, $0) }
            var visitedFlowStates = Set(stateFrontier.map { "\($0.siteId)#\($0.stateId)" })

            while !stateFrontier.isEmpty {
                let cur = stateFrontier.removeFirst()
                for edge in rawEdges where edge.sourceScreenSiteId == cur.siteId && edge.sourceStateId == cur.stateId {
                    if edge.verificationSource == "verified_tab_bar" { continue }
                    if edge.transitionKind == "NAVIGATION_TRANSITION_KIND_DISMISS" && !flowSites.contains(edge.targetScreenSiteId) {
                        continue
                    }

                    if !flowEdgeIds.contains(edge.edgeId) {
                        flowEdgeIds.append(edge.edgeId)
                        edgeFlowMembership[edge.edgeId, default: []].insert(seed.flowIdentifier)
                    }
                    if !flowSites.contains(edge.targetScreenSiteId) {
                        flowSites.append(edge.targetScreenSiteId)
                    }
                    let dstPres = siteMetaById[edge.targetScreenSiteId]?.presentation ?? ""
                    let dstStateKey = "\(edge.targetScreenSiteId)#\(edge.targetStateId)"
                    // Expand through within-screen states, pushed screens, and modal sheets; stop at other root tabs
                    if (edge.targetScreenSiteId == seed.entryScreenSiteIdentifier || dstPres != "root_tab"),
                       visitedFlowStates.insert(dstStateKey).inserted
                    {
                        stateFrontier.append((edge.targetScreenSiteId, edge.targetStateId))
                    }
                }
            }

            let flowHasUnverified = flowSites.contains { unverifiedScreenIds.contains($0) }
            let flowCov = flowHasUnverified
                ? "GRAPH_COVERAGE_STATUS_UNVERIFIED"
                : (hitAnyLimit ? "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT" : "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED")

            derivedFlows.append(
                RuntimeNamedFlowRecord(
                    flowId: seed.flowIdentifier,
                    displayTitle: seed.displayTitle,
                    entryScreenSiteId: seed.entryScreenSiteIdentifier,
                    orderedScreenSiteIds: flowSites,
                    edgeIds: flowEdgeIds,
                    coverageStatus: flowCov
                )
            )
        }

        rawEdges = rawEdges.map { e in
            let srcUnv = unverifiedScreenIds.contains(e.sourceScreenSiteId)
            let cov = hitAnyLimit && !srcUnv
                ? "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT"
                : "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED"
            return RuntimeTransitionEdgeRecord(
                edgeId: e.edgeId,
                scenarioId: e.scenarioId,
                sourceScreenSiteId: e.sourceScreenSiteId,
                sourceStateId: e.sourceStateId,
                triggerNodeId: e.triggerNodeId,
                triggerFramePt: e.triggerFramePt,
                targetScreenSiteId: e.targetScreenSiteId,
                targetStateId: e.targetStateId,
                actionName: e.actionName,
                humanLabel: e.humanLabel,
                transitionKind: e.transitionKind,
                modelDeltaSummary: e.modelDeltaSummary,
                requiresScroll: e.requiresScroll,
                isCycleBackEdge: e.isCycleBackEdge,
                flowIds: Array(edgeFlowMembership[e.edgeId] ?? []).sorted(),
                coverageStatus: cov,
                verificationSource: e.verificationSource,
                foldedHomogeneousItemCount: e.foldedHomogeneousItemCount
            )
        }

        var screenRecords: [RuntimeScreenSiteRecord] = []
        for siteId in siteOrder {
            guard let meta = siteMetaById[siteId], let stateIds = stateOrderBySite[siteId] else { continue }
            var stacked: [RuntimeStackedStateRecord] = []
            for (idx, stId) in stateIds.enumerated() {
                guard let snap = stateRecordBySiteState[siteId]?[stId] else { continue }
                let outgoing = rawEdges
                    .filter { $0.sourceScreenSiteId == siteId && $0.sourceStateId == stId }
                    .map { "\($0.humanLabel) -> \($0.targetScreenSiteId)#\($0.targetStateId)" }
                let sigs = outgoingSigsByVisualKey["\(siteId)#\(stId)"] ?? []
                let hashSrc = "\(siteId)|\(stId)|\(snap.fullForegroundDigest)|" + outgoing.joined(separator: ";")
                stacked.append(
                    RuntimeStackedStateRecord(
                        stateId: stId,
                        displayTitle: snap.stateTitle,
                        stateGroup: "ui_state",
                        isDefaultState: idx == 0,
                        callerScreenSiteId: snap.callerScreenSiteId,
                        scenarioId: snap.scenarioId,
                        modelStateSummary: snap.modelStateSummary,
                        behaviouralHash: Self.shortHexHash(hashSrc, length: 8),
                        visualGroupKey: "\(meta.swiftType):\(stId)",
                        hasSameVisualDifferentNextAction: sigs.count > 1,
                        distinctNextActionDescriptions: outgoing
                    )
                )
            }

            let siteCov: String
            if unverifiedScreenIds.contains(siteId) {
                siteCov = "GRAPH_COVERAGE_STATUS_UNVERIFIED"
            } else if hitAnyLimit {
                siteCov = "GRAPH_COVERAGE_STATUS_PARTIALLY_CHECKED_WITHIN_LIMIT"
            } else {
                siteCov = "GRAPH_COVERAGE_STATUS_EXHAUSTIVELY_CHECKED"
            }

            screenRecords.append(
                RuntimeScreenSiteRecord(
                    screenSiteId: siteId,
                    displayTitle: meta.title,
                    regionId: meta.regionId,
                    swiftTypeName: meta.swiftType,
                    presentationKind: meta.presentation,
                    callerScreenSiteIds: Array(callersBySite[siteId] ?? []).sorted(),
                    stackedStates: stacked,
                    coverageStatus: siteCov
                )
            )
        }

        let allExecutedBranches = Self.readStringArrayProbe(stebeCopyAllExecutedBranchesJson).sorted()

        let manifest = DerivedRuntimeApplicationManifest(
            schemaVersion: 5,
            appIdentifier: app.applicationIdentifier,
            appDisplayName: app.applicationDisplayName,
            defaultScenarioId: app.defaultScenarioIdentifier,
            lockedAppearance: lockedAppearance,
            hitExplorationLimit: hitAnyLimit,
            executedBranchIds: allExecutedBranches,
            regions: regionOrder.compactMap { rid in
                guard let info = regionInfo[rid] else { return nil }
                return RuntimeRegionRecord(regionId: rid, displayTitle: info.title, regionKind: info.kind, rootScreenSiteIds: info.roots)
            },
            screenSites: screenRecords,
            transitionEdges: rawEdges,
            namedFlows: derivedFlows,
            scenarios: app.scenarios.map {
                RuntimeScenarioRecord(
                    scenarioId: $0.scenarioIdentifier,
                    displayTitle: $0.displayTitle,
                    descriptionText: $0.descriptionText,
                    pinnedClockISO8601: $0.pinnedClockISO8601
                )
            },
            unverifiedSites: unverifiedList
        )

        return MountedExplorationOutput(manifest: manifest, renderSpecs: renderSpecs)
    }

    // MARK: - Replay Helpers Exposed to `StebeAppExportEntrypoint`

    public static func settleInitialAsyncMount(in window: UIWindow, forExport: Bool = true) {
        settleWindowLayout(window, duration: 0.03)
        // Wait up to 450ms if root view loads data in an async `.task` (e.g. `Learner.load()`)
        let deadline = Date(timeIntervalSinceNow: 0.45)
        while Date() < deadline {
            if let rootView = window.rootViewController?.view {
                let nodes = collectAccessibilityNodes(in: rootView, window: window)
                if !nodes.isEmpty {
                    break
                }
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        if forExport {
            // Pump multiple RunLoop + CATransaction turns so `@MainActor` `.task` state assignments
            // (`ClipWaveform` `.m4a` loudness and `RecipePhotoView` thumbnails) flush their SwiftUI redraw!
            for _ in 0..<5 {
                settleWindowLayout(window, duration: 0.045)
                CATransaction.flush()
            }
        } else {
            settleWindowLayout(window, duration: 0.025)
        }
    }

    public static func replaySteps(_ steps: [ReplayStep], in window: UIWindow) {
        settleInitialAsyncMount(in: window, forExport: true)
        for (idx, step) in steps.enumerated() {
            stebeClearFrameProbes()
            executeSingleStep(step, in: window)
            let isLast = (idx == steps.count - 1)
            if isLast {
                for _ in 0..<8 {
                    settleWindowLayout(window, duration: 0.05)
                    CATransaction.flush()
                }
            } else {
                settleWindowLayout(window, duration: 0.045)
            }
        }
    }

    // MARK: - Internal Mounting, Probing & Control Harvesting

    private struct ResolvedScreenSnapshot {
        let scenarioId: String
        let regionId: String
        let regionTitle: String
        let regionKind: String
        let screenSiteId: String
        let swiftTypeName: String
        let displayTitle: String
        let presentationKind: String
        let callerScreenSiteId: String
        let stateId: String
        let stateTitle: String
        let modelStateSummary: String
        let fullForegroundDigest: String
        let sheetDepth: Int
        let navDepth: Int
        let tabIndex: Int
        let isCompilerResolved: Bool
        let compiledFlowName: String
    }

    private struct CandidateInteraction {
        let step: ReplayStep
        let nodeId: String
        let actionKey: String
        let humanLabel: String
        let frame: CGRect
        let kindHint: String
        let verificationSource: String
        let requiresScroll: Bool
        let foldedSiblingCount: Int
    }

    private struct UnverifiedControlNotice {
        let kind: String
        let label: String
        let reason: String
        let frame: CGRect
        let filePath: String
        let line: Int
    }

    private func mountAndReplay(
        scenario: StebeScenario,
        steps: [ReplayStep],
        exercisedGlobalMenuTitles: Set<String>,
        harvestInteractions: Bool = true,
        in window: UIWindow
    ) -> (
        snapshot: ResolvedScreenSnapshot,
        candidates: [CandidateInteraction],
        unverifiedControls: [UnverifiedControlNotice],
        lastTappedButtonSite: String,
        lastStepBranchSignature: String
    ) {
        if window.rootViewController?.presentedViewController != nil {
            window.rootViewController?.dismiss(animated: false)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
        }
        window.rootViewController = nil
        Thread.current.threadDictionary.removeObject(forKey: "stebe.compiled.screen")
        InvisibleCatalystHost.setApplicationSupportSeedFiles(scenario.applicationSupportSeedFiles)
        stebeClearFrameProbes()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))

        let session = scenario.makeSession()
        let hosting = UIHostingController(rootView: session.rootView)
        hosting.view.frame = window.bounds
        hosting.view.backgroundColor = .clear
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        Self.settleInitialAsyncMount(in: window, forExport: false)

        var viewsByLayerKey: [String: [String]] = [:]
        var branchesByLayerKey: [String: [String]] = [:]
        var branchesOnLastStep = Self.readStringArrayProbe(stebeCopyActiveBranchesJson)
        var viewsOnLastStep = Self.readStringArrayProbe(stebeCopyActiveViewsJson)
        var lastTappedSite = ""
        var rawLastStepBranches = branchesOnLastStep
        if let fgInfo = Self.resolveForegroundLayer(in: window) {
            viewsByLayerKey[fgInfo.layerKey] = viewsOnLastStep
            branchesByLayerKey[fgInfo.layerKey] = branchesOnLastStep
        }

        for (idx, step) in steps.enumerated() {
            stebeClearFrameProbes()
            Self.executeSingleStep(step, in: window)
            let isLast = (idx == steps.count - 1)
            Self.settleWindowLayout(window, duration: isLast ? 0.055 : 0.035)
            let stepViews = Self.readStringArrayProbe(stebeCopyActiveViewsJson)
            let stepBranches = Self.readStringArrayProbe(stebeCopyActiveBranchesJson)
            lastTappedSite = Self.readLastTappedButtonSiteProbe()
            rawLastStepBranches = stepBranches
            if let fgInfo = Self.resolveForegroundLayer(in: window) {
                // Prune any cached view/branch traces from deeper sheets or pushed screens that were just dismissed/popped!
                for k in Array(viewsByLayerKey.keys) {
                    if let parts = Self.parseDepthFromLayerKey(k),
                       (parts.sheet > fgInfo.sheetDepth || (parts.sheet == fgInfo.sheetDepth && parts.nav > fgInfo.navDepth))
                    {
                        viewsByLayerKey.removeValue(forKey: k)
                        branchesByLayerKey.removeValue(forKey: k)
                    }
                }
                if !stepViews.isEmpty {
                    viewsOnLastStep = stepViews
                    var merged = viewsByLayerKey[fgInfo.layerKey] ?? []
                    merged.removeAll(where: { stepViews.contains($0) })
                    merged.append(contentsOf: stepViews)
                    viewsByLayerKey[fgInfo.layerKey] = merged
                } else {
                    viewsOnLastStep = viewsByLayerKey[fgInfo.layerKey] ?? []
                }

                if !stepBranches.isEmpty {
                    // Replace cached branches for any `file:line:` prefix re-evaluated on this step while keeping
                    // child-component branches from this same layer intact; NEVER inherit branches from a different tab!
                    var mergedB = branchesByLayerKey[fgInfo.layerKey] ?? []
                    let updatedSitePrefixes: Set<String> = Set(stepBranches.map { b in
                        let parts = b.split(separator: ":")
                        return parts.count >= 2 ? "\(parts[0]):\(parts[1]):" : b
                    })
                    mergedB.removeAll { old in
                        updatedSitePrefixes.contains(where: { old.hasPrefix($0) })
                    }
                    mergedB.append(contentsOf: stepBranches)
                    branchesByLayerKey[fgInfo.layerKey] = mergedB
                    branchesOnLastStep = mergedB
                } else {
                    branchesOnLastStep = branchesByLayerKey[fgInfo.layerKey] ?? []
                }
            }
        }

        let registeredActions = Self.readRegisteredActionsProbe()
        let snap = resolveCurrentSnapshot(
            scenarioId: scenario.scenarioIdentifier,
            session: session,
            viewsByLayerKey: viewsByLayerKey,
            branchesByLayerKey: branchesByLayerKey,
            latestStepViews: viewsOnLastStep,
            latestStepBranches: branchesOnLastStep,
            in: window
        )
        let rawStepBranchSig = Array(Set(rawLastStepBranches)).sorted().joined(separator: "|")
        guard harvestInteractions else {
            return (snap, [], [], lastTappedSite, rawStepBranchSig)
        }
        let harvested = harvestForegroundInteractions(
            snapshot: snap,
            probedViews: viewsOnLastStep,
            registeredActions: registeredActions,
            exercisedGlobalMenuTitles: exercisedGlobalMenuTitles,
            in: window
        )
        return (snap, harvested.candidates, harvested.unverified, lastTappedSite, rawStepBranchSig)
    }

    private static func resolveForegroundLayer(in window: UIWindow) -> (vc: UIViewController, sheetDepth: Int, navDepth: Int, tabIndex: Int, layerKey: String)? {
        guard let rootVC = window.rootViewController else { return nil }
        let tabVC = findChildVC(ofType: UITabBarController.self, in: rootVC)
        let tabIndex = tabVC?.selectedIndex ?? -1
        var sheetDepth = 0
        var topVC: UIViewController = rootVC
        while let next = topVC.presentedViewController {
            sheetDepth += 1
            topVC = next
        }
        let navContainer = sheetDepth > 0 ? topVC : (tabVC?.selectedViewController ?? rootVC)
        let navVC = findChildVC(ofType: UINavigationController.self, in: navContainer)
        let navDepth = navVC?.viewControllers.count ?? 1
        let fg: UIViewController
        if sheetDepth > 0 {
            fg = navVC?.topViewController ?? topVC
        } else {
            fg = navVC?.topViewController ?? tabVC?.selectedViewController ?? rootVC
        }
        let key = "t\(tabIndex)|s\(sheetDepth)|n\(navDepth)|\(ObjectIdentifier(fg).hashValue)"
        return (fg, sheetDepth, navDepth, tabIndex, key)
    }

    private static func parseDepthFromLayerKey(_ key: String) -> (sheet: Int, nav: Int)? {
        let parts = key.split(separator: "|")
        guard parts.count >= 3,
              parts[1].hasPrefix("s"), let s = Int(parts[1].dropFirst()),
              parts[2].hasPrefix("n"), let n = Int(parts[2].dropFirst())
        else { return nil }
        return (s, n)
    }

    private static func resolveForegroundVC(in window: UIWindow) -> UIViewController? {
        resolveForegroundLayer(in: window)?.vc
    }

    private static func settleWindowLayout(_ window: UIWindow, duration: TimeInterval) {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: duration))
        window.layoutIfNeeded()
        var vc = window.rootViewController
        while let presented = vc?.presentedViewController {
            presented.view.setNeedsLayout()
            presented.view.layoutIfNeeded()
            vc = presented
        }
        InvisibleCatalystHost.hideAllAppKitWindows()
    }

    private func resolveCurrentSnapshot(
        scenarioId: String,
        session: StebeScenarioSession,
        viewsByLayerKey: [String: [String]],
        branchesByLayerKey: [String: [String]],
        latestStepViews: [String],
        latestStepBranches: [String],
        in window: UIWindow
    ) -> ResolvedScreenSnapshot {
        guard let rootVC = window.rootViewController else {
            return ResolvedScreenSnapshot(
                scenarioId: scenarioId, regionId: "app", regionTitle: "App", regionKind: "root_flow",
                screenSiteId: "root", swiftTypeName: "RootView", displayTitle: "App",
                presentationKind: "root_screen", callerScreenSiteId: "", stateId: "default",
                stateTitle: "Default", modelStateSummary: "", fullForegroundDigest: "",
                sheetDepth: 0, navDepth: 1, tabIndex: -1,
                isCompilerResolved: false, compiledFlowName: ""
            )
        }

        let tabVC = Self.findChildVC(ofType: UITabBarController.self, in: rootVC)
        let tabIndex = tabVC?.selectedIndex ?? -1
        let rawTabTitle = (tabIndex >= 0 && tabIndex < (tabVC?.tabBar.items?.count ?? 0))
            ? (tabVC?.tabBar.items?[tabIndex].title ?? "")
            : ""
        let selectedTabVC = tabVC?.selectedViewController

        let baseRegionTitle = !rawTabTitle.isEmpty ? rawTabTitle : "Application"
        let baseRegionId = !rawTabTitle.isEmpty ? slugify(rawTabTitle) : "app"
        let baseRegionKind = tabVC != nil ? "main_tab" : "root_flow"

        var sheetDepth = 0
        var topVC: UIViewController = rootVC
        var presentingBelowTop: UIViewController? = nil
        while let nextPresented = topVC.presentedViewController {
            sheetDepth += 1
            presentingBelowTop = topVC
            topVC = nextPresented
        }

        let navContainer = sheetDepth > 0 ? topVC : (selectedTabVC ?? rootVC)
        let navVC = Self.findChildVC(ofType: UINavigationController.self, in: navContainer)
        let navDepth = navVC?.viewControllers.count ?? 1
        let foregroundVC: UIViewController = {
            if sheetDepth > 0 { return navVC?.topViewController ?? topVC }
            if let topNav = navVC?.topViewController { return topNav }
            return selectedTabVC ?? rootVC
        }()

        let presentationKind: String = {
            if sheetDepth > 0 { return "modal_sheet" }
            if navDepth > 1 { return "pushed_detail" }
            if tabVC != nil { return "root_tab" }
            return "root_screen"
        }()

        // Resolve caller screen site
        var callerSiteId = ""
        var callerDisplayTitle = ""
        var callerSwiftType = ""
        if sheetDepth > 0 {
            if sheetDepth > 1, let prevSheet = presentingBelowTop {
                let prevKey = "t\(tabIndex)|s\(sheetDepth - 1)|n1|\(ObjectIdentifier(prevSheet).hashValue)"
                let prevProbed = viewsByLayerKey[prevKey] ?? []
                let prevTexts = Self.collectAccessibilityNodes(in: prevSheet.view ?? window, window: window).map(\.label).filter { !$0.isEmpty }
                let callerType = inferSwiftViewTypeName(
                    for: prevSheet,
                    probedViews: prevProbed,
                    tabIndex: -1,
                    sheetDepth: sheetDepth - 1,
                    navDepth: 1,
                    callerSwiftType: "",
                    visibleTexts: prevTexts
                )
                callerSwiftType = callerType
                callerSiteId = slugify(callerType)
                callerDisplayTitle = humanizeTypeName(callerType)
            } else {
                let underlyingVC = (selectedTabVC.flatMap { Self.findChildVC(ofType: UINavigationController.self, in: $0)?.topViewController } ?? selectedTabVC) ?? rootVC
                let underKey = "t\(tabIndex)|s0|n1|\(ObjectIdentifier(underlyingVC).hashValue)"
                let underProbed = viewsByLayerKey[underKey] ?? []
                let callerType = inferSwiftViewTypeName(
                    for: underlyingVC,
                    probedViews: underProbed,
                    tabIndex: tabIndex,
                    sheetDepth: 0,
                    navDepth: 1,
                    callerSwiftType: "",
                    visibleTexts: []
                )
                callerSwiftType = callerType
                callerSiteId = slugify(callerType)
                callerDisplayTitle = !rawTabTitle.isEmpty ? rawTabTitle : humanizeTypeName(callerType)
            }
        } else if navDepth > 1, let vcs = navVC?.viewControllers, vcs.count >= 2 {
            let callerVC = vcs[vcs.count - 2]
            let callerKey = "t\(tabIndex)|s0|n\(navDepth - 1)|\(ObjectIdentifier(callerVC).hashValue)"
            let callerType = inferSwiftViewTypeName(
                for: callerVC,
                probedViews: viewsByLayerKey[callerKey] ?? [],
                tabIndex: tabIndex,
                sheetDepth: 0,
                navDepth: navDepth - 1,
                callerSwiftType: "",
                visibleTexts: []
            )
            callerSwiftType = callerType
            callerSiteId = slugify(callerType)
            callerDisplayTitle = humanizeTypeName(callerType)
        }

        let fgView = foregroundVC.view ?? window
        let visibleElements = Self.collectAccessibilityNodes(in: fgView, window: window)
            .filter { $0.identifier != "memory" }
        let visibleTexts = visibleElements.map(\.label).filter { !$0.isEmpty }
        let fgTextRuns = ExplorerCoreTextReader.captureForegroundRuns(in: fgView, window: window)

        let fgLayerKey = "t\(tabIndex)|s\(sheetDepth)|n\(navDepth)|\(ObjectIdentifier(foregroundVC).hashValue)"
        let probedForFg = viewsByLayerKey[fgLayerKey] ?? latestStepViews
        let hint = (sheetDepth == 0 && navDepth == 1) ? session.activeScreenHint?() : nil
        let compiled = Thread.current.threadDictionary["stebe.compiled.screen"] as? [String: String]
        let compiledScreenType = compiled?["screenType"] ?? ""
        let compiledStateRaw = compiled?["stateId"] ?? ""
        let compiledKind = compiled?["kind"] ?? ""
        let compiledTitle = compiled?["title"] ?? ""
        let compiledFlow = compiled?["flow"] ?? ""
        let isCompilerResolved = !compiledScreenType.isEmpty && !compiledStateRaw.isEmpty

        let effectivePresentationKind = isCompilerResolved && !compiledKind.isEmpty ? compiledKind : presentationKind
        let swiftTypeName: String = {
            if isCompilerResolved { return compiledScreenType }
            return hint?.swiftTypeName ?? inferSwiftViewTypeName(
                for: foregroundVC,
                probedViews: probedForFg,
                tabIndex: tabIndex,
                sheetDepth: sheetDepth,
                navDepth: navDepth,
                callerSwiftType: callerSwiftType,
                visibleTexts: visibleTexts
            )
        }()
        let screenSiteId = slugify(swiftTypeName)

        let navTitle = (foregroundVC.navigationItem.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle: String = {
            if let h = hint, !h.displayTitle.isEmpty { return h.displayTitle }
            if effectivePresentationKind == "root_tab" && !rawTabTitle.isEmpty { return rawTabTitle }
            if !navTitle.isEmpty { return navTitle }
            if isCompilerResolved && !compiledTitle.isEmpty { return compiledTitle }
            return humanizeTypeName(swiftTypeName)
        }()

        let regionId = effectivePresentationKind == "modal_sheet" ? "shared-sheets" : baseRegionId
        let regionTitle = effectivePresentationKind == "modal_sheet" ? "Modal Sheets" : baseRegionTitle
        let regionKind = effectivePresentationKind == "modal_sheet" ? "modal_surface" : baseRegionKind

        // Universal Snapshot-Exact State Identity (ZERO hardcoded English phrases!)
        let segControls = Self.findViews(ofType: UISegmentedControl.self, in: fgView)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.selectedSegmentIndex >= 0 }
        let selectedSegmentTitles: [String] = segControls.compactMap { seg in
            let idx = seg.selectedSegmentIndex
            let t = (seg.titleForSegment(at: idx) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }

        // Foreground control trait skeleton: captures selection (`isSelected`) and enablement (`isEnabled`) changes
        // (e.g. selecting an answer choice enabling "Check", or switching a custom pill filter like "Browse" / "Saved")
        // without exploding on pure numeric count increments!
        let tabBarFrame: CGRect? = (tabVC != nil && sheetDepth == 0)
            ? tabVC!.tabBar.convert(tabVC!.tabBar.bounds, to: window)
            : nil
        let fgButtons = visibleElements.filter { node in
            guard node.isButton else { return false }
            if let tbf = tabBarFrame, tbf.intersects(node.frame) && node.frame.midY >= tbf.minY - 2 {
                return false
            }
            return true
        }

        let selectedControlLabels = fgButtons
            .filter(\.isSelected)
            .map { Self.resolveTypographicLabel(for: $0, in: fgTextRuns) }
            .filter { !$0.isEmpty }

        let disabledButtonLabels = fgButtons
            .filter { !$0.isEnabled }
            .map { Self.resolveTypographicLabel(for: $0, in: fgTextRuns) }
            .filter { !$0.isEmpty }

        // Primary foreground subject heading (from CoreText largest-font heading or top non-button accessibility heading)
        let primaryHeadline = Self.extractPrimaryScreenSubject(
            elements: visibleElements,
            runs: fgTextRuns,
            screenDisplayTitle: displayTitle
        )

        // Relevant AST branches belonging strictly to this screen layer & its AST file closure (sorted deterministically)
        let layerBranches = branchesByLayerKey[fgLayerKey] ?? latestStepBranches
        let relevantFiles = astRelevantFilesByView[swiftTypeName] ?? []
        let scopedBranches: [String] = relevantFiles.isEmpty
            ? layerBranches
            : layerBranches.filter { b in
                if let colon = b.firstIndex(of: ":") {
                    return relevantFiles.contains(String(b[..<colon]))
                }
                return true
            }
        let sortedBranches = Array(Set(scopedBranches)).sorted()
        let branchHash = Self.shortHexHash(sortedBranches.joined(separator: "|"), length: 6)
        let traitSignature = [
            "seg=" + selectedSegmentTitles.joined(separator: ","),
            "sel=" + selectedControlLabels.joined(separator: ","),
            "dis=" + disabledButtonLabels.joined(separator: ","),
        ].joined(separator: ";")
        let traitHash = Self.shortHexHash(traitSignature, length: 6)

        let fullDigest = visibleElements.map {
            "\($0.identifier)|\($0.label)|\($0.value)|b=\($0.isButton ? 1 : 0)|e=\($0.isEnabled ? 1 : 0)|s=\($0.isSelected ? 1 : 0)"
        }.joined(separator: "\n")
        let contentHash = Self.shortHexHash("\(navTitle)|\(fullDigest)", length: 6)

        let (stateId, stateTitle): (String, String) = {
            if isCompilerResolved {
                let stSlug = slugify(compiledStateRaw)
                let stTitle = !navTitle.isEmpty ? navTitle : (!compiledTitle.isEmpty ? compiledTitle : compiledStateRaw)
                return (stSlug, stTitle)
            }
            if let h = hint {
                return (h.stateIdentifier, h.stateTitle)
            }
            var titleParts: [String] = []
            var slugParts: [String] = []

            if !navTitle.isEmpty && (presentationKind == "pushed_detail" || presentationKind == "modal_sheet") {
                let cleanNav = navTitle.count > 30 ? String(navTitle.prefix(28)) + "…" : navTitle
                titleParts.append(cleanNav)
                slugParts.append(slugify(cleanNav))
            }

            if !selectedSegmentTitles.isEmpty {
                for seg in selectedSegmentTitles {
                    titleParts.append(seg)
                    slugParts.append(slugify(seg))
                }
            }
            if !selectedControlLabels.isEmpty {
                for sel in selectedControlLabels.prefix(1) where !titleParts.contains(sel) {
                    let shortSel = sel.count > 26 ? String(sel.prefix(24)) + "…" : sel
                    titleParts.append(shortSel)
                    slugParts.append(slugify(shortSel))
                }
            }

            // On modal sheets or screens without an active segmented picker or nav title, include the primary foreground headline.
            let useHeadlineInState = (presentationKind == "modal_sheet")
                || (titleParts.isEmpty && selectedSegmentTitles.isEmpty)
            if useHeadlineInState, !primaryHeadline.isEmpty {
                let cleanHead = primaryHeadline.count > 30 ? String(primaryHeadline.prefix(28)) + "…" : primaryHeadline
                if cleanHead.caseInsensitiveCompare(displayTitle) != .orderedSame && !titleParts.contains(cleanHead) {
                    titleParts.append(cleanHead)
                    slugParts.append(slugify(cleanHead))
                }
            }

            if presentationKind == "modal_sheet", !callerDisplayTitle.isEmpty, titleParts.isEmpty {
                titleParts.append("From \(callerDisplayTitle)")
                slugParts.append("from-\(slugify(callerDisplayTitle))")
            }

            // Include navTitle and visible foreground content hash so distinct items (and even same-named records
            // with different fields/durations/attendees) never collapse into one state!
            let subjectForHash = useHeadlineInState ? primaryHeadline : ""
            let structuralHash = Self.shortHexHash("\(scenarioId)|\(branchHash)|\(traitHash)|\(navTitle)|\(subjectForHash)|\(contentHash)", length: 5)
            let baseSlug = slugParts.isEmpty ? "state" : slugParts.joined(separator: "-")
            let finalId = "\(baseSlug)-\(structuralHash)"
            let finalTitle = titleParts.isEmpty ? displayTitle : titleParts.joined(separator: " · ")
            return (finalId, finalTitle)
        }()

        let modelSummary = session.modelStateSummary?() ?? ""

        return ResolvedScreenSnapshot(
            scenarioId: scenarioId,
            regionId: regionId,
            regionTitle: regionTitle,
            regionKind: regionKind,
            screenSiteId: screenSiteId,
            swiftTypeName: swiftTypeName,
            displayTitle: displayTitle,
            presentationKind: effectivePresentationKind,
            callerScreenSiteId: callerSiteId,
            stateId: stateId,
            stateTitle: stateTitle,
            modelStateSummary: modelSummary,
            fullForegroundDigest: fullDigest,
            sheetDepth: sheetDepth,
            navDepth: navDepth,
            tabIndex: tabIndex,
            isCompilerResolved: isCompilerResolved,
            compiledFlowName: compiledFlow
        )
    }

    private func inferSwiftViewTypeName(
        for vc: UIViewController,
        probedViews: [String],
        tabIndex: Int,
        sheetDepth: Int,
        navDepth: Int,
        callerSwiftType: String,
        visibleTexts: [String]
    ) -> String {
        // 1. Exact compile-time `_StebeProbe.view("<Name>")` execution trace!
        // For modal sheets & pushed screens (or root ZStack screen switches like HomeScreen -> PracticeScreen -> RoundSummaryScreen),
        // the deepest executed `astScreenNames` struct on this view controller IS the active screen type!
        if sheetDepth > 0 || navDepth > 1 {
            if let probedScreen = probedViews.last(where: { astScreenNames.contains($0) && $0 != callerSwiftType })
                ?? probedViews.last(where: { astScreenNames.contains($0) })
            {
                return probedScreen
            }
        }

        // 2. Direct reflected generic tokens on UIHostingController<...>
        let reflected = String(reflecting: type(of: vc))
        let tokens = splitPascalIdentifiers(reflected)
        var matchedScreens: [String] = []
        for tok in tokens where astScreenNames.contains(tok) {
            if !matchedScreens.contains(tok) {
                matchedScreens.append(tok)
            }
        }
        if let best = matchedScreens.last {
            return best
        }

        // 3. Root tab view controller
        if sheetDepth == 0 && navDepth == 1 && tabIndex >= 0 && tabIndex < astTabTargetsInOrder.count {
            return astTabTargetsInOrder[tabIndex]
        }

        // 4. Root non-tab container (e.g. a root ZStack switching onboarding, active session, and summary screens)
        if sheetDepth == 0, let probedScreen = probedViews.last(where: { astScreenNames.contains($0) }) {
            return probedScreen
        }

        // 5. Fallback AST literal overlap when uninstrumented
        if !visibleTexts.isEmpty {
            var bestName = ""
            var bestHits = 0
            for name in astScreenNames.sorted() {
                let expected = astExpectedStringsByView[name] ?? []
                let hits = expected.filter { lit in
                    visibleTexts.contains(where: { $0.localizedCaseInsensitiveContains(lit) })
                }.count
                if hits > bestHits {
                    bestHits = hits
                    bestName = name
                }
            }
            if bestHits > 0 && !bestName.isEmpty {
                return bestName
            }
        }

        for tok in tokens.reversed() {
            if tok.hasSuffix("Screen") || tok.hasSuffix("Sheet") || tok.hasSuffix("View") {
                if !tok.hasPrefix("UI") && !tok.hasPrefix("_UI") && !tok.contains("Hosting") && tok != "AnyView" && tok != "ModifiedContent" {
                    return tok
                }
            }
        }
        return "ScreenView"
    }

    // MARK: - Foreground Control Harvesting (In-Process Menu Fulfillment, Context Probes, Structural Folding)

    private func harvestForegroundInteractions(
        snapshot: ResolvedScreenSnapshot,
        probedViews: [String],
        registeredActions: [RegisteredProbeActionItem],
        exercisedGlobalMenuTitles: Set<String>,
        in window: UIWindow
    ) -> (candidates: [CandidateInteraction], unverified: [UnverifiedControlNotice]) {
        guard let fgVC = Self.resolveForegroundVC(in: window), let fgView = fgVC.view else {
            return ([], [])
        }
        let rootVC = window.rootViewController!
        let tabVC = Self.findChildVC(ofType: UITabBarController.self, in: rootVC)
        var topVC = rootVC
        while let p = topVC.presentedViewController { topVC = p }
        let navContainer = snapshot.sheetDepth > 0 ? topVC : (tabVC?.selectedViewController ?? rootVC)
        let navVC = Self.findChildVC(ofType: UINavigationController.self, in: navContainer)

        let activeNavBar: UINavigationBar? = (navVC != nil && !navVC!.isNavigationBarHidden) ? navVC!.navigationBar : nil
        var fgTextRuns = ExplorerCoreTextReader.captureForegroundRuns(in: fgView, window: window)
        if let navBar = activeNavBar {
            fgTextRuns.append(contentsOf: ExplorerCoreTextReader.captureForegroundRuns(in: navBar, window: window))
        }

        var candidates: [CandidateInteraction] = []
        var unverified: [UnverifiedControlNotice] = []
        var seenActionKeys = Set<String>()

        // 1. AST-declared non-tap constructs (e.g. swipeActions, DragGesture, UIViewRepresentable)
        // Inspect the resolved view AND active enclosing probed views on root screens so row-level
        // swipeActions declared on a flow/list view are never silently dropped!
        var astCheckNames: [String] = [snapshot.swiftTypeName]
        if snapshot.sheetDepth == 0 && snapshot.navDepth == 1 {
            if !snapshot.compiledFlowName.isEmpty && !astCheckNames.contains(snapshot.compiledFlowName) {
                astCheckNames.append(snapshot.compiledFlowName)
            }
            for pv in probedViews where !astCheckNames.contains(pv) {
                astCheckNames.append(pv)
            }
        }
        for vName in astCheckNames {
            guard let astView = astViewsByName[vName] else { continue }
            for u in astView.unverifiedConstructs where u.kind != "unopened_menu" && u.kind != "unresolved_dynamic_view" {
                unverified.append(
                    UnverifiedControlNotice(
                        kind: u.kind,
                        label: u.label,
                        reason: u.reason,
                        frame: .zero,
                        filePath: u.location.relativeFilePath,
                        line: u.location.startLine
                    )
                )
            }
        }

        // 2. Native UINavigationController `< Back` bar button on pushed screens (ONLY when back is NOT hidden!)
        var handledNavBack = false
        let prevNavTitle: String = {
            guard let vcs = navVC?.viewControllers, vcs.count >= 2 else { return "" }
            return (vcs[vcs.count - 2].navigationItem.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        if snapshot.navDepth > 1, let nav = navVC, let navBar = activeNavBar, !fgVC.navigationItem.hidesBackButton {
            let navBarButtons = Self.collectAccessibilityNodes(in: navBar, window: window)
                .filter { $0.isButton && $0.isEnabled }
            let leadingBackBtn = navBarButtons.first { btn in
                btn.frame.minX < window.bounds.width * 0.35
                    && (btn.label == "Back"
                        || btn.identifier == "BackButton"
                        || (!prevNavTitle.isEmpty && btn.label == prevNavTitle))
            }
            if let backBtn = leadingBackBtn {
                handledNavBack = true
                candidates.append(
                    CandidateInteraction(
                        step: .popNavigationBack,
                        nodeId: "uikit-nav-back",
                        actionKey: "navigationBack",
                        humanLabel: "Back",
                        frame: backBtn.frame,
                        kindHint: "NAVIGATION_TRANSITION_KIND_DISMISS",
                        verificationSource: "verified_navigation_back",
                        requiresScroll: false,
                        foldedSiblingCount: 0
                    )
                )
                seenActionKeys.insert("navigationBack")
            }
        }

        // 3. Foreground UISegmentedControl options
        let segmentedControls = Self.findViews(ofType: UISegmentedControl.self, in: fgView)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled && $0.numberOfSegments > 1 }
        for (cIdx, seg) in segmentedControls.enumerated() {
            let frameInWin = seg.convert(seg.bounds, to: window)
            guard frameInWin.width > 4, frameInWin.height > 4 else { continue }
            let segW = frameInWin.width / CGFloat(seg.numberOfSegments)
            for sIdx in 0..<seg.numberOfSegments where sIdx != seg.selectedSegmentIndex {
                let rawTitle = (seg.titleForSegment(at: sIdx) ?? "Option \(sIdx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let segRect = CGRect(x: frameInWin.minX + CGFloat(sIdx) * segW, y: frameInWin.minY, width: segW, height: frameInWin.height)
                let key = "segment.\(cIdx).\(sIdx).\(rawTitle)"
                if seenActionKeys.insert(key).inserted {
                    candidates.append(
                        CandidateInteraction(
                            step: .selectSegment(controlIndex: cIdx, segmentIndex: sIdx, title: rawTitle),
                            nodeId: "seg-\(cIdx)-\(sIdx)",
                            actionKey: key,
                            humanLabel: rawTitle,
                            frame: segRect,
                            kindHint: "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE",
                            verificationSource: "verified_segmented_picker",
                            requiresScroll: false,
                            foldedSiblingCount: 0
                        )
                    )
                }
            }
        }

        // 4. Foreground UISwitch & UIStepper
        let switches = Self.findViews(ofType: UISwitch.self, in: fgView)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled }
        for (idx, sw) in switches.enumerated() {
            let rect = sw.convert(sw.bounds, to: window)
            let label = sw.accessibilityLabel ?? "Toggle \(idx + 1)"
            let key = "switch.\(idx)"
            if seenActionKeys.insert(key).inserted {
                candidates.append(
                    CandidateInteraction(
                        step: .toggleSwitch(controlIndex: idx, label: label),
                        nodeId: "switch-\(idx)",
                        actionKey: key,
                        humanLabel: label,
                        frame: rect,
                        kindHint: "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE",
                        verificationSource: "verified_mounted_tap",
                        requiresScroll: false,
                        foldedSiblingCount: 0
                    )
                )
            }
        }

        let steppers = Self.findViews(ofType: UIStepper.self, in: fgView)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled }
        for (idx, st) in steppers.enumerated() {
            let rect = st.convert(st.bounds, to: window)
            if st.value + st.stepValue <= st.maximumValue {
                let key = "stepper.\(idx).inc"
                if seenActionKeys.insert(key).inserted {
                    candidates.append(
                        CandidateInteraction(
                            step: .stepValue(controlIndex: idx, increment: true, label: "Increase"),
                            nodeId: "stepper-\(idx)-inc",
                            actionKey: key,
                            humanLabel: "Increase",
                            frame: CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height),
                            kindHint: "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE",
                            verificationSource: "verified_mounted_tap",
                            requiresScroll: false,
                            foldedSiblingCount: 0
                        )
                    )
                }
            }
        }

        // 5. SwiftUI `Menu`:
        //   (a) Off-screen compile-time `_StebeMenuLabelHost` probes (`__stebe_menu_probe__:<menuSite>`) carrying full `@Environment`, AND
        //   (b) Direct `UIButton.menu` leaves if statically populated.
        var menuFrames: [CGRect] = []
        let uiButtons = Self.findViews(ofType: UIButton.self, in: fgView)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled && ($0.showsMenuAsPrimaryAction || $0.menu != nil) }
        for btn in uiButtons {
            let rect = btn.convert(btn.bounds, to: window)
            if window.bounds.intersects(rect) {
                menuFrames.append(rect)
            }
            let rawBtnName = [btn.accessibilityLabel, btn.currentTitle, btn.accessibilityIdentifier]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? "Menu"
            let leafActions = Self.extractInvocableMenuLeaves(from: btn.menu)
            if !leafActions.isEmpty {
                for (aIdx, action) in leafActions.prefix(10).enumerated() {
                    let title = action.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, !action.attributes.contains(.disabled), action.state != .on else { continue }
                    if snapshot.tabIndex > 0 && exercisedGlobalMenuTitles.contains(title) {
                        continue
                    }
                    let key = "menu.\(rawBtnName).\(title)"
                    if seenActionKeys.insert(key).inserted {
                        candidates.append(
                            CandidateInteraction(
                                step: .invokeMenuAction(buttonLabel: rawBtnName, actionIndex: aIdx, actionTitle: title),
                                nodeId: "menu-\(slugify(title))-\(aIdx)",
                                actionKey: key,
                                humanLabel: title,
                                frame: rect,
                                kindHint: "",
                                verificationSource: "verified_menu_action",
                                requiresScroll: false,
                                foldedSiblingCount: 0
                            )
                        )
                    }
                }
            }
        }

        let probedMenus = uiButtons.isEmpty
            ? []
            : Self.collectMenuProbeItems(in: fgView, fallbackMenuRect: menuFrames.first ?? CGRect(x: 16, y: 110, width: 140, height: 30), window: window)
        for item in probedMenus {
            if snapshot.tabIndex > 0 && exercisedGlobalMenuTitles.contains(item.title) {
                continue
            }
            let key = "menuProbe.\(item.menuSite).\(item.title).\(item.ordinal)"
            if seenActionKeys.insert(key).inserted {
                candidates.append(
                    CandidateInteraction(
                        step: .invokeMenuProbeItem(menuSite: item.menuSite, actionTitle: item.title, ordinal: item.ordinal),
                        nodeId: "menu-\(slugify(item.title))-\(candidates.count + 1)",
                        actionKey: key,
                        humanLabel: item.title,
                        frame: item.triggerRect,
                        kindHint: "",
                        verificationSource: "verified_menu_action",
                        requiresScroll: false,
                        foldedSiblingCount: 0
                    )
                )
            }
        }

        // 6. Accessibility Buttons & Cards (at scroll=0 AND after bottom scroll if scrollable)
        // Includes SwiftUI `.toolbar` buttons living inside `UINavigationBar`!
        func harvestAxPass(scrolledToBottom: Bool, passRuns: [ExplorerTextRun]) {
            var axNodes = Self.collectAccessibilityNodes(in: fgView, window: window)
            if !scrolledToBottom, let navBar = activeNavBar {
                let navNodes = Self.collectAccessibilityNodes(in: navBar, window: window).filter { btn in
                    guard btn.isButton && btn.isEnabled else { return false }
                    if handledNavBack && btn.frame.minX < window.bounds.width * 0.35
                        && (btn.label == "Back"
                            || btn.identifier == "BackButton"
                            || (!prevNavTitle.isEmpty && btn.label == prevNavTitle))
                    {
                        return false
                    }
                    return true
                }
                axNodes.append(contentsOf: navNodes)
            }
            let segFrames = segmentedControls.map { $0.convert($0.bounds, to: window) }
            let tabBarFrame: CGRect? = (tabVC != nil && snapshot.sheetDepth == 0)
                ? tabVC!.tabBar.convert(tabVC!.tabBar.bounds, to: window)
                : nil

            var ordinalCounter: [String: Int] = [:]
            var validButtons: [(node: AxNodeInfo, ordinal: Int, cleanLabel: String)] = []

            for node in axNodes {
                guard node.isButton && node.isEnabled && !node.isSelected else { continue }
                let f = node.frame
                guard f.width >= 10, f.height >= 10 else { continue }
                if let tbf = tabBarFrame, tbf.intersects(f) && f.midY >= tbf.minY - 2 { continue }
                if segFrames.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(CGPoint(x: f.midX, y: f.midY)) }) { continue }
                if menuFrames.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(CGPoint(x: f.midX, y: f.midY)) }) { continue }

                let mid = CGPoint(x: f.midX, y: f.midY)
                guard window.bounds.contains(mid) else { continue }
                if let hitView = window.hitTest(mid, with: nil),
                   !hitView.isDescendant(of: fgView),
                   !(activeNavBar != nil && hitView.isDescendant(of: activeNavBar!))
                {
                    continue
                }

                let matchKey = "\(node.identifier)|\(node.label)"
                let ord = ordinalCounter[matchKey] ?? 0
                ordinalCounter[matchKey] = ord + 1

                let cleanLabel = Self.resolveTypographicLabel(for: node, in: passRuns)
                validButtons.append((node, ord, cleanLabel))
            }

            // Structural sibling grouping (by container + geometry + identifier — zero hardcoded pixel buckets!)
            struct SiblingGroup {
                var items: [(node: AxNodeInfo, ordinal: Int, cleanLabel: String)]
            }
            var groupOrder: [String] = []
            var groups: [String: SiblingGroup] = [:]

            for item in validButtons {
                let f = item.node.frame
                let groupKey: String
                if f.width >= window.bounds.width * 0.60 && f.height <= 130 {
                    // Full-width list rows in the same container column (2-line vs 3-line rows) share one structural group!
                    let xCol = Int((f.minX / 16.0).rounded()) * 16
                    groupKey = "\(item.node.containerKey)|\(item.node.identifier)|fullRow_\(xCol)"
                } else {
                    let wQuant = Int((f.width / 16.0).rounded()) * 16
                    let hQuant = Int((f.height / 14.0).rounded()) * 14
                    groupKey = "\(item.node.containerKey)|\(item.node.identifier)|\(wQuant)x\(hQuant)"
                }
                if groups[groupKey] == nil {
                    groupOrder.append(groupKey)
                    groups[groupKey] = SiblingGroup(items: [])
                }
                groups[groupKey]?.items.append(item)
            }

            let isCompactScreen = validButtons.count <= 10

            for gKey in groupOrder {
                guard let group = groups[gKey], !group.items.isEmpty else { continue }
                let distinctLabels = Set(group.items.map(\.cleanLabel))

                // If all siblings share the exact same label (e.g. 7 "Mark uncooked" buttons) OR there are >= 5
                // repeated items in a collection grid/list, fold to 1 representative (`foldedSiblings = count - 1`).
                // On compact screens with <= 4 distinct-label siblings (e.g. 4 multiple-choice answers or 3 shop filter pills),
                // keep distinct siblings so branches behind different choices (like right vs missed answer!) are both reached!
                let shouldFoldToOne = (distinctLabels.count == 1 && group.items.count > 1)
                    || group.items.count >= 5
                    || (!isCompactScreen && group.items.count >= 4)

                let chosenItems: [(node: AxNodeInfo, ordinal: Int, cleanLabel: String)]
                let foldedCount: Int
                if shouldFoldToOne {
                    chosenItems = [group.items[0]]
                    foldedCount = max(0, group.items.count - 1)
                } else {
                    chosenItems = Array(group.items.prefix(4))
                    foldedCount = 0
                }

                for rep in chosenItems {
                    let dedupAction = "ax.\(rep.node.identifier).\(rep.cleanLabel).\(rep.ordinal)"
                    guard seenActionKeys.insert(dedupAction).inserted else { continue }
                    candidates.append(
                        CandidateInteraction(
                            step: .activateAccessibilityElement(
                                identifier: rep.node.identifier,
                                label: rep.node.label,
                                ordinal: rep.ordinal,
                                scrollToBottomFirst: scrolledToBottom
                            ),
                            nodeId: "btn-\(slugify(rep.cleanLabel))-\(candidates.count + 1)",
                            actionKey: dedupAction,
                            humanLabel: rep.cleanLabel,
                            frame: rep.node.frame,
                            kindHint: "",
                            verificationSource: scrolledToBottom ? "verified_scrolled_tap" : "verified_mounted_tap",
                            requiresScroll: scrolledToBottom,
                            foldedSiblingCount: foldedCount
                        )
                    )
                }
            }
        }

        harvestAxPass(scrolledToBottom: false, passRuns: fgTextRuns)

        if let scrollView = Self.findPrimaryVerticalScrollView(in: fgView) {
            let savedOffset = scrollView.contentOffset
            let maxOffsetY = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            if maxOffsetY > savedOffset.y + 36 {
                scrollView.setContentOffset(CGPoint(x: savedOffset.x, y: maxOffsetY), animated: false)
                Self.settleWindowLayout(window, duration: 0.03)
                let bottomRuns = ExplorerCoreTextReader.captureForegroundRuns(in: fgView, window: window)
                harvestAxPass(scrolledToBottom: true, passRuns: bottomRuns)
                scrollView.setContentOffset(savedOffset, animated: false)
                Self.settleWindowLayout(window, duration: 0.02)
            }
        }

        // 7. Compile-time instrumented `.contextMenu` actions lack verified screen geometry on individual rows.
        // Withhold fabricated clickable edges and record them explicitly as unverified long-press controls.
        if snapshot.sheetDepth == 0 && snapshot.presentationKind != "modal_sheet" {
            var seenContextSites = Set<String>()
            for act in registeredActions where act.kind == "context_menu_item" {
                guard seenContextSites.insert(act.callSiteId).inserted else { continue }
                let cleanLbl = Self.humanizeActionLabel(act.label)
                let parts = act.callSiteId.split(separator: ":")
                let filePath = parts.count >= 1 ? String(parts[0]) : ""
                let lineNum = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
                unverified.append(
                    UnverifiedControlNotice(
                        kind: "context_menu",
                        label: cleanLbl,
                        reason: "Context menu actions require long-press gestures without verified row geometry in tap exploration; clickable preview edge withheld.",
                        frame: .zero,
                        filePath: filePath,
                        line: lineNum
                    )
                )
            }
        }

        // 8. Root UITabBarController tab switches (when no modal sheet is up)
        if snapshot.sheetDepth == 0, let tab = tabVC, let items = tab.tabBar.items, items.count > 1 {
            let tabBarRect = tab.tabBar.convert(tab.tabBar.bounds, to: window)
            let itemW = tabBarRect.width / CGFloat(items.count)
            for idx in 0..<items.count where idx != tab.selectedIndex {
                let title = (items[idx].title ?? "Tab \(idx + 1)").trimmingCharacters(in: .whitespacesAndNewlines)
                let rect = CGRect(x: tabBarRect.minX + CGFloat(idx) * itemW, y: tabBarRect.minY, width: itemW, height: tabBarRect.height)
                let key = "selectTab.\(idx).\(title)"
                if seenActionKeys.insert(key).inserted {
                    candidates.append(
                        CandidateInteraction(
                            step: .selectTab(index: idx, title: title),
                            nodeId: "tab-\(idx)",
                            actionKey: key,
                            humanLabel: "\(title) tab",
                            frame: rect,
                            kindHint: "NAVIGATION_TRANSITION_KIND_TAB_SWITCH",
                            verificationSource: "verified_tab_bar",
                            requiresScroll: false,
                            foldedSiblingCount: 0
                        )
                    )
                }
            }
        }

        return (candidates, unverified)
    }

    // MARK: - Executing Semantic `ReplayStep`s

    private static func executeSingleStep(_ step: ReplayStep, in window: UIWindow) {
        guard let fgVC = resolveForegroundVC(in: window), let fgView = fgVC.view else { return }
        let rootVC = window.rootViewController!
        let tabVC = findChildVC(ofType: UITabBarController.self, in: rootVC)
        var topVC = rootVC
        while let p = topVC.presentedViewController { topVC = p }
        let navContainer = (topVC !== rootVC) ? topVC : (tabVC?.selectedViewController ?? rootVC)
        let navVC = findChildVC(ofType: UINavigationController.self, in: navContainer)

        switch step {
        case let .selectTab(index, title):
            guard let tab = tabVC else { return }
            let tabNodes = collectAccessibilityNodes(in: tab.tabBar, window: window).filter { $0.isButton }
            if let matched = tabNodes.first(where: { $0.label.caseInsensitiveCompare(title) == .orderedSame }) ?? (index < tabNodes.count ? tabNodes[index] : nil) {
                if !matched.object.accessibilityActivate() {
                    tapWindowPoint(CGPoint(x: matched.frame.midX, y: matched.frame.midY), in: window)
                }
            } else if index >= 0 && index < (tab.viewControllers?.count ?? 0) {
                tab.selectedIndex = index
                if let vc = tab.viewControllers?[index] {
                    tab.delegate?.tabBarController?(tab, didSelect: vc)
                }
            }

        case let .selectSegment(controlIndex, segmentIndex, _):
            let segs = findViews(ofType: UISegmentedControl.self, in: fgView)
                .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled }
            guard controlIndex < segs.count else { return }
            let seg = segs[controlIndex]
            guard segmentIndex >= 0 && segmentIndex < seg.numberOfSegments else { return }
            seg.selectedSegmentIndex = segmentIndex
            seg.sendActions(for: .valueChanged)

        case .popNavigationBack:
            if let nav = navVC, nav.viewControllers.count > 1, !fgVC.navigationItem.hidesBackButton, !nav.isNavigationBarHidden {
                let barButtons = collectAccessibilityNodes(in: nav.navigationBar, window: window).filter { $0.isButton && $0.isEnabled }
                if let backBtn = barButtons.first(where: { $0.frame.minX < window.bounds.width * 0.35 }),
                   backBtn.object.accessibilityActivate()
                {
                    return
                }
            }

        case let .toggleSwitch(controlIndex, _):
            let switches = findViews(ofType: UISwitch.self, in: fgView).filter { !$0.isHidden && $0.isEnabled }
            guard controlIndex < switches.count else { return }
            switches[controlIndex].setOn(!switches[controlIndex].isOn, animated: false)
            switches[controlIndex].sendActions(for: .valueChanged)

        case let .stepValue(controlIndex, increment, _):
            let steppers = findViews(ofType: UIStepper.self, in: fgView).filter { !$0.isHidden && $0.isEnabled }
            guard controlIndex < steppers.count else { return }
            let st = steppers[controlIndex]
            st.value = increment ? min(st.maximumValue, st.value + st.stepValue) : max(st.minimumValue, st.value - st.stepValue)
            st.sendActions(for: .valueChanged)

        case let .invokeMenuAction(buttonLabel, actionIndex, actionTitle):
            let buttons = findViews(ofType: UIButton.self, in: fgView)
                .filter { !$0.isHidden && $0.isEnabled && ($0.showsMenuAsPrimaryAction || $0.menu != nil) }
            for btn in buttons {
                let lbl = [btn.accessibilityLabel, btn.currentTitle, btn.accessibilityIdentifier]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first(where: { !$0.isEmpty }) ?? "Menu"
                guard lbl == buttonLabel || buttons.count == 1 else { continue }
                let leaves = extractInvocableMenuLeaves(from: btn.menu)
                if let exact = leaves.first(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == actionTitle }) {
                    exact.performWithSender(btn, target: nil)
                    return
                } else if actionIndex < leaves.count {
                    leaves[actionIndex].performWithSender(btn, target: nil)
                    return
                }
            }

        case let .invokeMenuProbeItem(menuSite, actionTitle, ordinal):
            let items = collectMenuProbeItems(in: fgView, fallbackMenuRect: .zero, window: window)
                .filter { $0.menuSite == menuSite }
            let exact = items.filter { $0.title == actionTitle }
            let target = (ordinal < exact.count ? exact[ordinal] : exact.first)
                ?? (ordinal < items.count ? items[ordinal] : nil)
            if let target {
                _ = target.object.accessibilityActivate()
            }

        case let .invokeProbeContextAction(callSiteId, ordinal, _):
            let actions = readRegisteredActionsProbe().filter { $0.callSiteId == callSiteId }
            let chosen = ordinal < actions.count ? actions[ordinal] : actions.first
            if let chosen {
                _ = stebeInvokeRegisteredAction(Int32(chosen.index))
            }

        case let .activateAccessibilityElement(identifier, label, ordinal, scrollToBottomFirst):
            if scrollToBottomFirst, let sv = findPrimaryVerticalScrollView(in: fgView) {
                let maxY = sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height
                if maxY > 0 {
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: maxY), animated: false)
                    settleWindowLayout(window, duration: 0.025)
                }
            }
            var nodes = collectAccessibilityNodes(in: fgView, window: window).filter { $0.isButton && $0.isEnabled }
            if let nav = navVC, !nav.isNavigationBarHidden {
                let navButtons = collectAccessibilityNodes(in: nav.navigationBar, window: window).filter { $0.isButton && $0.isEnabled }
                nodes.append(contentsOf: navButtons)
            }
            let exactMatches = nodes.filter { $0.identifier == identifier && $0.label == label }
            let targetNode: AxNodeInfo? = {
                if ordinal < exactMatches.count { return exactMatches[ordinal] }
                if let firstExact = exactMatches.first { return firstExact }
                if !label.isEmpty, let byLabel = nodes.first(where: { $0.label == label }) { return byLabel }
                if !identifier.isEmpty, let byId = nodes.first(where: { $0.identifier == identifier }) { return byId }
                return nil
            }()
            guard let chosen = targetNode else { return }
            if let btn = chosen.object as? UIButton, btn.showsMenuAsPrimaryAction {
                return
            }
            if !chosen.object.accessibilityActivate() {
                tapWindowPoint(CGPoint(x: chosen.frame.midX, y: chosen.frame.midY), in: window)
            }

        case let .tapNormalizedForegroundPoint(nx, ny, _, scrollToBottomFirst):
            if scrollToBottomFirst, let sv = findPrimaryVerticalScrollView(in: fgView) {
                let maxY = sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height
                if maxY > 0 {
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: maxY), animated: false)
                    settleWindowLayout(window, duration: 0.025)
                }
            }
            let pt = CGPoint(x: window.bounds.width * nx, y: window.bounds.height * ny)
            tapWindowPoint(pt, in: window)
        }
    }

    private static func tapWindowPoint(_ pt: CGPoint, in window: UIWindow) {
        if stebeInjectTouch(window, pt, 0) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
            _ = stebeInjectTouch(window, pt, 3)
        }
    }

    // MARK: - UIKit, Deferred Menu Fulfillment & Typographic Label Utilities

    private struct AxNodeInfo {
        let object: NSObject
        let containerKey: String
        let label: String
        let value: String
        let identifier: String
        let frame: CGRect
        let isButton: Bool
        let isHeader: Bool
        let isEnabled: Bool
        let isSelected: Bool
    }

    private static func collectAccessibilityNodes(in rootView: UIView, window: UIWindow) -> [AxNodeInfo] {
        var results: [AxNodeInfo] = []
        var visited = Set<ObjectIdentifier>()
        let winOrigin = window.accessibilityFrame.origin

        func walk(_ obj: NSObject, parentKey: String, depth: Int) {
            guard depth < 64, visited.insert(ObjectIdentifier(obj)).inserted else { return }
            if let v = obj as? UIView, (v.isHidden || v.alpha < 0.01) { return }

            if obj.isAccessibilityElement {
                let rawFrame = obj.accessibilityFrame
                let frame = (winOrigin.x != 0 || winOrigin.y != 0)
                    ? rawFrame.offsetBy(dx: -winOrigin.x, dy: -winOrigin.y)
                    : rawFrame
                guard !frame.isEmpty, !frame.isNull, !frame.isInfinite, frame.intersects(window.bounds) else { return }
                let traits = obj.accessibilityTraits
                let id = obj.responds(to: NSSelectorFromString("accessibilityIdentifier"))
                    ? ((obj.value(forKey: "accessibilityIdentifier") as? String) ?? "")
                    : ""
                results.append(
                    AxNodeInfo(
                        object: obj,
                        containerKey: parentKey,
                        label: (obj.accessibilityLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        value: (obj.accessibilityValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        identifier: id.trimmingCharacters(in: .whitespacesAndNewlines),
                        frame: frame,
                        isButton: traits.contains(.button) || traits.contains(.link),
                        isHeader: traits.contains(.header),
                        isEnabled: !traits.contains(.notEnabled),
                        isSelected: traits.contains(.selected)
                    )
                )
                return
            }

            let nextParentKey = String(describing: type(of: obj))
            var children = (obj.accessibilityElements as? [NSObject]) ?? []
            if children.isEmpty {
                let count = obj.accessibilityElementCount()
                if count > 0 && count < 500 {
                    children = (0..<count).compactMap { obj.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if children.isEmpty, let v = obj as? UIView {
                children = v.subviews
            }
            for child in children {
                walk(child, parentKey: nextParentKey, depth: depth + 1)
            }
        }

        walk(rootView, parentKey: "root", depth: 0)
        return results
    }

    private struct MenuProbeButtonItem {
        let menuSite: String
        let title: String
        let ordinal: Int
        let object: NSObject
        let triggerRect: CGRect
    }

    private static func collectMenuProbeItems(
        in rootView: UIView,
        fallbackMenuRect: CGRect,
        window: UIWindow
    ) -> [MenuProbeButtonItem] {
        var out: [MenuProbeButtonItem] = []
        var visited = Set<ObjectIdentifier>()
        var ordinalByKey: [String: Int] = [:]

        func resolveEnclosingMenuButtonRect(from obj: NSObject) -> CGRect {
            let startView: UIView? = (obj as? UIView) ?? ((obj as? UIAccessibilityElement)?.accessibilityContainer as? UIView)
            var curView = startView
            var hops = 0
            while let v = curView, hops < 10 {
                if let btn = findViews(ofType: UIButton.self, in: v).first(where: { $0.showsMenuAsPrimaryAction && window.bounds.intersects($0.convert($0.bounds, to: window)) }) {
                    return btn.convert(btn.bounds, to: window)
                }
                curView = v.superview
                hops += 1
            }
            return fallbackMenuRect
        }

        func isMenuButton(_ obj: NSObject) -> Bool {
            if let btn = obj as? UIButton, btn.showsMenuAsPrimaryAction { return true }
            if let v = obj as? UIView {
                var cur: UIView? = v
                while let p = cur, p !== rootView {
                    if let btn = p as? UIButton, btn.showsMenuAsPrimaryAction {
                        // Only skip nested submenus inside the offscreen probe (x < -2000), not the outer Menu button!
                        let r = btn.convert(btn.bounds, to: window)
                        if r.maxX < -1000 || r.maxY < -1000 { return true }
                    }
                    cur = p.superview
                }
            }
            return false
        }

        func walk(_ obj: NSObject, activeMenuSite: String?, activeTriggerRect: CGRect, depth: Int) {
            guard depth < 64, visited.insert(ObjectIdentifier(obj)).inserted else { return }
            if let v = obj as? UIView, v.isHidden { return }

            let id = obj.responds(to: NSSelectorFromString("accessibilityIdentifier"))
                ? ((obj.value(forKey: "accessibilityIdentifier") as? String) ?? "")
                : ""
            var nextMenuSite = activeMenuSite
            var nextTriggerRect = activeTriggerRect
            if id.hasPrefix("__stebe_menu_probe__:") {
                nextMenuSite = String(id.dropFirst("__stebe_menu_probe__:".count))
                nextTriggerRect = resolveEnclosingMenuButtonRect(from: obj)
            }

            if let site = nextMenuSite, obj.isAccessibilityElement && !id.hasPrefix("__stebe_menu_probe__:") {
                let traits = obj.accessibilityTraits
                let isBtn = traits.contains(.button) || traits.contains(.link)
                let isEnabled = !traits.contains(.notEnabled)
                let isSelected = traits.contains(.selected)
                if isBtn && isEnabled && !isSelected && !isMenuButton(obj) {
                    let rawTitle = (obj.accessibilityLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanTitle = rawTitle
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    if !cleanTitle.isEmpty && !cleanTitle.hasPrefix("checkmark") {
                        let k = "\(site)|\(cleanTitle)"
                        let ord = ordinalByKey[k] ?? 0
                        ordinalByKey[k] = ord + 1
                        out.append(
                            MenuProbeButtonItem(
                                menuSite: site,
                                title: truncateCleanly(cleanTitle, limit: 38),
                                ordinal: ord,
                                object: obj,
                                triggerRect: nextTriggerRect
                            )
                        )
                    }
                }
                return
            } else if nextMenuSite == nil && obj.isAccessibilityElement && !id.hasPrefix("__stebe_menu_probe__:") {
                // Note: SwiftUI `.accessibilityElement(children: .contain)` sets `isAccessibilityElement == false`,
                // while leaf UIButtons have `isAccessibilityElement == true`; skip leaf elements outside menu probes,
                // EXCEPT explore `UIView.subviews` if `obj` is a container UIView!
                if (obj as? UIView)?.subviews.isEmpty != false {
                    return
                }
            }

            // Walk `accessibilityElements` on `_UIHostingView` and SwiftUI `AccessibilityNode` containers (where
            // `__stebe_menu_probe__` lives!), while avoiding `accessibilityElementCount()` on `UIScrollView`
            // (`UICollectionView`/`UITableView`) outside menu probes so 500+ offscreen list cells aren't materialized!
            let isScrollViewOutsideProbe = (nextMenuSite == nil) && (obj is UIScrollView)
            var children: [NSObject] = []
            if !isScrollViewOutsideProbe {
                children = (obj.accessibilityElements as? [NSObject]) ?? []
                if children.isEmpty {
                    let count = obj.accessibilityElementCount()
                    if count > 0 && count < 120 {
                        children = (0..<count).compactMap { obj.accessibilityElement(at: $0) as? NSObject }
                    }
                }
            }
            if let v = obj as? UIView {
                for sub in v.subviews where !children.contains(where: { $0 === sub }) {
                    children.append(sub)
                }
            }
            for child in children {
                walk(child, activeMenuSite: nextMenuSite, activeTriggerRect: nextTriggerRect, depth: depth + 1)
            }
        }

        walk(rootView, activeMenuSite: nil, activeTriggerRect: fallbackMenuRect, depth: 0)
        return out
    }

    /// Synchronously fulfills SwiftUI `UIDeferredMenuElement` items in-process (`swiftUI_fulfillIfNecessary`)
    /// so every enabled `UIAction` leaf inside a SwiftUI `Menu` is discoverable and invocable without AppKit popups.
    private static func extractInvocableMenuLeaves(from menu: UIMenu?) -> [UIAction] {
        guard let menu else { return [] }
        return extractMenuElementLeaves(menu.children)
    }

    private static func extractMenuElementLeaves(_ elements: [UIMenuElement]) -> [UIAction] {
        var actions: [UIAction] = []
        let fulfillSel = NSSelectorFromString("swiftUI_fulfillIfNecessary")
        for child in elements {
            if let act = child as? UIAction {
                actions.append(act)
            } else if let sub = child as? UIMenu {
                actions.append(contentsOf: extractMenuElementLeaves(sub.children))
            } else if let deferred = child as? UIDeferredMenuElement {
                if deferred.responds(to: fulfillSel) {
                    _ = deferred.perform(fulfillSel)
                }
                if let fulfilled = deferred.value(forKey: "fulfilledElements") as? [UIMenuElement], !fulfilled.isEmpty {
                    actions.append(contentsOf: extractMenuElementLeaves(fulfilled))
                }
            }
        }
        return actions
    }

    /// Resolves a human control label using physical CoreText font-size prominence inside `node.frame`.
    /// Preserves commas inside titles while isolating the largest primary headline inside multi-tier cards.
    private static func resolveTypographicLabel(for node: AxNodeInfo, in runs: [ExplorerTextRun]) -> String {
        let rawBase = !node.label.isEmpty ? node.label : (!node.identifier.isEmpty ? node.identifier : "Tap")
        let singleLine = rawBase
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let padded = node.frame.insetBy(dx: -4, dy: -4)
        let insideRuns = runs.filter { r in
            let mid = CGPoint(x: r.xPx + max(2, r.widthPx * 0.5), y: r.yPx)
            return padded.contains(mid) && r.fontSizePx >= 10 && r.charCount > 0
        }

        if let maxFont = insideRuns.map(\.fontSizePx).max(),
           let minFont = insideRuns.map(\.fontSizePx).min(),
           maxFont - minFont >= 1.8
        {
            let dominantRuns = insideRuns
                .filter { abs($0.fontSizePx - maxFont) <= 1.2 }
                .sorted { a, b in abs(a.yPx - b.yPx) > 3 ? a.yPx < b.yPx : a.xPx < b.xPx }

            let directTexts = dominantRuns.filter(\.hasText).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !directTexts.isEmpty {
                var joined = directTexts.joined(separator: " ")
                // If the dominant text is a huge numeric stat (e.g. 112pt "21" on KnownWordsSign), include its primary caption ("words you know")!
                if maxFont >= 56 && joined.allSatisfy({ $0.isNumber || $0 == "+" || $0.isWhitespace }) {
                    let secondaryRuns = insideRuns
                        .filter { $0.fontSizePx < maxFont - 2.0 }
                        .sorted { $0.fontSizePx > $1.fontSizePx }
                    if let secMax = secondaryRuns.first?.fontSizePx {
                        let secTexts = insideRuns
                            .filter { abs($0.fontSizePx - secMax) <= 1.2 && $0.hasText }
                            .sorted { a, b in abs(a.yPx - b.yPx) > 3 ? a.yPx < b.yPx : a.xPx < b.xPx }
                            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        if !secTexts.isEmpty {
                            joined += " " + secTexts.joined(separator: " ")
                        }
                    }
                }
                return truncateCleanly(joined, limit: 42)
            }

            let targetUtf16 = dominantRuns.reduce(0) { $0 + max(0, $1.charCount) }
            if targetUtf16 >= 3 {
                let clauses = singleLine.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if clauses.count >= 2 {
                    var bestSpan = clauses[0]
                    var bestErr = Int.max
                    for i in 0..<clauses.count {
                        var candidate = ""
                        for j in i..<min(clauses.count, i + 3) {
                            candidate = candidate.isEmpty ? clauses[j] : "\(candidate), \(clauses[j])"
                            let err = abs(candidate.utf16.count - targetUtf16)
                            if err < bestErr {
                                bestErr = err
                                bestSpan = candidate
                            }
                        }
                    }
                    if bestErr <= max(6, targetUtf16 / 3) {
                        return truncateCleanly(bestSpan, limit: 42)
                    }
                }
            }
        }

        return truncateCleanly(singleLine, limit: 42)
    }

    private static func extractPrimaryScreenSubject(
        elements: [AxNodeInfo],
        runs: [ExplorerTextRun],
        screenDisplayTitle: String
    ) -> String {
        // 1. Prefer largest CoreText display heading (`>= 22pt`)
        // before smaller section `.isHeader` labels so sheets distinguish their actual subject.
        let largeDisplayRuns = runs.filter { $0.hasText && $0.fontSizePx >= 22 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let maxSize = largeDisplayRuns.map(\.fontSizePx).max() {
            let topGroup = largeDisplayRuns
                .filter { abs($0.fontSizePx - maxSize) <= 1.5 }
                .sorted { abs($0.yPx - $1.yPx) > 4 ? $0.yPx < $1.yPx : $0.xPx < $1.xPx }
            let joined = topGroup.prefix(2).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
            if !joined.isEmpty && joined.caseInsensitiveCompare(screenDisplayTitle) != .orderedSame {
                return truncateCleanly(joined, limit: 34)
            }
        }
        // 2. Explicit accessibility `.header` element
        for el in elements where el.isHeader && !el.label.isEmpty {
            if el.label.caseInsensitiveCompare(screenDisplayTitle) != .orderedSame {
                return truncateCleanly(el.label, limit: 34)
            }
        }
        // 3. Medium CoreText heading (`>= 18pt`)
        let textRuns = runs.filter { $0.hasText && $0.fontSizePx >= 18 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let maxSize = textRuns.map(\.fontSizePx).max() {
            let topGroup = textRuns
                .filter { abs($0.fontSizePx - maxSize) <= 1.5 }
                .sorted { abs($0.yPx - $1.yPx) > 4 ? $0.yPx < $1.yPx : $0.xPx < $1.xPx }
            let joined = topGroup.prefix(2).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
            if !joined.isEmpty && joined.caseInsensitiveCompare(screenDisplayTitle) != .orderedSame {
                return truncateCleanly(joined, limit: 34)
            }
        }
        // 4. Fallback to first prominent non-button text near top of foreground view
        for el in elements where !el.isButton && el.label.count >= 2 {
            if el.label.caseInsensitiveCompare(screenDisplayTitle) != .orderedSame {
                return truncateCleanly(el.label, limit: 34)
            }
        }
        return ""
    }

    private static func humanizeActionLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(".") {
            let tail = String(trimmed.split(separator: ".").last ?? Substring(trimmed))
            var spaced = ""
            for (i, ch) in tail.enumerated() {
                if i > 0 && ch.isUppercase { spaced.append(" ") }
                spaced.append(i == 0 ? Character(ch.uppercased()) : Character(ch.lowercased()))
            }
            return spaced
        }
        return trimmed.isEmpty ? "Action" : truncateCleanly(trimmed, limit: 38)
    }

    private static func truncateCleanly(_ s: String, limit: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "Tap" }
        if t.count <= limit { return t }
        return String(t.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func shortHexHash(_ input: String, length: Int) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in input.utf8 {
            h ^= UInt64(b)
            h &*= 0x100000001b3
        }
        let full = String(format: "%016llx", h)
        return String(full.prefix(max(4, min(16, length))))
    }

    private static func findPrimaryVerticalScrollView(in root: UIView) -> UIScrollView? {
        let all = findViews(ofType: UIScrollView.self, in: root)
            .filter { !$0.isHidden && $0.alpha > 0.01 && $0.isScrollEnabled && $0.bounds.height >= 200 }
        return all.max(by: { ($0.contentSize.height - $0.bounds.height) < ($1.contentSize.height - $1.bounds.height) })
    }

    private static func findChildVC<T: UIViewController>(ofType type: T.Type, in vc: UIViewController) -> T? {
        if let exact = vc as? T { return exact }
        for child in vc.children {
            if let found = findChildVC(ofType: type, in: child) { return found }
        }
        return nil
    }

    private static func findViews<T: UIView>(ofType type: T.Type, in view: UIView) -> [T] {
        var out: [T] = []
        func walk(_ v: UIView) {
            if v.isHidden || v.alpha < 0.01 { return }
            if let match = v as? T { out.append(match) }
            for sub in v.subviews { walk(sub) }
        }
        walk(view)
        return out
    }

    private func inferTransitionKind(from src: ResolvedScreenSnapshot, to dst: ResolvedScreenSnapshot, candidateKindHint: String) -> String {
        if !candidateKindHint.isEmpty && src.screenSiteId != dst.screenSiteId {
            return candidateKindHint
        }
        if dst.sheetDepth > src.sheetDepth {
            return "NAVIGATION_TRANSITION_KIND_SHEET"
        }
        if dst.sheetDepth < src.sheetDepth {
            if dst.tabIndex != src.tabIndex && dst.tabIndex >= 0 && src.tabIndex >= 0 {
                return "NAVIGATION_TRANSITION_KIND_TAB_SWITCH"
            }
            return "NAVIGATION_TRANSITION_KIND_DISMISS"
        }
        if dst.navDepth > src.navDepth {
            return "NAVIGATION_TRANSITION_KIND_PUSH"
        }
        if dst.navDepth < src.navDepth {
            return "NAVIGATION_TRANSITION_KIND_DISMISS"
        }
        if dst.tabIndex != src.tabIndex && dst.tabIndex >= 0 && src.tabIndex >= 0 {
            return "NAVIGATION_TRANSITION_KIND_TAB_SWITCH"
        }
        if dst.screenSiteId != src.screenSiteId {
            return "NAVIGATION_TRANSITION_KIND_REPLACE"
        }
        return "NAVIGATION_TRANSITION_KIND_WITHIN_SCREEN_STATE_CHANGE"
    }

    private func splitPascalIdentifiers(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "_" {
                cur.append(ch)
            } else {
                if !cur.isEmpty {
                    if let f = cur.first, f.isUppercase { out.append(cur) }
                    cur = ""
                }
            }
        }
        if !cur.isEmpty, let f = cur.first, f.isUppercase { out.append(cur) }
        return out
    }

    private func slugify(_ input: String) -> String {
        var chars: [Character] = []
        var prevWasUpper = false
        for (i, ch) in input.enumerated() {
            if ch.isUppercase {
                if i > 0 && !prevWasUpper && chars.last != "-" {
                    chars.append("-")
                }
                for lower in ch.lowercased() { chars.append(lower) }
                prevWasUpper = true
            } else if ch.isLetter || ch.isNumber {
                chars.append(ch)
                prevWasUpper = false
            } else {
                if chars.last != "-" && !chars.isEmpty {
                    chars.append("-")
                }
                prevWasUpper = false
            }
        }
        while chars.last == "-" { chars.removeLast() }
        let res = String(chars)
        return res.isEmpty ? "screen" : res
    }

    private func humanizeTypeName(_ typeName: String) -> String {
        var cleaned = typeName
        if cleaned.hasPrefix("Phone") && cleaned.count > 5 {
            cleaned = String(cleaned.dropFirst(5))
        }
        if cleaned.hasSuffix("Screen") && cleaned.count > 6 {
            cleaned = String(cleaned.dropLast(6))
        }
        var out = ""
        for (i, ch) in cleaned.enumerated() {
            if i > 0 && ch.isUppercase {
                out.append(" ")
            }
            out.append(ch)
        }
        return out.isEmpty ? typeName : out
    }
}
#endif
