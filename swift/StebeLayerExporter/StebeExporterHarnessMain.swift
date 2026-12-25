// Headless Mac Catalyst scene delegate driving BOTH:
//   1. MountedGraphExplorer (single-source BFS over real mounted SwiftUI views)
//   2. LiveLayerToHtmlFragmentExporter (lossless CoreText HTML + ground-truth PNG)
//
// Mounts and replays each unique `(scenarioId, screenSiteId, stateId)` ONCE, then switches
// `(deviceProfile, appearance, dynamicTypePreset)` traits live in-place across all variants —
// cutting cold mounts 8x, keeping memory flat, and testing real responsive SwiftUI re-layout.

import CryptoKit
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
    private var exportedSummaries: [(Int, ExportedScreenArtifactSummary)] = []
    private let ioQueue = DispatchQueue(label: "stebe.exporter.io", qos: .userInitiated, attributes: .concurrent)
    private let ioGroup = DispatchGroup()
    private let summaryLock = NSLock()
    private var outputDirectoryUrl: URL!
    private var runStartTime = Date()

    private var activeMountedStateGroupKey: String = ""
    private let envBox = LiveVariantEnvironmentBox()

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        #if !targetEnvironment(simulator)
        InvisibleCatalystHost.configureSceneHeadlessState()
        #endif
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

        if let shardSpec = ProcessInfo.processInfo.environment["STEBE_JOB_SHARD"],
           let slashIdx = shardSpec.firstIndex(of: "/"),
           let shardIdx = Int(shardSpec[..<slashIdx]),
           let shardCount = Int(shardSpec[shardSpec.index(after: slashIdx)...]),
           shardCount > 1, shardIdx >= 0, shardIdx < shardCount
        {
            var filtered: [ScreenRenderJob] = []
            for (idx, job) in pendingJobs.enumerated() where idx % shardCount == shardIdx {
                filtered.append(job)
            }
            self.pendingJobs = filtered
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
        #if !targetEnvironment(simulator)
        InvisibleCatalystHost.applyAppKitAppearance(isDark: job.appearance == .dark)
        #endif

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
        for otherWindow in window.windowScene?.windows ?? [] where otherWindow !== window && !otherWindow.isHidden {
            otherWindow.overrideUserInterfaceStyle = job.appearance.uiInterfaceStyle
            otherWindow.traitOverrides.userInterfaceStyle = job.appearance.uiInterfaceStyle
            otherWindow.traitOverrides.preferredContentSizeCategory = job.dynamicTypePreset.uiContentSizeCategory
            if let rootVC = otherWindow.rootViewController {
                propagateAppearanceTraitsRecursively(from: rootVC, style: job.appearance.uiInterfaceStyle, contentSize: job.dynamicTypePreset.uiContentSizeCategory)
            }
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
        CATransaction.flush()
        if duration > 0 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: duration))
        }
        window.layoutIfNeeded()
        var cur = window.rootViewController
        while let presented = cur?.presentedViewController {
            presented.view.setNeedsLayout()
            presented.view.layoutIfNeeded()
            cur = presented
        }
        for otherWindow in window.windowScene?.windows ?? [] where otherWindow !== window && !otherWindow.isHidden {
            otherWindow.setNeedsLayout()
            otherWindow.layoutIfNeeded()
            var otherCur = otherWindow.rootViewController
            while let presented = otherCur?.presentedViewController {
                presented.view.setNeedsLayout()
                presented.view.layoutIfNeeded()
                otherCur = presented
            }
        }
        CATransaction.flush()
        #if !targetEnvironment(simulator)
        InvisibleCatalystHost.hideAllAppKitWindows()
        #endif
    }

    private func hasActiveModalPresentation(on window: PhoneWindow) -> Bool {
        if window.rootViewController?.presentedViewController != nil {
            return true
        }
        for otherWindow in window.windowScene?.windows ?? [] where otherWindow !== window && !otherWindow.isHidden {
            let cls = String(describing: type(of: otherWindow))
            if cls.contains("RemoteKeyboard") || cls.contains("TextEffects") { continue }
            if otherWindow.rootViewController != nil && otherWindow.alpha > 0.01 {
                return true
            }
        }
        return false
    }

    private func runAllJobsSynchronously() {
        guard let window = phoneWindow else {
            fputs("stebe-layer-exporter: PhoneWindow unexpectedly nil\n", stderr)
            exit(1)
        }

        for (jobIndex, job) in pendingJobs.enumerated() {
            autoreleasepool {
                let expectsModal = job.screenSiteId.contains(".sheet.") || job.screenSiteId.contains(".alert.")
                let stateGroupKey = job.nativeOnly
                    ? "\(job.scenarioId)|\(job.screenSiteId)|\(job.stateId)|\(job.appearance.rawValue)"
                    : "\(job.scenarioId)|\(job.screenSiteId)|\(job.stateId)"
                let needsFreshMount = (stateGroupKey != activeMountedStateGroupKey) || (window.rootViewController == nil)

                if needsFreshMount {
                    if window.rootViewController?.presentedViewController != nil {
                        window.rootViewController?.dismiss(animated: false)
                    }
                    window.rootViewController = nil
                    #if !targetEnvironment(simulator)
                    InvisibleCatalystHost.resetIsolatedAppStorageDefaults()
                    #endif
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))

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
                    settleHierarchyLayout(on: window, duration: job.nativeOnly ? 0.008 : 0.025)

                    if let hook = job.afterMountHook {
                        hook(window)
                    }
                    activeMountedStateGroupKey = stateGroupKey
                    if job.nativeOnly && expectsModal {
                        let deadline = Date(timeIntervalSinceNow: max(0.15, job.settleDelaySeconds))
                        while !hasActiveModalPresentation(on: window) && Date() < deadline {
                            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
                        }
                        applyWindowVariantTraits(job, on: window)
                        settleHierarchyLayout(on: window, duration: 0.018)
                    } else if job.nativeOnly {
                        settleHierarchyLayout(on: window, duration: min(0.012, max(0.004, job.settleDelaySeconds)))
                    } else {
                        settleHierarchyLayout(on: window, duration: max(0.02, job.settleDelaySeconds))
                    }
                } else {
                    applyWindowVariantTraits(job, on: window)
                    settleHierarchyLayout(on: window, duration: job.nativeOnly ? 0.008 : 0.022)
                }

                let result = exporter.export(
                    window: window,
                    job: job,
                    expectedSourceTexts: []
                )
                writeArtifacts(result: result, job: job, jobIndex: jobIndex)
            }
        }

        if window.rootViewController?.presentedViewController != nil {
            window.rootViewController?.dismiss(animated: false)
        }
        window.rootViewController = nil
    }

    private func writeArtifacts(result: ExportedScreenFragmentResult, job: ScreenRenderJob, jobIndex: Int) {
        let stem = job.artifactStem
        let htmlFilename = "\(stem).fragment.html"
        let jsonFilename = "\(stem).element_boxes.json"
        let pngFilename = "\(stem).reference.png"

        let outDir = outputDirectoryUrl!
        let htmlUrl = outDir.appendingPathComponent(htmlFilename)
        let jsonUrl = outDir.appendingPathComponent(jsonFilename)
        let pngUrl = outDir.appendingPathComponent(pngFilename)

        let writeHtml = !job.nativeOnly && !result.fragmentHtml.isEmpty
        let fragmentHtml = result.fragmentHtml
        let elementBoxes = result.elementBoxes
        let preEncodedPng = result.referencePngData
        let cgImage = result.referenceImage?.cgImage
        let imageScale = result.referenceImage?.scale ?? 2.0
        let existingHash = result.contentHash
        let missingExpectedTexts = result.missingExpectedTexts
        let vectorTextCount = result.vectorTextCount
        let vectorPathCount = result.vectorPathCount
        let gpuFallbackSliceCount = result.gpuFallbackSliceCount
        let exportDurationMs = result.exportDurationMs
        let screenSiteId = job.screenSiteId
        let stateId = job.stateId
        let deviceProfileId = job.deviceProfile.profileId
        let appearanceRaw = job.appearance.rawValue
        let dynamicTypeRaw = job.dynamicTypePreset.rawValue
        let scenarioId = job.scenarioId

        ioGroup.enter()
        ioQueue.async { [weak self] in
            defer { self?.ioGroup.leave() }
            do {
                if writeHtml {
                    try Data(fragmentHtml.utf8).write(to: htmlUrl, options: .atomic)
                }

                let pngData: Data?
                if let preEncodedPng {
                    pngData = preEncodedPng
                } else if let cgImage {
                    pngData = UIImage(cgImage: cgImage, scale: imageScale, orientation: .up).pngData()
                } else {
                    pngData = nil
                }

                if let pngData {
                    try pngData.write(to: pngUrl, options: .atomic)
                }

                let contentHash: String
                if !existingHash.isEmpty {
                    contentHash = existingHash
                } else {
                    let hashInput = pngData ?? Data(stem.utf8)
                    let digest = SHA256.hash(data: hashInput)
                    contentHash = digest.map { String(format: "%02x", $0) }.joined()
                }

                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let jsonData = try encoder.encode(elementBoxes)
                try jsonData.write(to: jsonUrl, options: .atomic)

                let summary = ExportedScreenArtifactSummary(
                    screen_site_id: screenSiteId,
                    state_id: stateId,
                    device_profile_id: deviceProfileId,
                    appearance: appearanceRaw,
                    dynamic_type_size: dynamicTypeRaw,
                    scenario_id: scenarioId,
                    fragment_html_path: writeHtml ? htmlFilename : "",
                    element_boxes_json_path: jsonFilename,
                    reference_png_path: pngData != nil ? pngFilename : "",
                    missing_expected_texts: missingExpectedTexts,
                    content_hash: contentHash,
                    html_byte_count: writeHtml ? fragmentHtml.utf8.count : 0,
                    element_box_count: elementBoxes.elements.count,
                    vector_text_count: vectorTextCount,
                    vector_path_count: vectorPathCount,
                    gpu_fallback_slice_count: gpuFallbackSliceCount,
                    export_duration_ms: exportDurationMs
                )
                if let self {
                    self.summaryLock.lock()
                    self.exportedSummaries.append((jobIndex, summary))
                    self.summaryLock.unlock()
                }
            } catch {
                fputs("stebe-layer-exporter: failed writing artifacts for \(stem): \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func finishRunAndExit() {
        ioGroup.wait()
        let orderedSummaries = exportedSummaries.sorted { $0.0 < $1.0 }.map { $0.1 }

        if let manifestData = compiledManifestData {
            let compiledManifestUrl = outputDirectoryUrl.appendingPathComponent("derived_runtime_manifest.json")
            do {
                try manifestData.write(to: compiledManifestUrl, options: .atomic)
            } catch {
                fputs("stebe-layer-exporter: failed writing derived_runtime_manifest.json: \(error)\n", stderr)
                exit(1)
            }
        }

        let manifestFilename = ProcessInfo.processInfo.environment["STEBE_MANIFEST_FILENAME"] ?? "render_manifest.json"
        let manifestUrl = outputDirectoryUrl.appendingPathComponent(manifestFilename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(orderedSummaries)
            try data.write(to: manifestUrl, options: .atomic)
        } catch {
            fputs("stebe-layer-exporter: failed writing render_manifest.json: \(error)\n", stderr)
            exit(1)
        }

        let totalMs = Int(Date().timeIntervalSince(runStartTime) * 1000)
        print("stebe-layer-exporter: exported \(orderedSummaries.count) screen(s) to \(outputDirectoryUrl.path) in \(totalMs)ms")
        #if targetEnvironment(simulator)
        let doneUrl = outputDirectoryUrl.appendingPathComponent("_stebe_export_done")
        try? Data("ok\n".utf8).write(to: doneUrl, options: .atomic)
        #endif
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

        #if !targetEnvironment(simulator)
        InvisibleCatalystHost.configureHeadlessRuntime()
        IphoneSystemColourPalette.install(displayScale: 3.0)
        #endif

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

        #if !targetEnvironment(simulator)
        InvisibleCatalystHost.configureHeadlessRuntime()
        IphoneSystemColourPalette.install(displayScale: 3.0)
        #endif

        UIApplicationMain(
            CommandLine.argc,
            CommandLine.unsafeArgv,
            nil,
            NSStringFromClass(StebeExporterApplicationDelegate.self)
        )
        exit(0)
    }
}
