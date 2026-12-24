// Zero-wrapper scenario contract for Stebe Primitives 1 & 2.
// Application SwiftUI views require ZERO `import Stebe`, ZERO custom `Button`/`Picker`/`Text` wrappers,
// ZERO `.screenIdentity` modifiers, and ZERO duplicated option or transition tables.

import Foundation
import SwiftUI

public struct StebeActiveScreenHint: Equatable, Sendable {
    public let swiftTypeName: String
    public let displayTitle: String
    public let stateIdentifier: String
    public let stateTitle: String

    public init(
        swiftTypeName: String,
        displayTitle: String,
        stateIdentifier: String = "default",
        stateTitle: String = "Default"
    ) {
        self.swiftTypeName = swiftTypeName
        self.displayTitle = displayTitle
        self.stateIdentifier = stateIdentifier
        self.stateTitle = stateTitle
    }
}

public struct StebeScenarioSession: @unchecked Sendable {
    public let rootView: AnyView
    public let modelStateSummary: (@MainActor () -> String)?
    public let activeScreenHint: (@MainActor () -> StebeActiveScreenHint?)?

    public init<Content: View>(
        @ViewBuilder rootView: () -> Content,
        modelStateSummary: (@MainActor () -> String)? = nil,
        activeScreenHint: (@MainActor () -> StebeActiveScreenHint?)? = nil
    ) {
        self.rootView = AnyView(rootView())
        self.modelStateSummary = modelStateSummary
        self.activeScreenHint = activeScreenHint
    }
}

public struct StebeScenario: @unchecked Sendable {
    public let scenarioIdentifier: String
    public let displayTitle: String
    public let descriptionText: String
    public let pinnedClockISO8601: String
    public let exploreTransitions: Bool
    public let maxExplorationDepth: Int
    public let maxExploredStates: Int
    public let applicationSupportSeedFiles: [String: Data]
    public let makeSession: @MainActor () -> StebeScenarioSession

    public init(
        id scenarioIdentifier: String,
        title displayTitle: String,
        description descriptionText: String = "",
        pinnedClockISO8601: String = "2026-12-24T09:41:00Z",
        exploreTransitions: Bool = true,
        maxExplorationDepth: Int = 5,
        maxExploredStates: Int = 36,
        applicationSupportSeedFiles: [String: Data] = [:],
        makeSession: @escaping @MainActor () -> StebeScenarioSession
    ) {
        self.scenarioIdentifier = scenarioIdentifier
        self.displayTitle = displayTitle
        self.descriptionText = descriptionText
        self.pinnedClockISO8601 = pinnedClockISO8601
        self.exploreTransitions = exploreTransitions
        self.maxExplorationDepth = maxExplorationDepth
        self.maxExploredStates = maxExploredStates
        self.applicationSupportSeedFiles = applicationSupportSeedFiles
        self.makeSession = makeSession
    }
}

public struct StebeDeclaredFlow: Codable, Sendable {
    public let flowIdentifier: String
    public let displayTitle: String
    public let entryScreenSiteIdentifier: String

    public init(flowIdentifier: String, displayTitle: String, entryScreenSiteIdentifier: String) {
        self.flowIdentifier = flowIdentifier
        self.displayTitle = displayTitle
        self.entryScreenSiteIdentifier = entryScreenSiteIdentifier
    }
}

public protocol StebeApplicationScenarios {
    init()

    var applicationIdentifier: String { get }
    var applicationDisplayName: String { get }
    var defaultScenarioIdentifier: String { get }
    var scenarios: [StebeScenario] { get }
    var declaredFlows: [StebeDeclaredFlow] { get }
}

public extension StebeApplicationScenarios {
    var declaredFlows: [StebeDeclaredFlow] { [] }
}

// MARK: - AST-Populated Copy Provenance Lookup for LiveLayerToHtmlFragmentExporter

public struct EditableCopyValue: Hashable, Sendable {
    public let key: String
    public let defaultText: String
    public let sourceFile: String
    public let sourceLine: Int

    public init(key: String, defaultText: String, sourceFile: String, sourceLine: Int) {
        self.key = key
        self.defaultText = defaultText
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
    }
}

public struct ElementSourceMetadataPayload: Codable, Sendable {
    public let nodeId: String
    public let parentNodeId: String
    public let swiftComponentName: String
    public let visualOrigin: String
    public let textSourceKind: String
    public let copyKey: String
    public let sourceFile: String
    public let sourceLine: UInt32
    public let sourceColumn: UInt32
    public let endLine: UInt32
    public let endColumn: UInt32
    public let horizontalAlignmentMode: String
    public let isInteractive: Bool
    public let designTokenNames: [String]
}

/// Populated automatically from `SwiftSyntaxAnalyzer`'s `ast_analysis.json` so rendered text layers
/// carry `data-copy-key`, `data-file`, and `data-line` provenance with zero view wrappers.
public final class EditableCopyRuntimeStore: @unchecked Sendable {
    public static let shared = EditableCopyRuntimeStore()

    private let lock = NSLock()
    private var byRenderedText: [String: EditableCopyValue] = [:]

    public init() {}

    public func registerAstCopyDefinitions(_ items: [EditableCopyValue]) {
        lock.lock()
        for item in items {
            let trimmed = item.defaultText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Prefer named Copy.* symbols over inline file:line literals when both exist.
            if let existing = byRenderedText[trimmed], !existing.key.contains(":") && item.key.contains(":") {
                continue
            }
            byRenderedText[trimmed] = item
        }
        lock.unlock()
    }

    public func lookupProvenance(forRenderedText text: String) -> EditableCopyValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return byRenderedText[trimmed]
    }
}
