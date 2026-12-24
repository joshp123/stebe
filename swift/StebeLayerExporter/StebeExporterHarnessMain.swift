// Headless Mac Catalyst scene delegate driving BOTH:
//   1. MountedGraphExplorer (single-source BFS over real mounted SwiftUI views)
//   2. LiveLayerToHtmlFragmentExporter (lossless CoreText HTML + ground-truth PNG)
//
// Mounts and replays each unique `(scenarioId, screenSiteId, stateId)` ONCE, then switches
// `(deviceProfile, appearance, dynamicTypePreset)` traits live in-place across all variants —
// cutting cold mounts 8x, keeping memory flat, and testing real responsive SwiftUI re-layout.

import Foundation
import Observation
import SwiftUI
import UIKit

public struct ExporterSessionPlan {
    public let compiledManifestData: Data?
    public let renderJobs: [ScreenRenderJob]

    public init(compiledManifestData: Data?, renderJobs: [ScreenRenderJob]) {
        self.compiledManifestData = compiledManifestData
        self.renderJobs = renderJobs
    }
}

public enum StebeExporterJobRegistry {
    public nonisolated(unsafe) static var sessionPlanner: (@MainActor (UIWindow) -> ExporterSessionPlan)?
    public nonisolated(unsafe) static var renderJobsProvider: (@MainActor () -> [ScreenRenderJob])?
    public nonisolated(unsafe) static var compiledManifestProvider: (@MainActor () -> Data?)?
    public nonisolated(unsafe) static var defaultOutputDirectoryPath: String = "/tmp/stebe-layer-export"
}

@MainActor
@Observable
private final class LiveVariantEnvironmentBox {
    var dynamicTypeSize: DynamicTypeSize = .large
    var colorScheme: ColorScheme = .light
}

private struct LiveVariantEnvironmentHost<Content: View>: View {
    let box: LiveVariantEnvironmentBox
    let content: Content

    var body: some View {
        content
            .environment(\.dynamicTypeSize, box.dynamicTypeSize)
            .environment(\.colorScheme, box.colorScheme)
            .preferredColorScheme(box.colorScheme)
    }
}

@MainActor
public final class StebeExporterSceneDelegate: UIResponder, UIWindowSceneDelegate {
    private var phoneWindow: PhoneWindow?
    private let exporter = LiveLayerToHtmlFragmentExporter()
    private var pendingJobs: [ScreenRenderJob] = []
    private var compiledManifestData: Data?
    private var exportedSummaries: [ExportedScreenArtifactSummary] = []
    private var outputDirectoryUrl: URL!
    private var runStartTime = Date()

    private var activeMountedStateGroupKey: String = ""
    private let envBox = LiveVariantEnvironmentBox()

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        InvisibleCatalystHost.configureSceneHeadlessState()
        guard let windowScene = scene as? UIWindowScene else {
            fputs("stebe-layer-exporter: expected UIWindowScene\n", stderr)
            exit(1)
        }

        outputDirectoryUrl = resolveOutputDirectoryUrl()
        do {
            try FileManager.default.createDirectory(at: outputDirectoryUrl, withIntermediateDirectories: true)
        } catch {
            fputs("stebe-layer-exporter: failed to create output dir \(outputDirectoryUrl.path): \(error)\n", stderr)
            exit(1)
        }
        exporter.assetOutputDirectoryUrl = outputDirectoryUrl.appendingPathComponent("assets", isDirectory: true)

        UIView.setAnimationsEnabled(false)

        let window = PhoneWindow(windowScene: windowScene)
        let defaultProfile = RenderDeviceProfile.iphone17Pro
        IphoneSystemColourPalette.activeDisplayScale = CGFloat(defaultProfile.pixelScale)
        window.frame = CGRect(x: 0, y: 0, width: defaultProfile.logicalWidthPt, height: defaultProfile.logicalHeightPt)
        window.simulatedSafeAreaInsets = defaultProfile.safeAreaInsetsPt.uiEdgeInsets
        window.traitOverrides.userInterfaceIdiom = .phone
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.displayScale = CGFloat(defaultProfile.pixelScale)
        window.traitOverrides.activeAppearance = .active
        window.traitOverrides.preferredContentSizeCategory = .large
        window.overrideUserInterfaceStyle = .light
        window.tintAdjustmentMode = .normal
        self.phoneWindow = window
        self.runStartTime = Date()

        if let planner = StebeExporterJobRegistry.sessionPlanner {
            let plan = planner(window)
            self.compiledManifestData = plan.compiledManifestData
            self.pendingJobs = plan.renderJobs
        } else {
            self.compiledManifestData = StebeExporterJobRegistry.compiledManifestProvider?()
            self.pendingJobs = StebeExporterJobRegistry.renderJobsProvider?() ?? []
        }

        if pendingJobs.isEmpty {
            fputs("stebe-layer-exporter: no render jobs produced\n", stderr)
            exit(1)
        }

        runAllJobsSynchronously()
        finishRunAndExit()
    }

    private func resolveOutputDirectoryUrl() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let explicit = env["STEBE_EXPORT_OUTPUT_DIR"], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        let args = CommandLine.arguments
        if let flagIdx = args.firstIndex(of: "--output-dir"), flagIdx + 1 < args.count {
            return URL(fileURLWithPath: args[flagIdx + 1], isDirectory: true)
        }
        return URL(fileURLWithPath: StebeExporterJobRegistry.defaultOutputDirectoryPath, isDirectory: true)
    }

    private func applyWindowVariantTraits(_ job: ScreenRenderJob, on window: PhoneWindow) {
        let profile = job.deviceProfile
        IphoneSystemColourPalette.activeDisplayScale = CGFloat(profile.pixelScale)

        window.frame = CGRect(x: 0, y: 0, width: profile.logicalWidthPt, height: profile.logicalHeightPt)
        window.simulatedSafeAreaInsets = profile.safeAreaInsetsPt.uiEdgeInsets
        window.traitOverrides.userInterfaceIdiom = .phone
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.displayScale = CGFloat(profile.pixelScale)
        window.traitOverrides.activeAppearance = .active
        window.traitOverrides.preferredContentSizeCategory = job.dynamicTypePreset.uiContentSizeCategory
        window.traitOverrides.userInterfaceStyle = job.appearance.uiInterfaceStyle
        window.overrideUserInterfaceStyle = job.appearance.uiInterfaceStyle
        window.tintAdjustmentMode = .normal
        InvisibleCatalystHost.applyAppKitAppearance(isDark: job.appearance == .dark)

        envBox.dynamicTypeSize = job.dynamicTypePreset.swiftUiDynamicTypeSize
        envBox.colorScheme = job.appearance == .dark ? .dark : .light

        if let hc = window.rootViewController {
            hc.view.frame = window.bounds
            hc.additionalSafeAreaInsets = UIEdgeInsets(
                top: 0,
                left: 0,
                bottom: profile.safeAreaInsetsPt.bottom,
                right: 0
            )
            propagateAppearanceTraitsRecursively(from: hc, style: job.appearance.uiInterfaceStyle, contentSize: job.dynamicTypePreset.uiContentSizeCategory)
        }
    }

    private func propagateAppearanceTraitsRecursively(
        from vc: UIViewController,
        style: UIUserInterfaceStyle,
        contentSize: UIContentSizeCategory
    ) {
        vc.overrideUserInterfaceStyle = style
        vc.traitOverrides.userInterfaceStyle = style
        vc.traitOverrides.preferredContentSizeCategory = contentSize
        vc.presentationController?.traitOverrides.userInterfaceStyle = style
        vc.viewIfLoaded?.overrideUserInterfaceStyle = style
        vc.viewIfLoaded?.setNeedsLayout()
        for child in vc.children {
            propagateAppearanceTraitsRecursively(from: child, style: style, contentSize: contentSize)
        }
        if let presented = vc.presentedViewController {
            propagateAppearanceTraitsRecursively(from: presented, style: style, contentSize: contentSize)
        }
    }

    private func settleHierarchyLayout(on window: PhoneWindow, duration: TimeInterval) {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: duration))
        window.layoutIfNeeded()
        var cur = window.rootViewController
        while let presented = cur?.presentedViewController {
            presented.view.setNeedsLayout()
            presented.view.layoutIfNeeded()
            cur = presented
        }
        InvisibleCatalystHost.hideAllAppKitWindows()
    }

    private func runAllJobsSynchronously() {
        guard let window = phoneWindow else {
            fputs("stebe-layer-exporter: PhoneWindow unexpectedly nil\n", stderr)
            exit(1)
        }

        for job in pendingJobs {
            autoreleasepool {
                let stateGroupKey = "\(job.scenarioId)|\(job.screenSiteId)|\(job.stateId)"
                let needsFreshMount = (stateGroupKey != activeMountedStateGroupKey) || (window.rootViewController == nil)

                if needsFreshMount {
                    if window.rootViewController?.presentedViewController != nil {
                        window.rootViewController?.dismiss(animated: false)
                    }
                    window.rootViewController = nil
                    InvisibleCatalystHost.resetIsolatedAppStorageDefaults()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))

                    // Mount & replay at baseline device geometry first so replay coordinates/scrolls match exploration 100%,
                    // then switch traits in-place for each variant!
                    applyWindowVariantTraits(job, on: window)
                    let wrappedRoot = LiveVariantEnvironmentHost(box: envBox, content: job.viewBuilder())
                    let hostingController = UIHostingController(rootView: wrappedRoot)
                    hostingController.view.frame = window.bounds
                    hostingController.view.backgroundColor = .clear
                    hostingController.additionalSafeAreaInsets = UIEdgeInsets(
                        top: 0,
                        left: 0,
                        bottom: job.deviceProfile.safeAreaInsetsPt.bottom,
                        right: 0
                    )
                    window.rootViewController = hostingController
                    window.makeKeyAndVisible()
                    settleHierarchyLayout(on: window, duration: 0.025)

                    if let hook = job.afterMountHook {
                        hook(window)
                    }
                    activeMountedStateGroupKey = stateGroupKey
                    settleHierarchyLayout(on: window, duration: max(0.02, job.settleDelaySeconds))
                } else {
                    applyWindowVariantTraits(job, on: window)
                    settleHierarchyLayout(on: window, duration: 0.022)
                }

                let result = exporter.export(
                    window: window,
                    job: job,
                    expectedSourceTexts: []
                )
                writeArtifacts(result: result, job: job)
            }
        }

        if window.rootViewController?.presentedViewController != nil {
            window.rootViewController?.dismiss(animated: false)
        }
        window.rootViewController = nil
    }

    private func writeArtifacts(result: ExportedScreenFragmentResult, job: ScreenRenderJob) {
        let stem = job.artifactStem
        let htmlFilename = "\(stem).fragment.html"
        let jsonFilename = "\(stem).element_boxes.json"
        let pngFilename = "\(stem).reference.png"

        let htmlUrl = outputDirectoryUrl.appendingPathComponent(htmlFilename)
        let jsonUrl = outputDirectoryUrl.appendingPathComponent(jsonFilename)
        let pngUrl = outputDirectoryUrl.appendingPathComponent(pngFilename)

        do {
            try Data(result.fragmentHtml.utf8).write(to: htmlUrl, options: .atomic)

            if let pngData = result.referencePngData {
                try pngData.write(to: pngUrl, options: .atomic)
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonData = try encoder.encode(result.elementBoxes)
            try jsonData.write(to: jsonUrl, options: .atomic)

            exportedSummaries.append(
                ExportedScreenArtifactSummary(
                    screen_site_id: job.screenSiteId,
                    state_id: job.stateId,
                    device_profile_id: job.deviceProfile.profileId,
                    appearance: job.appearance.rawValue,
                    dynamic_type_size: job.dynamicTypePreset.rawValue,
                    scenario_id: job.scenarioId,
                    fragment_html_path: htmlFilename,
                    element_boxes_json_path: jsonFilename,
                    reference_png_path: result.referencePngData != nil ? pngFilename : "",
                    missing_expected_texts: result.missingExpectedTexts,
                    content_hash: result.contentHash,
                    html_byte_count: result.fragmentHtml.utf8.count,
                    element_box_count: result.elementBoxes.elements.count,
                    vector_text_count: result.vectorTextCount,
                    vector_path_count: result.vectorPathCount,
                    gpu_fallback_slice_count: result.gpuFallbackSliceCount,
                    export_duration_ms: result.exportDurationMs
                )
            )
        } catch {
            fputs("stebe-layer-exporter: failed writing artifacts for \(stem): \(error)\n", stderr)
            exit(1)
        }
    }

    private func finishRunAndExit() {
        if let manifestData = compiledManifestData {
            let compiledManifestUrl = outputDirectoryUrl.appendingPathComponent("derived_runtime_manifest.json")
            do {
                try manifestData.write(to: compiledManifestUrl, options: .atomic)
            } catch {
                fputs("stebe-layer-exporter: failed writing derived_runtime_manifest.json: \(error)\n", stderr)
                exit(1)
            }
        }

        let manifestUrl = outputDirectoryUrl.appendingPathComponent("render_manifest.json")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(exportedSummaries)
            try data.write(to: manifestUrl, options: .atomic)
        } catch {
            fputs("stebe-layer-exporter: failed writing render_manifest.json: \(error)\n", stderr)
            exit(1)
        }

        let totalMs = Int(Date().timeIntervalSince(runStartTime) * 1000)
        print("stebe-layer-exporter: exported \(exportedSummaries.count) screen(s) to \(outputDirectoryUrl.path) in \(totalMs)ms")
        exit(0)
    }
}

public final class StebeExporterApplicationDelegate: UIResponder, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = StebeExporterSceneDelegate.self
        return configuration
    }
}

public enum StebeExporterLauncher {
    public static func runHeadlessSession(
        defaultOutputDirectoryPath: String? = nil,
        sessionPlanner: @escaping @MainActor (UIWindow) -> ExporterSessionPlan
    ) -> Never {
        if let defaultOutputDirectoryPath {
            StebeExporterJobRegistry.defaultOutputDirectoryPath = defaultOutputDirectoryPath
        }
        StebeExporterJobRegistry.sessionPlanner = sessionPlanner

        InvisibleCatalystHost.configureHeadlessRuntime()
        IphoneSystemColourPalette.install(displayScale: 3.0)

        UIApplicationMain(
            CommandLine.argc,
            CommandLine.unsafeArgv,
            nil,
            NSStringFromClass(StebeExporterApplicationDelegate.self)
        )
        exit(0)
    }

    public static func runHeadlessExport(
        defaultOutputDirectoryPath: String? = nil,
        compiledManifestProvider: (@MainActor () -> Data?)? = nil,
        jobsProvider: @escaping @MainActor () -> [ScreenRenderJob]
    ) -> Never {
        if let defaultOutputDirectoryPath {
            StebeExporterJobRegistry.defaultOutputDirectoryPath = defaultOutputDirectoryPath
        }
        StebeExporterJobRegistry.compiledManifestProvider = compiledManifestProvider
        StebeExporterJobRegistry.renderJobsProvider = jobsProvider

        InvisibleCatalystHost.configureHeadlessRuntime()
        IphoneSystemColourPalette.install(displayScale: 3.0)

        UIApplicationMain(
            CommandLine.argc,
            CommandLine.unsafeArgv,
            nil,
            NSStringFromClass(StebeExporterApplicationDelegate.self)
        )
        exit(0)
    }
}
