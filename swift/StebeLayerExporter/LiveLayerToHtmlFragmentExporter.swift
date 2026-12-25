
import CoreGraphics
import CoreImage
import CoreText
import CryptoKit
import Darwin
import Foundation
import IOSurface
import ObjectiveC
import PDFKit
import SwiftUI
import UIKit

// MARK: - Direct CoreText Lossless UTF-8 Capture Bridge

struct CapturedCoreTextRun: Decodable {
    let text: String
    let psName: String
    let familyName: String?
    let hasText: Bool
    let charCount: Int
    let glyphCount: Int
    let xPx: Double
    let yPx: Double
    let widthPx: Double
    let fontSizePx: Double
    let weight: Double
    let widthTrait: Double
    let italic: Bool
    let hasColor: Bool
    let colorHex: String
    let colorAlpha: Double
    let truncated: Bool
}

private func resolveCoreTextFontFamilyCss(familyName: String?, psName: String) -> String {
    let psLower = psName.lowercased()
    let famTrimmed = (familyName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let famLower = famTrimmed.lowercased()

    if psLower.contains("mono") || famLower.contains("mono") || famLower.contains("menlo") || famLower.contains("courier") {
        return "ui-monospace, 'SF Mono', Menlo, monospace"
    }
    if psLower.contains("rounded") || famLower.contains("rounded") {
        return "ui-rounded, 'SF Pro Rounded', -apple-system, system-ui"
    }
    if psLower.contains("serif") || psLower.contains("newyork") || famLower.contains("new york") || famLower.contains("georgia") {
        return "ui-serif, 'New York', Georgia, serif"
    }
    if !famTrimmed.isEmpty
        && !famTrimmed.hasPrefix(".")
        && !famLower.hasPrefix("sf pro")
        && !famLower.hasPrefix("sf ui")
        && !famLower.hasPrefix("sf compact")
        && famLower != "system font"
        && famLower != "system"
    {
        let escaped = famTrimmed.replacingOccurrences(of: "'", with: "")
        return "'\(escaped)', -apple-system, system-ui"
    }
    return "-apple-system, system-ui"
}

/// Splits a lossless UTF-8 string into line substrings matching the exact number of rendered CoreText
/// baselines when SwiftUI created a CTLine via a private constructor that bypassed public CoreText creators.
private func splitLosslessUtf8AcrossBaselines(
    fullText: String,
    lineCount: Int,
    charCounts: [Int]
) -> [String] {
    let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard lineCount > 1 else { return [trimmed] }

    // If CoreText reported exact UTF-16 character counts per line, slice cleanly along those boundaries.
    let utf16 = Array(trimmed.utf16)
    let totalReported = charCounts.reduce(0, +)
    if charCounts.count == lineCount && totalReported > 0 && abs(totalReported - utf16.count) <= lineCount + 2 {
        var slices: [String] = []
        var cursor = 0
        for (idx, count) in charCounts.enumerated() {
            if idx == lineCount - 1 {
                let tail = cursor < utf16.count ? String(decoding: utf16[cursor..<utf16.count], as: UTF16.self) : ""
                slices.append(tail.trimmingCharacters(in: .whitespaces))
            } else {
                let end = min(utf16.count, cursor + max(0, count))
                let slice = cursor < end ? String(decoding: utf16[cursor..<end], as: UTF16.self) : ""
                slices.append(slice.trimmingCharacters(in: .whitespaces))
                cursor = end
            }
        }
        return slices
    }

    // Fallback: balanced word wrap into `lineCount` lines.
    let words = trimmed.split(separator: " ").map(String.init)
    if words.count >= lineCount {
        var lines: [String] = []
        let targetLen = max(1, trimmed.count / lineCount)
        var current = ""
        for (i, w) in words.enumerated() {
            let remainingLines = lineCount - lines.count
            let remainingWords = words.count - i
            if !current.isEmpty && remainingLines > 1 && (current.count + 1 + w.count > targetLen + 2 || remainingWords == remainingLines - 1) {
                lines.append(current)
                current = w
            } else {
                current = current.isEmpty ? w : (current + " " + w)
            }
        }
        if !current.isEmpty { lines.append(current) }
        while lines.count < lineCount { lines.append("") }
        return Array(lines.prefix(lineCount))
    }

    // CJK / no-space balanced character split across `lineCount` lines.
    let chars = Array(trimmed)
    let perLine = Int(ceil(Double(chars.count) / Double(lineCount)))
    var out: [String] = []
    for i in 0..<lineCount {
        let start = min(chars.count, i * perLine)
        let end = min(chars.count, (i + 1) * perLine)
        out.append(start < end ? String(chars[start..<end]) : "")
    }
    return out
}

private enum CoreTextCaptureBridge {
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

    static func beginCapture(layerHeightPx: CGFloat, pixelScale: CGFloat) {
        beginPtr?(Double(layerHeightPx), Double(pixelScale))
    }

    static func endCapture() -> [CapturedCoreTextRun] {
        guard let endPtr, let rawPtr = endPtr() else { return [] }
        defer { freePtr?(rawPtr) }
        let jsonString = String(cString: rawPtr)
        guard let data = jsonString.data(using: .utf8),
              let runs = try? JSONDecoder().decode([CapturedCoreTextRun].self, from: data)
        else { return [] }
        return runs
    }
}

private func renderAuthenticIphoneStatusBarHtml(profile: RenderDeviceProfile, appearance: RenderAppearanceMode, pixelScale: CGFloat) -> String {
    guard profile.profileId != "component-specimen" else { return "" }
    let ink = appearance == .dark ? "#ffffff" : "#111111"
    let w = profile.logicalWidthPt * Double(pixelScale)
    let barH = min(profile.safeAreaInsetsPt.top, 54.0) * Double(pixelScale)
    let scale = Double(pixelScale)
    let isDynamicIsland = profile.topCutoutKind == "dynamic_island"
    let timeX = (isDynamicIsland ? 34.0 : 28.0) * scale
    let timeY = (isDynamicIsland ? 34.0 : 28.0) * scale
    let fontSize = 15.5 * scale
    let rightBaseX = (profile.logicalWidthPt - (isDynamicIsland ? 96.0 : 88.0)) * scale
    let iconTopY = (isDynamicIsland ? 21.0 : 15.5) * scale

    // Crisp vector iOS status bar: 9:41 + cellular signal bars + Wi-Fi arcs + battery icon.
    let s = scale
    return """
    <div data-stebe-status-bar="true" style="position:absolute;left:0;top:0;width:\(Int(w))px;height:\(Int(barH))px;pointer-events:none;z-index:9000"><svg width="\(Int(w))" height="\(Int(barH))" style="position:absolute;left:0;top:0;overflow:visible"><text x="\(String(format: "%.1f", timeX))" y="\(String(format: "%.1f", timeY))" font-size="\(String(format: "%.1f", fontSize))" style="font-family:-apple-system,system-ui;font-weight:600;letter-spacing:-0.02em" fill="\(ink)">9:41</text><g transform="translate(\(String(format: "%.1f", rightBaseX)),\(String(format: "%.1f", iconTopY)))" fill="\(ink)"><rect x="0" y="\(8*s)" width="\(3*s)" height="\(4.5*s)" rx="\(1*s)"/><rect x="\(4.5*s)" y="\(6*s)" width="\(3*s)" height="\(6.5*s)" rx="\(1*s)"/><rect x="\(9*s)" y="\(3.5*s)" width="\(3*s)" height="\(9*s)" rx="\(1*s)"/><rect x="\(13.5*s)" y="\(1*s)" width="\(3*s)" height="\(11.5*s)" rx="\(1*s)"/><path d="M\(23*s) \(4.5*s) C\(26.5*s) \(1.5*s) \(32.5*s) \(1.5*s) \(36*s) \(4.5*s)" fill="none" stroke="\(ink)" stroke-width="\(1.8*s)" stroke-linecap="round"/><path d="M\(25.5*s) \(7.5*s) C\(27.8*s) \(5.5*s) \(31.2*s) \(5.5*s) \(33.5*s) \(7.5*s)" fill="none" stroke="\(ink)" stroke-width="\(1.8*s)" stroke-linecap="round"/><circle cx="\(29.5*s)" cy="\(10.8*s)" r="\(1.4*s)"/><rect x="\(42*s)" y="\(1.2*s)" width="\(23*s)" height="\(11.2*s)" rx="\(3.2*s)" fill="none" stroke="\(ink)" stroke-opacity="0.45" stroke-width="\(1.1*s)"/><rect x="\(44*s)" y="\(3.1*s)" width="\(18.5*s)" height="\(7.4*s)" rx="\(1.6*s)" fill="\(ink)"/><path d="M\(66.2*s) \(4.6*s) L\(66.2*s) \(9.0*s)" stroke="\(ink)" stroke-opacity="0.45" stroke-width="\(1.6*s)" stroke-linecap="round"/></g></svg></div>
    """
}

// MARK: - Device, Appearance, Dynamic Type, and Render Job Models

public struct RenderEdgeInsetsPoints: Codable, Sendable, Equatable {
    public let top: Double
    public let leading: Double
    public let bottom: Double
    public let trailing: Double

    public init(top: Double, leading: Double, bottom: Double, trailing: Double) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public var uiEdgeInsets: UIEdgeInsets {
        UIEdgeInsets(top: top, left: leading, bottom: bottom, right: trailing)
    }
}

public struct RenderDeviceProfile: Codable, Sendable, Equatable {
    public let profileId: String
    public let displayName: String
    public let logicalWidthPt: Double
    public let logicalHeightPt: Double
    public let pixelScale: Double
    public let cornerRadiusPt: Double
    public let safeAreaInsetsPt: RenderEdgeInsetsPoints
    public let topCutoutKind: String

    public init(
        profileId: String,
        displayName: String,
        logicalWidthPt: Double,
        logicalHeightPt: Double,
        pixelScale: Double,
        cornerRadiusPt: Double,
        safeAreaInsetsPt: RenderEdgeInsetsPoints,
        topCutoutKind: String
    ) {
        self.profileId = profileId
        self.displayName = displayName
        self.logicalWidthPt = logicalWidthPt
        self.logicalHeightPt = logicalHeightPt
        self.pixelScale = pixelScale
        self.cornerRadiusPt = cornerRadiusPt
        self.safeAreaInsetsPt = safeAreaInsetsPt
        self.topCutoutKind = topCutoutKind
    }

    public static let iphone17Pro = RenderDeviceProfile(
        profileId: "iphone-17-pro",
        displayName: "iPhone 17 Pro",
        logicalWidthPt: 402,
        logicalHeightPt: 874,
        pixelScale: 3.0,
        cornerRadiusPt: 55,
        safeAreaInsetsPt: RenderEdgeInsetsPoints(top: 62, leading: 0, bottom: 34, trailing: 0),
        topCutoutKind: "dynamic_island"
    )

    public static let iphone12Mini = RenderDeviceProfile(
        profileId: "iphone-12-mini",
        displayName: "iPhone 12 mini",
        logicalWidthPt: 375,
        logicalHeightPt: 812,
        pixelScale: 3.0,
        cornerRadiusPt: 44,
        safeAreaInsetsPt: RenderEdgeInsetsPoints(top: 50, leading: 0, bottom: 34, trailing: 0),
        topCutoutKind: "notch"
    )

    public static let iphone13Mini = RenderDeviceProfile(
        profileId: "iphone-13-mini",
        displayName: "iPhone 13 mini",
        logicalWidthPt: 375,
        logicalHeightPt: 812,
        pixelScale: 3.0,
        cornerRadiusPt: 44,
        safeAreaInsetsPt: RenderEdgeInsetsPoints(top: 50, leading: 0, bottom: 34, trailing: 0),
        topCutoutKind: "notch"
    )

    public static let iphoneSe3rdGen = RenderDeviceProfile(
        profileId: "iphone-se-3rd-gen",
        displayName: "iPhone SE (3rd generation)",
        logicalWidthPt: 375,
        logicalHeightPt: 667,
        pixelScale: 2.0,
        cornerRadiusPt: 0,
        safeAreaInsetsPt: RenderEdgeInsetsPoints(top: 20, leading: 0, bottom: 0, trailing: 0),
        topCutoutKind: "none"
    )

    public static let componentSpecimen = RenderDeviceProfile(
        profileId: "component-specimen",
        displayName: "Component Specimen",
        logicalWidthPt: 380,
        logicalHeightPt: 380,
        pixelScale: 3.0,
        cornerRadiusPt: 0,
        safeAreaInsetsPt: RenderEdgeInsetsPoints(top: 0, leading: 0, bottom: 0, trailing: 0),
        topCutoutKind: "none"
    )

    public static let allStandardProfiles: [RenderDeviceProfile] = [
        .iphone17Pro,
        .iphone13Mini,
    ]
}

public enum RenderAppearanceMode: String, Codable, Sendable, CaseIterable {
    case light = "light"
    case dark = "dark"

    public var uiInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark: return .dark
        }
    }
}

public enum RenderDynamicTypePreset: String, Codable, Sendable, CaseIterable {
    case `default` = "default"
    case accessibilityLarge = "accessibility_large"
    case accessibilityXxl = "accessibility_xxl"

    public var uiContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .default: return .large
        case .accessibilityLarge: return .accessibilityMedium
        case .accessibilityXxl: return .accessibilityExtraExtraLarge
        }
    }

    public var swiftUiDynamicTypeSize: DynamicTypeSize {
        switch self {
        case .default: return .large
        case .accessibilityLarge: return .accessibility1
        case .accessibilityXxl: return .accessibility4
        }
    }
}

public struct ScreenRenderJob {
    public let screenSiteId: String
    public let stateId: String
    public let scenarioId: String
    public let deviceProfile: RenderDeviceProfile
    public let appearance: RenderAppearanceMode
    public let dynamicTypePreset: RenderDynamicTypePreset
    public let settleDelaySeconds: TimeInterval
    public let captureReferencePng: Bool
    public let nativeOnly: Bool
    public let viewBuilder: @MainActor () -> AnyView
    public let afterMountHook: (@MainActor (UIWindow) -> Void)?

    public init(
        screenSiteId: String,
        stateId: String,
        scenarioId: String,
        deviceProfile: RenderDeviceProfile = .iphone17Pro,
        appearance: RenderAppearanceMode = .light,
        dynamicTypePreset: RenderDynamicTypePreset = .default,
        settleDelaySeconds: TimeInterval = 0.25,
        captureReferencePng: Bool = true,
        nativeOnly: Bool = false,
        viewBuilder: @escaping @MainActor () -> AnyView,
        afterMountHook: (@MainActor (UIWindow) -> Void)? = nil
    ) {
        self.screenSiteId = screenSiteId
        self.stateId = stateId
        self.scenarioId = scenarioId
        self.deviceProfile = deviceProfile
        self.appearance = appearance
        self.dynamicTypePreset = dynamicTypePreset
        self.settleDelaySeconds = settleDelaySeconds
        self.captureReferencePng = captureReferencePng
        self.nativeOnly = nativeOnly
        self.viewBuilder = viewBuilder
        self.afterMountHook = afterMountHook
    }

    public static func expandMatrix(
        screenSiteId: String,
        stateId: String,
        scenarioId: String,
        deviceProfiles: [RenderDeviceProfile] = [.iphone17Pro, .iphone13Mini],
        appearances: [RenderAppearanceMode] = [.light, .dark],
        dynamicTypePresets: [RenderDynamicTypePreset] = [.default],
        settleDelaySeconds: TimeInterval = 0.25,
        captureReferencePng: Bool = true,
        nativeOnly: Bool = false,
        viewBuilder: @escaping @MainActor () -> AnyView
    ) -> [ScreenRenderJob] {
        var jobs: [ScreenRenderJob] = []
        for device in deviceProfiles {
            for appearance in appearances {
                for dynamicType in dynamicTypePresets {
                    jobs.append(
                        ScreenRenderJob(
                            screenSiteId: screenSiteId,
                            stateId: stateId,
                            scenarioId: scenarioId,
                            deviceProfile: device,
                            appearance: appearance,
                            dynamicTypePreset: dynamicType,
                            settleDelaySeconds: settleDelaySeconds,
                            captureReferencePng: captureReferencePng,
                            nativeOnly: nativeOnly,
                            viewBuilder: viewBuilder
                        )
                    )
                }
            }
        }
        return jobs
    }

    public var artifactStem: String {
        let sanitizedScreen = screenSiteId
            .replacingOccurrences(of: "/", with: "__")
            .replacingOccurrences(of: " ", with: "-")
        return "\(sanitizedScreen)__\(stateId)__\(deviceProfile.profileId)__\(appearance.rawValue)__\(dynamicTypePreset.rawValue)__\(scenarioId)"
    }
}

// MARK: - Protobuf JSON Schema Types (stebe.v1.RenderedScreenElementBoxes)

public struct ProtoRectPoints: Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(rect: CGRect) {
        self.x = ProtoNumberFormatter.round2(rect.origin.x)
        self.y = ProtoNumberFormatter.round2(rect.origin.y)
        self.width = ProtoNumberFormatter.round2(rect.size.width)
        self.height = ProtoNumberFormatter.round2(rect.size.height)
    }
}

public struct ProtoSourceCodeLocation: Codable, Sendable {
    public var relative_file_path: String
    public var start_line: UInt32
    public var start_column: UInt32
    public var end_line: UInt32
    public var end_column: UInt32

    public init(
        relativeFilePath: String,
        startLine: UInt32,
        startColumn: UInt32 = 0,
        endLine: UInt32 = 0,
        endColumn: UInt32 = 0
    ) {
        self.relative_file_path = relativeFilePath
        self.start_line = startLine
        self.start_column = startColumn
        self.end_line = endLine
        self.end_column = endColumn
    }
}

public struct ProtoRenderedElementBox: Codable, Sendable {
    public var node_id: String
    public var parent_node_id: String
    public var frame_pt: ProtoRectPoints
    public var swift_component_name: String
    public var visual_origin: String
    public var text_source_kind: String
    public var copy_key: String
    public var rendered_text: String
    public var intrinsic_text_width_pt: Double
    public var is_text_truncated: Bool
    public var corner_radius_pt: Double
    public var font_size_pt: Double
    public var is_interactive: Bool
    public var horizontal_alignment_mode: String
    public var design_token_names: [String]
    public var source_location: ProtoSourceCodeLocation?
}

public struct ProtoRenderedScreenElementBoxes: Codable, Sendable {
    public var screen_site_id: String
    public var state_id: String
    public var device_profile_id: String
    public var appearance: String
    public var dynamic_type_size: String
    public var scenario_id: String
    public var logical_width_pt: Double
    public var logical_height_pt: Double
    public var elements: [ProtoRenderedElementBox]
}

public struct ExportedScreenArtifactSummary: Codable, Sendable {
    public let screen_site_id: String
    public let state_id: String
    public let device_profile_id: String
    public let appearance: String
    public let dynamic_type_size: String
    public let scenario_id: String
    public let fragment_html_path: String
    public let element_boxes_json_path: String
    public let reference_png_path: String
    public let missing_expected_texts: [String]
    public let content_hash: String
    public let html_byte_count: Int
    public let element_box_count: Int
    public let vector_text_count: Int
    public let vector_path_count: Int
    public let gpu_fallback_slice_count: Int
    public let export_duration_ms: Int
}

public struct StebeNodeAccessibilityMetadata: Sendable {
    public var nodeId: String
    public var parentNodeId: String
    public var copyKey: String
    public var swiftComponentName: String
    public var visualOrigin: String
    public var textSourceKind: String
    public var sourceFile: String
    public var sourceLine: UInt32
    public var sourceColumn: UInt32
    public var endLine: UInt32
    public var endColumn: UInt32
    public var isInteractive: Bool?
    public var designTokenNames: [String]

    public static func parse(fromAccessibilityIdentifier rawIdentifier: String?) -> StebeNodeAccessibilityMetadata? {
        guard let rawIdentifier, !rawIdentifier.isEmpty else { return nil }
        var candidate = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("stebe-meta:") {
            candidate = String(candidate.dropFirst("stebe-meta:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if candidate.hasPrefix("stebe:") {
            candidate = String(candidate.dropFirst("stebe:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard candidate.hasPrefix("{"), candidate.hasSuffix("}"),
              let data = candidate.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return nil
        }

        // Accept nested wrapper {"stebeNodeMetadata": {...}} or flat metadata object.
        let dict: [String: Any]
        if let nested = json["stebeNodeMetadata"] as? [String: Any] {
            dict = nested
        } else if let nested = json["stebe_node_metadata"] as? [String: Any] {
            dict = nested
        } else {
            dict = json
        }

        func stringValue(_ keys: [String]) -> String {
            for key in keys {
                if let value = dict[key] as? String, !value.isEmpty {
                    return value
                }
            }
            return ""
        }

        func uint32Value(_ keys: [String], in sourceDict: [String: Any] = dict) -> UInt32 {
            for key in keys {
                if let num = sourceDict[key] as? NSNumber {
                    return num.uint32Value
                }
                if let str = sourceDict[key] as? String, let parsed = UInt32(str) {
                    return parsed
                }
            }
            return 0
        }

        let nodeId = stringValue(["node_id", "nodeId", "id"])
        let copyKey = stringValue(["copy_key", "copyKey"])
        let component = stringValue(["swift_component_name", "swiftComponentName", "componentName", "component_name", "component"])
        if nodeId.isEmpty && copyKey.isEmpty && component.isEmpty {
            return nil
        }

        let nestedSourceLocation = (dict["source_location"] as? [String: Any])
            ?? (dict["sourceLocation"] as? [String: Any])

        var sourceFile = stringValue(["relative_file_path", "relativeFilePath", "source_file", "sourceFile", "file"])
        var sourceLine = uint32Value(["start_line", "startLine", "source_line", "sourceLine", "line"])
        var sourceColumn = uint32Value(["start_column", "startColumn", "source_column", "sourceColumn", "column"])
        var endLine = uint32Value(["end_line", "endLine"])
        var endColumn = uint32Value(["end_column", "endColumn"])

        if let nestedSourceLocation {
            if sourceFile.isEmpty {
                sourceFile = (nestedSourceLocation["relative_file_path"] as? String)
                    ?? (nestedSourceLocation["relativeFilePath"] as? String)
                    ?? (nestedSourceLocation["file"] as? String)
                    ?? ""
            }
            if sourceLine == 0 {
                sourceLine = uint32Value(["start_line", "startLine", "line"], in: nestedSourceLocation)
            }
            if sourceColumn == 0 {
                sourceColumn = uint32Value(["start_column", "startColumn", "column"], in: nestedSourceLocation)
            }
            if endLine == 0 {
                endLine = uint32Value(["end_line", "endLine"], in: nestedSourceLocation)
            }
            if endColumn == 0 {
                endColumn = uint32Value(["end_column", "endColumn"], in: nestedSourceLocation)
            }
        }

        let rawVisualOrigin = stringValue(["visual_origin", "visualOrigin"])
        let rawTextSourceKind = stringValue(["text_source_kind", "textSourceKind"])
        let tokens = (dict["design_token_names"] as? [String])
            ?? (dict["designTokenNames"] as? [String])
            ?? (dict["tokens"] as? [String])
            ?? []

        let isInteractive: Bool?
        if let flag = dict["is_interactive"] as? Bool {
            isInteractive = flag
        } else if let flag = dict["isInteractive"] as? Bool {
            isInteractive = flag
        } else {
            isInteractive = nil
        }

        return StebeNodeAccessibilityMetadata(
            nodeId: nodeId,
            parentNodeId: stringValue(["parent_node_id", "parentNodeId"]),
            copyKey: copyKey,
            swiftComponentName: component,
            visualOrigin: normalizeVisualOrigin(rawVisualOrigin),
            textSourceKind: normalizeTextSourceKind(rawTextSourceKind, copyKey: copyKey),
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            sourceColumn: sourceColumn,
            endLine: endLine,
            endColumn: endColumn,
            isInteractive: isInteractive,
            designTokenNames: tokens
        )
    }

    public static func normalizeVisualOrigin(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("ELEMENT_VISUAL_ORIGIN_") {
            return upper
        }
        switch upper {
        case "NATIVE_APPLE_CONTROL", "NATIVE":
            return "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
        case "DESIGN_SYSTEM_LAYOUT", "LAYOUT":
            return "ELEMENT_VISUAL_ORIGIN_DESIGN_SYSTEM_LAYOUT"
        case "REUSABLE_PRODUCT_COMPONENT", "COMPONENT":
            return "ELEMENT_VISUAL_ORIGIN_REUSABLE_PRODUCT_COMPONENT"
        case "SCREEN_LOCAL_COMPOSITION", "SCREEN":
            return "ELEMENT_VISUAL_ORIGIN_SCREEN_LOCAL_COMPOSITION"
        case "UNAPPROVED_CUSTOM_CHROME", "UNAPPROVED":
            return "ELEMENT_VISUAL_ORIGIN_UNAPPROVED_CUSTOM_CHROME"
        default:
            return "ELEMENT_VISUAL_ORIGIN_UNSPECIFIED"
        }
    }

    public static func normalizeTextSourceKind(_ raw: String, copyKey: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.hasPrefix("ELEMENT_TEXT_SOURCE_KIND_") {
            return upper
        }
        switch upper {
        case "EDITABLE_COPY", "COPY":
            return "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY"
        case "SCENARIO_DATA", "DATA":
            return "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA"
        case "SYSTEM_LABEL", "SYSTEM":
            return "ELEMENT_TEXT_SOURCE_KIND_SYSTEM_LABEL"
        default:
            return copyKey.isEmpty ? "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED" : "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY"
        }
    }
}

// MARK: - Formatting Helpers

enum ProtoNumberFormatter {
    static func round2(_ value: Double) -> Double {
        guard value.isFinite, abs(value) < 1e9 else { return 0 }
        return (value * 100.0).rounded() / 100.0
    }

    static func compact(_ value: CGFloat, maxFractionDigits: Int = 3) -> String {
        guard value.isFinite else { return "0" }
        if abs(value) < 0.0005 { return "0" }
        let formatted = String(format: "%.\(maxFractionDigits)f", Double(value))
        var trimmed = formatted
        if trimmed.contains(".") {
            while trimmed.last == "0" { trimmed.removeLast() }
            if trimmed.last == "." { trimmed.removeLast() }
        }
        return trimmed == "-0" ? "0" : trimmed
    }

    static func htmlEscape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func rgbaCss(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> String {
        let red = Int((min(max(r, 0), 1) * 255.0).rounded())
        let green = Int((min(max(g, 0), 1) * 255.0).rounded())
        let blue = Int((min(max(b, 0), 1) * 255.0).rounded())
        let alpha = min(max(a, 0), 1)
        if alpha >= 0.999 {
            return String(format: "#%02x%02x%02x", red, green, blue)
        }
        return "rgba(\(red),\(green),\(blue),\(compact(alpha, maxFractionDigits: 4)))"
    }

    static func hexCss(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> String {
        let red = Int((min(max(r, 0), 1) * 255.0).rounded())
        let green = Int((min(max(g, 0), 1) * 255.0).rounded())
        let blue = Int((min(max(b, 0), 1) * 255.0).rounded())
        return String(format: "#%02x%02x%02x", red, green, blue)
    }

    static func srgbComponents(of cgColor: CGColor?) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        guard let cgColor,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components,
              comps.count >= 4
        else {
            return nil
        }
        return (comps[0], comps[1], comps[2], comps[3])
    }
}

// MARK: - PhoneWindow (Simulated iPhone Safe Areas & Traits)

public final class PhoneWindow: UIWindow {
    public var simulatedSafeAreaInsets: UIEdgeInsets = .zero
    public override var safeAreaInsets: UIEdgeInsets { simulatedSafeAreaInsets }
}

// MARK: - View & Accessibility Tree Metadata Harvester

struct HarvestedViewMetadata {
    let layerIdentifier: ObjectIdentifier?
    let frameInWindowPt: CGRect
    let metadata: StebeNodeAccessibilityMetadata?
    let accessibilityLabel: String
    let accessibilityValue: String
    let isInteractive: Bool
    let isImageOnly: Bool
    let isInsideTabBar: Bool
    let uiLabelText: String?
    let uiLabelFontSizePt: Double
    let uiLabelIntrinsicWidthPt: Double
    let uiLabelIsTruncated: Bool
    let uiViewClassName: String
}

@MainActor
enum ViewAndAccessibilityMetadataHarvester {
    static func topmostPresentedViewController(from root: UIViewController?) -> UIViewController? {
        guard var current = root?.presentedViewController else { return nil }
        while let next = current.presentedViewController {
            current = next
        }
        return current
    }

    static func visibleCompositeWindows(for primaryWindow: UIWindow) -> [UIWindow] {
        guard let sceneWindows = primaryWindow.windowScene?.windows, !sceneWindows.isEmpty else {
            return [primaryWindow]
        }
        let filtered = sceneWindows.filter { candidate in
            if candidate === primaryWindow { return true }
            guard !candidate.isHidden, candidate.alpha > 0.001,
                  candidate.bounds.width > 1, candidate.bounds.height > 1
            else { return false }
            let cls = String(describing: type(of: candidate))
            if cls.contains("Keyboard") || cls.contains("TextEffects") {
                return false
            }
            if candidate.windowLevel > primaryWindow.windowLevel {
                return true
            }
            if candidate.rootViewController is UIAlertController ||
                topmostPresentedViewController(from: candidate.rootViewController) != nil
            {
                return true
            }
            return false
        }
        return filtered.sorted { lhs, rhs in
            if lhs.windowLevel != rhs.windowLevel {
                return lhs.windowLevel < rhs.windowLevel
            }
            if lhs === primaryWindow { return true }
            if rhs === primaryWindow { return false }
            return false
        }
    }

    static func resolveActivePresentationTarget(
        for primaryWindow: UIWindow
    ) -> (activeWindow: UIWindow, foregroundRootView: UIView, isModalPresentation: Bool) {
        let compositeWindows = visibleCompositeWindows(for: primaryWindow)
        for overlayWindow in compositeWindows.reversed() where overlayWindow !== primaryWindow {
            if let topVC = topmostPresentedViewController(from: overlayWindow.rootViewController),
               let presentedView = topVC.view,
               !presentedView.isHidden, presentedView.alpha > 0.001,
               presentedView.bounds.width > 1, presentedView.bounds.height > 1
            {
                return (overlayWindow, presentedView, true)
            }
            if let rootView = overlayWindow.rootViewController?.view,
               !rootView.isHidden, rootView.alpha > 0.001,
               rootView.bounds.width > 1, rootView.bounds.height > 1
            {
                return (overlayWindow, rootView, true)
            }
            return (overlayWindow, overlayWindow, true)
        }

        if let topPresented = topmostPresentedViewController(from: primaryWindow.rootViewController),
           let presentedView = topPresented.view,
           !presentedView.isHidden, presentedView.alpha > 0.001,
           presentedView.bounds.width > 1, presentedView.bounds.height > 1
        {
            return (primaryWindow, presentedView, true)
        }

        return (primaryWindow, primaryWindow, false)
    }

    static func convertRectToPrimaryWindow(
        _ rect: CGRect,
        from view: UIView,
        activeWindow: UIWindow,
        primaryWindow: UIWindow
    ) -> CGRect {
        if activeWindow === primaryWindow {
            return view.convert(rect, to: primaryWindow)
        }
        let inActive = view.convert(rect, to: activeWindow)
        if abs(activeWindow.bounds.width - primaryWindow.bounds.width) < 1 &&
           abs(activeWindow.bounds.height - primaryWindow.bounds.height) < 1
        {
            return inActive
        }
        return activeWindow.convert(inActive, to: primaryWindow)
    }

    static func harvest(from window: UIWindow) -> [HarvestedViewMetadata] {
        harvest(from: window, in: window, primaryWindow: window)
    }

    static func harvest(
        from rootView: UIView,
        in activeWindow: UIWindow,
        primaryWindow: UIWindow
    ) -> [HarvestedViewMetadata] {
        var results: [HarvestedViewMetadata] = []
        var visitedAccessibilityObjects = Set<ObjectIdentifier>()

        func isInteractiveTraits(_ traits: UIAccessibilityTraits) -> Bool {
            traits.contains(.button)
                || traits.contains(.link)
                || traits.contains(.adjustable)
                || traits.contains(.keyboardKey)
        }

        func walkView(_ view: UIView, insideTabBar: Bool = false) {
            guard !view.isHidden, view.alpha > 0.001 else { return }
            let viewClassName = String(describing: type(of: view))
            let isInTabBar = insideTabBar || (view is UITabBar) || viewClassName.contains("UITabBar") || viewClassName.contains("PlatterTabBar")
            let frameInWindow = convertRectToPrimaryWindow(view.bounds, from: view, activeWindow: activeWindow, primaryWindow: primaryWindow)
            let parsedMeta = StebeNodeAccessibilityMetadata.parse(fromAccessibilityIdentifier: view.accessibilityIdentifier)
            let isControl = view is UIControl
            let interactive = parsedMeta?.isInteractive ?? (isControl || isInteractiveTraits(view.accessibilityTraits))
            let imageOnly = (view is UIImageView) || (view.accessibilityTraits.contains(.image) && !(view is UILabel))

            var labelText: String?
            var labelFontSizePt: Double = 0
            var labelIntrinsicWidthPt: Double = 0
            var labelIsTruncated = false

            if let label = view as? UILabel {
                let text = label.text ?? label.attributedText?.string ?? ""
                if !text.isEmpty {
                    labelText = text
                    let font = label.font ?? UIFont.systemFont(ofSize: 17)
                    labelFontSizePt = Double(font.pointSize)
                    let unconstrainedSize: CGSize
                    if let attributed = label.attributedText, attributed.length > 0 {
                        unconstrainedSize = attributed.boundingRect(
                            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                            context: nil
                        ).size
                    } else {
                        unconstrainedSize = (text as NSString).size(withAttributes: [.font: font])
                    }
                    labelIntrinsicWidthPt = Double(ceil(unconstrainedSize.width))
                    if label.numberOfLines == 1 {
                        labelIsTruncated = Double(unconstrainedSize.width) > Double(label.bounds.width) + 1.0
                    } else if label.numberOfLines > 1 {
                        let fitted = label.sizeThatFits(CGSize(width: max(1, label.bounds.width), height: .greatestFiniteMagnitude))
                        labelIsTruncated = fitted.height > label.bounds.height + 1.0
                    }
                }
            }

            let hasMeaningfulSignal = parsedMeta != nil || labelText != nil || interactive || !(view.accessibilityLabel ?? "").isEmpty
            if hasMeaningfulSignal && frameInWindow.width > 0 && frameInWindow.height > 0 {
                results.append(
                    HarvestedViewMetadata(
                        layerIdentifier: ObjectIdentifier(view.layer),
                        frameInWindowPt: frameInWindow,
                        metadata: parsedMeta,
                        accessibilityLabel: view.accessibilityLabel ?? "",
                        accessibilityValue: view.accessibilityValue ?? "",
                        isInteractive: interactive,
                        isImageOnly: imageOnly,
                        isInsideTabBar: isInTabBar,
                        uiLabelText: labelText,
                        uiLabelFontSizePt: labelFontSizePt,
                        uiLabelIntrinsicWidthPt: labelIntrinsicWidthPt,
                        uiLabelIsTruncated: labelIsTruncated,
                        uiViewClassName: viewClassName
                    )
                )
            }

            // Walk UIKit / SwiftUI accessibilityElements (SwiftUI puts .accessibilityIdentifier on AccessibilityNode here!)
            harvestAccessibilityChildren(of: view, containerView: view, insideTabBar: isInTabBar)

            for subview in view.subviews {
                walkView(subview, insideTabBar: isInTabBar)
            }
        }

        func harvestAccessibilityChildren(of container: NSObject, containerView: UIView, insideTabBar: Bool) {
            let elements: [Any]
            if let explicit = container.accessibilityElements, !explicit.isEmpty {
                elements = explicit
            } else {
                let count = container.accessibilityElementCount()
                if count > 0 && count != NSNotFound && count < 2048 {
                    var gathered: [Any] = []
                    gathered.reserveCapacity(count)
                    for idx in 0..<count {
                        if let item = container.accessibilityElement(at: idx) {
                            gathered.append(item)
                        }
                    }
                    elements = gathered
                } else {
                    elements = []
                }
            }

            for item in elements {
                guard let obj = item as? NSObject else { continue }
                let objId = ObjectIdentifier(obj)
                if visitedAccessibilityObjects.contains(objId) { continue }
                visitedAccessibilityObjects.insert(objId)

                if let childView = obj as? UIView {
                    // Handled by the subview walk, avoid duplicating.
                    if childView !== containerView {
                        continue
                    }
                }

                let rawIdentifier: String?
                if let identObj = obj as? UIAccessibilityIdentification {
                    rawIdentifier = identObj.accessibilityIdentifier
                } else if obj.responds(to: NSSelectorFromString("accessibilityIdentifier")) {
                    rawIdentifier = obj.value(forKey: "accessibilityIdentifier") as? String
                } else {
                    rawIdentifier = nil
                }

                let parsedMeta = StebeNodeAccessibilityMetadata.parse(fromAccessibilityIdentifier: rawIdentifier)
                let label = obj.accessibilityLabel ?? ""
                let value = obj.accessibilityValue ?? ""
                let traits = obj.accessibilityTraits
                let interactive = parsedMeta?.isInteractive ?? isInteractiveTraits(traits)

                // Compute window-space frame cleanly.
                let frameInWindow = resolveAccessibilityFrameInWindow(
                    for: obj,
                    fallbackContainer: containerView,
                    activeWindow: activeWindow,
                    primaryWindow: primaryWindow
                )

                if (parsedMeta != nil || interactive || !label.isEmpty),
                   frameInWindow.width > 0.5, frameInWindow.height > 0.5,
                   frameInWindow.origin.x.isFinite, frameInWindow.origin.y.isFinite
                {
                    results.append(
                        HarvestedViewMetadata(
                            layerIdentifier: nil,
                            frameInWindowPt: frameInWindow,
                            metadata: parsedMeta,
                            accessibilityLabel: label,
                            accessibilityValue: value,
                            isInteractive: interactive,
                            isImageOnly: traits.contains(.image) && !traits.contains(.staticText),
                            isInsideTabBar: insideTabBar,
                            uiLabelText: nil,
                            uiLabelFontSizePt: 0,
                            uiLabelIntrinsicWidthPt: 0,
                            uiLabelIsTruncated: false,
                            uiViewClassName: String(describing: type(of: obj))
                        )
                    )
                }

                harvestAccessibilityChildren(of: obj, containerView: containerView, insideTabBar: insideTabBar)
            }
        }

        walkView(rootView, insideTabBar: false)
        return results
    }

    private static func resolveAccessibilityFrameInWindow(
        for element: NSObject,
        fallbackContainer: UIView,
        activeWindow: UIWindow,
        primaryWindow: UIWindow
    ) -> CGRect {
        if let accessElement = element as? UIAccessibilityElement {
            let localRect = accessElement.accessibilityFrameInContainerSpace
            if localRect.width > 0 && localRect.height > 0 {
                if let containerView = accessElement.accessibilityContainer as? UIView {
                    return convertRectToPrimaryWindow(localRect, from: containerView, activeWindow: activeWindow, primaryWindow: primaryWindow)
                }
                return convertRectToPrimaryWindow(localRect, from: fallbackContainer, activeWindow: activeWindow, primaryWindow: primaryWindow)
            }
        }

        let screenRect = element.accessibilityFrame
        if screenRect.width > 0 && screenRect.height > 0 {
            let converted = activeWindow.convert(screenRect, from: nil)
            // On headless Mac Catalyst, accessibilityFrame can already be window-relative
            // or shifted by screen origin; if converted lands cleanly in/near window bounds, use it.
            let expandedWindow = primaryWindow.bounds.insetBy(dx: -40, dy: -40)
            if expandedWindow.intersects(converted) {
                return converted
            }
            if expandedWindow.intersects(screenRect) {
                return screenRect
            }
            return converted
        }
        return .zero
    }
}

// MARK: - Pure Native Swift Quartz PDF -> SVG Extractor (CGPDFScanner + CoreText + PDFKit)

struct ExtractedPdfTextRun {
    let text: String
    let fontSizePx: CGFloat
    let fontWeight: Double
    let fontFamilyCss: String
    let isItalic: Bool
    let glyphOriginXsPx: [CGFloat]
    let baselineYPx: CGFloat
    let fillHex: String
    let fillOpacity: CGFloat
    let transformMatrix: CGAffineTransform?
    let clipPathId: String?
}

struct ExtractedPdfDrawingResult {
    let svgMarkup: String
    let textRuns: [ExtractedPdfTextRun]
    let vectorPathCount: Int
    let gradientCount: Int
    let encounteredEmbeddedRasterImage: Bool
    let encounteredSoftMaskOrComplexShading: Bool
}

private enum PdfColorSpaceKind {
    case deviceGray
    case deviceRgb
    case deviceCmyk
    case pattern
}

private struct PdfFontInfo {
    let baseFontName: String
    let fontWeight: Double
    let fontFamilyCss: String
    let isItalic: Bool
    let isTwoByteCid: Bool
    let defaultWidth: CGFloat
    let widths: [UInt32: CGFloat]
    let toUnicodeMap: [UInt32: String]
}

private struct PdfGraphicsState {
    var ctm: CGAffineTransform = .identity
    var fillColor: (r: CGFloat, g: CGFloat, b: CGFloat) = (0, 0, 0)
    var strokeColor: (r: CGFloat, g: CGFloat, b: CGFloat) = (0, 0, 0)
    var fillAlpha: CGFloat = 1.0
    var strokeAlpha: CGFloat = 1.0
    var fillColorSpace: PdfColorSpaceKind = .deviceRgb
    var strokeColorSpace: PdfColorSpaceKind = .deviceRgb
    var lineWidth: CGFloat = 1.0
    var lineCap: Int = 0
    var lineJoin: Int = 0
    var miterLimit: CGFloat = 10.0
    var dashArray: [CGFloat] = []
    var dashPhase: CGFloat = 0.0
    var clipPathId: String? = nil

    // Text state
    var fontName: String? = nil
    var fontSize: CGFloat = 12.0
    var charSpacing: CGFloat = 0.0
    var wordSpacing: CGFloat = 0.0
    var horizontalScaling: CGFloat = 100.0
    var leading: CGFloat = 0.0
    var rise: CGFloat = 0.0
    var renderingMode: Int = 0
}

private enum PdfPathSegment {
    case moveTo(CGPoint)
    case lineTo(CGPoint)
    case curveTo(CGPoint, CGPoint, CGPoint)
    case closePath
}

private enum PdfClipRule: String {
    case nonzero = "nonzero"
    case evenodd = "evenodd"
}

private final class PdfStreamInterpreter {
    let pageHeightPx: CGFloat
    let pageWidthPx: CGFloat
    let pixelScale: CGFloat
    let idPrefix: String
    let nextUniqueId: () -> Int

    var resourceStack: [CGPDFDictionaryRef] = []
    var contentStreamStack: [CGPDFContentStreamRef] = []
    var stateStack: [PdfGraphicsState] = []
    var state = PdfGraphicsState()

    var currentPath: [PdfPathSegment] = []
    var currentPoint: CGPoint = .zero
    var subpathStartPoint: CGPoint = .zero
    var pendingClipRule: PdfClipRule? = nil

    var inTextObject = false
    var textMatrix: CGAffineTransform = .identity
    var textLineMatrix: CGAffineTransform = .identity

    var fontCache: [String: PdfFontInfo] = [:]
    var defsMarkup: [String] = []
    var bodyMarkup: [String] = []
    var textRuns: [ExtractedPdfTextRun] = []
    var vectorPathCount = 0
    var gradientCount = 0
    var encounteredEmbeddedRasterImage = false
    var encounteredSoftMaskOrComplexShading = false

    init(
        pageWidthPx: CGFloat,
        pageHeightPx: CGFloat,
        pixelScale: CGFloat,
        idPrefix: String,
        nextUniqueId: @escaping () -> Int
    ) {
        self.pageWidthPx = pageWidthPx
        self.pageHeightPx = pageHeightPx
        self.pixelScale = pixelScale
        self.idPrefix = idPrefix
        self.nextUniqueId = nextUniqueId
    }

    var currentResources: CGPDFDictionaryRef? {
        resourceStack.last
    }

    func toSvgPoint(_ userPoint: CGPoint) -> CGPoint {
        let pagePoint = userPoint.applying(state.ctm)
        return CGPoint(x: pagePoint.x, y: pageHeightPx - pagePoint.y)
    }

    func buildSvgPathData(from segments: [PdfPathSegment]) -> String {
        var d = ""
        for seg in segments {
            switch seg {
            case .moveTo(let pt):
                let p = toSvgPoint(pt)
                d += "M\(ProtoNumberFormatter.compact(p.x)) \(ProtoNumberFormatter.compact(p.y))"
            case .lineTo(let pt):
                let p = toSvgPoint(pt)
                d += "L\(ProtoNumberFormatter.compact(p.x)) \(ProtoNumberFormatter.compact(p.y))"
            case .curveTo(let c1, let c2, let end):
                let p1 = toSvgPoint(c1)
                let p2 = toSvgPoint(c2)
                let pe = toSvgPoint(end)
                d += "C\(ProtoNumberFormatter.compact(p1.x)) \(ProtoNumberFormatter.compact(p1.y)) \(ProtoNumberFormatter.compact(p2.x)) \(ProtoNumberFormatter.compact(p2.y)) \(ProtoNumberFormatter.compact(pe.x)) \(ProtoNumberFormatter.compact(pe.y))"
            case .closePath:
                d += "Z"
            }
        }
        return d
    }

    func applyPendingClipIfNeeded() {
        guard let rule = pendingClipRule else { return }
        pendingClipRule = nil
        guard !currentPath.isEmpty else { return }
        let d = buildSvgPathData(from: currentPath)
        guard !d.isEmpty else { return }
        let clipId = "\(idPrefix)_c\(nextUniqueId())"
        let parentAttr = state.clipPathId.map { " clip-path=\"url(#\($0))\"" } ?? ""
        let ruleAttr = rule == .evenodd ? " clip-rule=\"evenodd\"" : ""
        vectorPathCount += 1
        defsMarkup.append("<clipPath id=\"\(clipId)\"\(parentAttr)><path d=\"\(d)\"\(ruleAttr)/></clipPath>")
        state.clipPathId = clipId
    }

    func paintCurrentPath(fill: Bool, fillEvenOdd: Bool, stroke: Bool, closeFirst: Bool) {
        if closeFirst && !currentPath.isEmpty {
            currentPath.append(.closePath)
            currentPoint = subpathStartPoint
        }
        defer {
            applyPendingClipIfNeeded()
            currentPath.removeAll(keepingCapacity: true)
        }
        guard !currentPath.isEmpty else { return }
        let d = buildSvgPathData(from: currentPath)
        guard !d.isEmpty else { return }

        var attrs = "d=\"\(d)\""
        if fill && state.fillAlpha > 0.0005 {
            attrs += " fill=\"\(ProtoNumberFormatter.hexCss(state.fillColor.r, state.fillColor.g, state.fillColor.b))\""
            if state.fillAlpha < 0.999 {
                attrs += " fill-opacity=\"\(ProtoNumberFormatter.compact(state.fillAlpha, maxFractionDigits: 4))\""
            }
            if fillEvenOdd {
                attrs += " fill-rule=\"evenodd\""
            }
        } else {
            attrs += " fill=\"none\""
        }

        if stroke && state.strokeAlpha > 0.0005 {
            let det = abs(state.ctm.a * state.ctm.d - state.ctm.b * state.ctm.c)
            let scaleFactor = det > 0 ? sqrt(det) : 1.0
            let effectiveWidth = max(0.25, state.lineWidth * scaleFactor)
            attrs += " stroke=\"\(ProtoNumberFormatter.hexCss(state.strokeColor.r, state.strokeColor.g, state.strokeColor.b))\""
            if state.strokeAlpha < 0.999 {
                attrs += " stroke-opacity=\"\(ProtoNumberFormatter.compact(state.strokeAlpha, maxFractionDigits: 4))\""
            }
            attrs += " stroke-width=\"\(ProtoNumberFormatter.compact(effectiveWidth))\""
            if state.lineCap == 1 {
                attrs += " stroke-linecap=\"round\""
            } else if state.lineCap == 2 {
                attrs += " stroke-linecap=\"square\""
            }
            if state.lineJoin == 1 {
                attrs += " stroke-linejoin=\"round\""
            } else if state.lineJoin == 2 {
                attrs += " stroke-linejoin=\"bevel\""
            }
            if !state.dashArray.isEmpty {
                let scaledDash = state.dashArray.map { ProtoNumberFormatter.compact($0 * scaleFactor) }.joined(separator: ",")
                attrs += " stroke-dasharray=\"\(scaledDash)\""
                if abs(state.dashPhase) > 0.001 {
                    attrs += " stroke-dashoffset=\"\(ProtoNumberFormatter.compact(state.dashPhase * scaleFactor))\""
                }
            }
        }

        if let clipId = state.clipPathId {
            attrs += " clip-path=\"url(#\(clipId))\""
        }

        vectorPathCount += 1
        bodyMarkup.append("<path \(attrs)/>")
    }

    func resolveColorSpaceKind(named name: String) -> PdfColorSpaceKind {
        switch name {
        case "DeviceGray", "G", "CalGray":
            return .deviceGray
        case "DeviceRGB", "RGB", "CalRGB":
            return .deviceRgb
        case "DeviceCMYK", "CMYK":
            return .deviceCmyk
        case "Pattern":
            return .pattern
        default:
            break
        }
        guard let resources = currentResources else { return .deviceRgb }
        var csDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "ColorSpace", &csDict), let csDict else {
            return .deviceRgb
        }
        var csObj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(csDict, name, &csObj), let csObj else {
            return .deviceRgb
        }
        return inspectColorSpaceObject(csObj)
    }

    private func inspectColorSpaceObject(_ obj: CGPDFObjectRef) -> PdfColorSpaceKind {
        var namePtr: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(obj, .name, &namePtr), let namePtr {
            let csName = String(cString: namePtr)
            if csName.contains("Gray") { return .deviceGray }
            if csName.contains("CMYK") { return .deviceCmyk }
            if csName == "Pattern" { return .pattern }
            return .deviceRgb
        }
        var arr: CGPDFArrayRef?
        if CGPDFObjectGetValue(obj, .array, &arr), let arr, CGPDFArrayGetCount(arr) >= 1 {
            var firstNamePtr: UnsafePointer<CChar>?
            if CGPDFArrayGetName(arr, 0, &firstNamePtr), let firstNamePtr {
                let family = String(cString: firstNamePtr)
                switch family {
                case "CalGray", "DeviceGray", "Separation":
                    return .deviceGray
                case "CalRGB", "DeviceRGB", "Lab":
                    return .deviceRgb
                case "DeviceCMYK":
                    return .deviceCmyk
                case "Pattern":
                    return .pattern
                case "ICCBased":
                    var iccStream: CGPDFStreamRef?
                    if CGPDFArrayGetCount(arr) >= 2,
                       CGPDFArrayGetStream(arr, 1, &iccStream),
                       let iccStream,
                       let streamDict = CGPDFStreamGetDictionary(iccStream)
                    {
                        var componentCount: CGPDFInteger = 3
                        if CGPDFDictionaryGetInteger(streamDict, "N", &componentCount) {
                            if componentCount == 1 { return .deviceGray }
                            if componentCount == 4 { return .deviceCmyk }
                            return .deviceRgb
                        }
                    }
                    return .deviceRgb
                default:
                    return .deviceRgb
                }
            }
        }
        return .deviceRgb
    }

    func applyExtGState(named name: String) {
        guard let resources = currentResources else { return }
        var gsDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "ExtGState", &gsDict), let gsDict else { return }
        var entry: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(gsDict, name, &entry), let entry else { return }

        var fillAlphaVal: CGPDFReal = 1.0
        if CGPDFDictionaryGetNumber(entry, "ca", &fillAlphaVal) {
            state.fillAlpha = CGFloat(fillAlphaVal)
        }
        var strokeAlphaVal: CGPDFReal = 1.0
        if CGPDFDictionaryGetNumber(entry, "CA", &strokeAlphaVal) {
            state.strokeAlpha = CGFloat(strokeAlphaVal)
        }
        var lwVal: CGPDFReal = 1.0
        if CGPDFDictionaryGetNumber(entry, "LW", &lwVal) {
            state.lineWidth = CGFloat(lwVal)
        }
        var smaskDict: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(entry, "SMask", &smaskDict), smaskDict != nil {
            encounteredSoftMaskOrComplexShading = true
        }
    }

    func paintShading(named name: String) {
        if encounteredSoftMaskOrComplexShading { return }
        guard let resources = currentResources else {
            encounteredSoftMaskOrComplexShading = true
            return
        }
        var shadingDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "Shading", &shadingDict), let shadingDict else {
            encounteredSoftMaskOrComplexShading = true
            return
        }
        var entry: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(shadingDict, name, &entry), let entry else {
            encounteredSoftMaskOrComplexShading = true
            return
        }

        var shadingType: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(entry, "ShadingType", &shadingType) else {
            encounteredSoftMaskOrComplexShading = true
            return
        }

        var coordsArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(entry, "Coords", &coordsArray), let coordsArray else {
            encounteredSoftMaskOrComplexShading = true
            return
        }
        let coords = readNumberArray(coordsArray)

        var funcObj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(entry, "Function", &funcObj), let funcObj else {
            encounteredSoftMaskOrComplexShading = true
            return
        }

        let stops = sampleGradientStops(functionObject: funcObj)
        guard !stops.isEmpty else {
            encounteredSoftMaskOrComplexShading = true
            return
        }

        let gradId = "\(idPrefix)_g\(nextUniqueId())"
        gradientCount += 1

        let stopsMarkup = stops.map { stop -> String in
            let offsetStr = ProtoNumberFormatter.compact(stop.offset * 100.0, maxFractionDigits: 2)
            let hex = ProtoNumberFormatter.hexCss(stop.r, stop.g, stop.b)
            let effectiveOpacity = stop.a * state.fillAlpha
            if effectiveOpacity < 0.999 {
                return "<stop offset=\"\(offsetStr)%\" stop-color=\"\(hex)\" stop-opacity=\"\(ProtoNumberFormatter.compact(effectiveOpacity, maxFractionDigits: 4))\"/>"
            }
            return "<stop offset=\"\(offsetStr)%\" stop-color=\"\(hex)\"/>"
        }.joined()

        if shadingType == 2, coords.count >= 4 {
            let p0 = toSvgPoint(CGPoint(x: coords[0], y: coords[1]))
            let p1 = toSvgPoint(CGPoint(x: coords[2], y: coords[3]))
            defsMarkup.append(
                "<linearGradient id=\"\(gradId)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(ProtoNumberFormatter.compact(p0.x))\" y1=\"\(ProtoNumberFormatter.compact(p0.y))\" x2=\"\(ProtoNumberFormatter.compact(p1.x))\" y2=\"\(ProtoNumberFormatter.compact(p1.y))\">\(stopsMarkup)</linearGradient>"
            )
        } else if shadingType == 3, coords.count >= 6 {
            let p0 = toSvgPoint(CGPoint(x: coords[0], y: coords[1]))
            let p1 = toSvgPoint(CGPoint(x: coords[3], y: coords[4]))
            let det = abs(state.ctm.a * state.ctm.d - state.ctm.b * state.ctm.c)
            let scaleFactor = det > 0 ? sqrt(det) : 1.0
            let r0 = coords[2] * scaleFactor
            let r1 = coords[5] * scaleFactor
            defsMarkup.append(
                "<radialGradient id=\"\(gradId)\" gradientUnits=\"userSpaceOnUse\" fx=\"\(ProtoNumberFormatter.compact(p0.x))\" fy=\"\(ProtoNumberFormatter.compact(p0.y))\" fr=\"\(ProtoNumberFormatter.compact(r0))\" cx=\"\(ProtoNumberFormatter.compact(p1.x))\" cy=\"\(ProtoNumberFormatter.compact(p1.y))\" r=\"\(ProtoNumberFormatter.compact(r1))\">\(stopsMarkup)</radialGradient>"
            )
        } else {
            return
        }

        let clipAttr = state.clipPathId.map { " clip-path=\"url(#\($0))\"" } ?? ""
        bodyMarkup.append(
            "<rect x=\"0\" y=\"0\" width=\"\(ProtoNumberFormatter.compact(pageWidthPx))\" height=\"\(ProtoNumberFormatter.compact(pageHeightPx))\" fill=\"url(#\(gradId))\"\(clipAttr)/>"
        )
    }

    private struct GradientStop {
        let offset: CGFloat
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat
    }

    private func sampleGradientStops(functionObject: CGPDFObjectRef) -> [GradientStop] {
        // Evaluate PDF Function types 0 (Sampled), 2 (Exponential), and 3 (Stitching).
        let sampleOffsets: [CGFloat] = [0.0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875, 1.0]
        var result: [GradientStop] = []
        for t in sampleOffsets {
            if let comps = evaluatePdfFunction(functionObject, t: t) {
                let (r, g, b, a) = normalizeEvaluatedColor(comps)
                result.append(GradientStop(offset: t, r: r, g: g, b: b, a: a))
            }
        }
        return result
    }

    private func normalizeEvaluatedColor(_ comps: [CGFloat]) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        if comps.count >= 4 {
            // CMYK or RGBA; Quartz shadings are typically 3-component RGB or 1-component Gray.
            return (comps[0], comps[1], comps[2], comps[3])
        } else if comps.count == 3 {
            return (comps[0], comps[1], comps[2], 1.0)
        } else if comps.count == 1 {
            return (comps[0], comps[0], comps[0], 1.0)
        }
        return (0, 0, 0, 1)
    }

    private func evaluatePdfFunction(_ obj: CGPDFObjectRef, t rawT: CGFloat) -> [CGFloat]? {
        var dict: CGPDFDictionaryRef?
        var stream: CGPDFStreamRef?
        if CGPDFObjectGetValue(obj, .dictionary, &dict), let dict {
            return evaluatePdfFunctionDictionary(dict, stream: nil, t: rawT)
        }
        if CGPDFObjectGetValue(obj, .stream, &stream), let stream, let streamDict = CGPDFStreamGetDictionary(stream) {
            return evaluatePdfFunctionDictionary(streamDict, stream: stream, t: rawT)
        }
        return nil
    }

    private func evaluatePdfFunctionDictionary(_ dict: CGPDFDictionaryRef, stream: CGPDFStreamRef?, t rawT: CGFloat) -> [CGFloat]? {
        var funcType: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dict, "FunctionType", &funcType) else { return nil }

        var domain: [CGFloat] = [0, 1]
        var domainArr: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dict, "Domain", &domainArr), let domainArr {
            let parsed = readNumberArray(domainArr)
            if parsed.count >= 2 { domain = parsed }
        }
        let t = min(max(rawT, domain[0]), domain[1])

        switch funcType {
        case 2:
            var c0: [CGFloat] = [0]
            var c1: [CGFloat] = [1]
            var c0Arr: CGPDFArrayRef?
            var c1Arr: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "C0", &c0Arr), let c0Arr { c0 = readNumberArray(c0Arr) }
            if CGPDFDictionaryGetArray(dict, "C1", &c1Arr), let c1Arr { c1 = readNumberArray(c1Arr) }
            var exponent: CGPDFReal = 1.0
            CGPDFDictionaryGetNumber(dict, "N", &exponent)
            let count = min(c0.count, c1.count)
            let frac = pow(t, CGFloat(exponent))
            return (0..<count).map { idx in c0[idx] + frac * (c1[idx] - c0[idx]) }

        case 3:
            var funcsArr: CGPDFArrayRef?
            var boundsArr: CGPDFArrayRef?
            var encodeArr: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dict, "Functions", &funcsArr), let funcsArr else { return nil }
            let funcCount = CGPDFArrayGetCount(funcsArr)
            guard funcCount > 0 else { return nil }
            let bounds = (CGPDFDictionaryGetArray(dict, "Bounds", &boundsArr) && boundsArr != nil) ? readNumberArray(boundsArr!) : []
            let encode = (CGPDFDictionaryGetArray(dict, "Encode", &encodeArr) && encodeArr != nil) ? readNumberArray(encodeArr!) : []

            var subIndex = 0
            var low = domain[0]
            var high = domain[1]
            for i in 0..<bounds.count {
                if t < bounds[i] {
                    high = bounds[i]
                    break
                }
                low = bounds[i]
                subIndex = i + 1
            }
            subIndex = min(subIndex, funcCount - 1)
            let encLow = (subIndex * 2 < encode.count) ? encode[subIndex * 2] : 0
            let encHigh = (subIndex * 2 + 1 < encode.count) ? encode[subIndex * 2 + 1] : 1
            let mappedT = (high > low) ? encLow + ((t - low) / (high - low)) * (encHigh - encLow) : encLow
            var subFuncObj: CGPDFObjectRef?
            guard CGPDFArrayGetObject(funcsArr, subIndex, &subFuncObj), let subFuncObj else { return nil }
            return evaluatePdfFunction(subFuncObj, t: mappedT)

        case 0:
            guard let stream else { return nil }
            var format = CGPDFDataFormat.raw
            guard let cfData = CGPDFStreamCopyData(stream, &format) else { return nil }
            let bytes = cfData as Data
            var sizeArr: CGPDFArrayRef?
            var rangeArr: CGPDFArrayRef?
            var bitsPerSample: CGPDFInteger = 8
            guard CGPDFDictionaryGetArray(dict, "Size", &sizeArr), let sizeArr else { return nil }
            guard CGPDFDictionaryGetArray(dict, "Range", &rangeArr), let rangeArr else { return nil }
            CGPDFDictionaryGetInteger(dict, "BitsPerSample", &bitsPerSample)
            let sizes = readNumberArray(sizeArr)
            let ranges = readNumberArray(rangeArr)
            guard let sampleCountF = sizes.first, sampleCountF >= 2 else { return nil }
            let sampleCount = Int(sampleCountF)
            let outDim = ranges.count / 2
            guard outDim > 0 else { return nil }

            let norm = (domain[1] > domain[0]) ? (t - domain[0]) / (domain[1] - domain[0]) : 0
            let idxFloat = norm * CGFloat(sampleCount - 1)
            let idx0 = max(0, min(sampleCount - 1, Int(floor(idxFloat))))
            let idx1 = max(0, min(sampleCount - 1, Int(ceil(idxFloat))))
            let frac = idxFloat - CGFloat(idx0)

            func sampleValue(at sampleIdx: Int, channel: Int) -> CGFloat {
                let offset = sampleIdx * outDim + channel
                if bitsPerSample == 8, offset < bytes.count {
                    return CGFloat(bytes[offset]) / 255.0
                } else if bitsPerSample == 16, offset * 2 + 1 < bytes.count {
                    let hi = UInt16(bytes[offset * 2])
                    let lo = UInt16(bytes[offset * 2 + 1])
                    return CGFloat((hi << 8) | lo) / 65535.0
                }
                return 0
            }

            return (0..<outDim).map { ch in
                let v0 = sampleValue(at: idx0, channel: ch)
                let v1 = sampleValue(at: idx1, channel: ch)
                let rawVal = v0 + frac * (v1 - v0)
                let rMin = ranges[ch * 2]
                let rMax = ranges[ch * 2 + 1]
                return rMin + rawVal * (rMax - rMin)
            }

        default:
            return nil
        }
    }

    func executeXObject(named name: String, operatorTable: CGPDFOperatorTableRef) {
        guard let resources = currentResources else { return }
        var xobjDict: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjDict), let xobjDict else { return }
        var xobjStream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(xobjDict, name, &xobjStream), let xobjStream,
              let streamDict = CGPDFStreamGetDictionary(xobjStream)
        else { return }

        var subtypePtr: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(streamDict, "Subtype", &subtypePtr), let subtypePtr else { return }
        let subtype = String(cString: subtypePtr)

        if subtype == "Image" {
            encounteredEmbeddedRasterImage = true
            return
        }
        guard subtype == "Form" else { return }

        // Save graphics state and push XObject matrix + resources.
        stateStack.append(state)
        defer {
            if let restored = stateStack.popLast() {
                state = restored
            }
        }

        var matrixArr: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(streamDict, "Matrix", &matrixArr), let matrixArr {
            let m = readNumberArray(matrixArr)
            if m.count >= 6 {
                let formMatrix = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
                state.ctm = formMatrix.concatenating(state.ctm)
            }
        }

        var pushedResources = false
        var formResources: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(streamDict, "Resources", &formResources), let formResources {
            resourceStack.append(formResources)
            pushedResources = true
        }
        defer {
            if pushedResources {
                resourceStack.removeLast()
            }
        }

        if let activeResources = currentResources, let parentStream = contentStreamStack.last {
            let contentStream = CGPDFContentStreamCreateWithStream(xobjStream, activeResources, parentStream)
            contentStreamStack.append(contentStream)
            let subScanner = CGPDFScannerCreate(contentStream, operatorTable, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(subScanner)
            CGPDFScannerRelease(subScanner)
            contentStreamStack.removeLast()
            CGPDFContentStreamRelease(contentStream)
        }
    }

    func resolveFont(named name: String) -> PdfFontInfo {
        let cacheKey = "\(resourceStack.count):\(name)"
        if let cached = fontCache[cacheKey] {
            return cached
        }

        var baseFont = "System"
        var isTwoByteCid = false
        var defaultWidth: CGFloat = 1000
        var widths: [UInt32: CGFloat] = [:]
        var toUnicodeMap: [UInt32: String] = [:]
        var descriptorWeight: Double?
        var descriptorItalic = false

        if let resources = currentResources {
            var fontDict: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fontDict), let fontDict {
                var entry: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(fontDict, name, &entry), let entry {
                    var baseFontPtr: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(entry, "BaseFont", &baseFontPtr), let baseFontPtr {
                        baseFont = String(cString: baseFontPtr)
                    }
                    var subtypePtr: UnsafePointer<CChar>?
                    if CGPDFDictionaryGetName(entry, "Subtype", &subtypePtr), let subtypePtr {
                        let subtype = String(cString: subtypePtr)
                        isTwoByteCid = (subtype == "Type0")
                    }

                    // Parse /ToUnicode CMap
                    var toUnicodeStream: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(entry, "ToUnicode", &toUnicodeStream), let toUnicodeStream {
                        var format = CGPDFDataFormat.raw
                        if let cfData = CGPDFStreamCopyData(toUnicodeStream, &format),
                           let cmapText = String(data: cfData as Data, encoding: .isoLatin1)
                        {
                            toUnicodeMap = parseToUnicodeCMap(cmapText)
                        }
                    }

                    // Parse widths and font descriptor
                    if isTwoByteCid {
                        var descendants: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(entry, "DescendantFonts", &descendants),
                           let descendants, CGPDFArrayGetCount(descendants) > 0
                        {
                            var descFont: CGPDFDictionaryRef?
                            if CGPDFArrayGetDictionary(descendants, 0, &descFont), let descFont {
                                var dw: CGPDFReal = 1000
                                if CGPDFDictionaryGetNumber(descFont, "DW", &dw) {
                                    defaultWidth = CGFloat(dw)
                                }
                                var wArr: CGPDFArrayRef?
                                if CGPDFDictionaryGetArray(descFont, "W", &wArr), let wArr {
                                    widths = parseCidWidthsArray(wArr)
                                }
                                var fdDict: CGPDFDictionaryRef?
                                if CGPDFDictionaryGetDictionary(descFont, "FontDescriptor", &fdDict), let fdDict {
                                    parseFontDescriptor(fdDict, weight: &descriptorWeight, isItalic: &descriptorItalic)
                                }
                            }
                        }
                    } else {
                        var firstChar: CGPDFInteger = 0
                        CGPDFDictionaryGetInteger(entry, "FirstChar", &firstChar)
                        var widthsArr: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(entry, "Widths", &widthsArr), let widthsArr {
                            let nums = readNumberArray(widthsArr)
                            for (idx, w) in nums.enumerated() {
                                widths[UInt32(max(0, Int(firstChar) + idx))] = w
                            }
                        }
                        var fdDict: CGPDFDictionaryRef?
                        if CGPDFDictionaryGetDictionary(entry, "FontDescriptor", &fdDict), let fdDict {
                            parseFontDescriptor(fdDict, weight: &descriptorWeight, isItalic: &descriptorItalic)
                        }
                    }
                }
            }
        }

        let fontWeight = extractFontWeight(fromBaseFont: baseFont, descriptorWeight: descriptorWeight)
        let fontFamilyCss = inferFontFamilyCss(fromBaseFont: baseFont)
        let isItalic = descriptorItalic
            || baseFont.localizedCaseInsensitiveContains("Italic")
            || baseFont.localizedCaseInsensitiveContains("Oblique")

        let info = PdfFontInfo(
            baseFontName: baseFont,
            fontWeight: fontWeight,
            fontFamilyCss: fontFamilyCss,
            isItalic: isItalic,
            isTwoByteCid: isTwoByteCid,
            defaultWidth: defaultWidth,
            widths: widths,
            toUnicodeMap: toUnicodeMap
        )
        fontCache[cacheKey] = info
        return info
    }

    private func parseFontDescriptor(_ dict: CGPDFDictionaryRef, weight: inout Double?, isItalic: inout Bool) {
        var wVal: CGPDFReal = 0
        if CGPDFDictionaryGetNumber(dict, "FontWeight", &wVal), wVal >= 100, wVal <= 950 {
            weight = Double(wVal)
        }
        var italicAngle: CGPDFReal = 0
        if CGPDFDictionaryGetNumber(dict, "ItalicAngle", &italicAngle), abs(italicAngle) > 0.5 {
            isItalic = true
        }
    }

    private func extractFontWeight(fromBaseFont baseFont: String, descriptorWeight: Double?) -> Double {
        // Check variable font wght hex suffix (e.g. wght00064000 -> 400.0, matching Apple Quartz PDFs).
        if let range = baseFont.range(of: #"wght([0-9A-Fa-f]+)$"#, options: .regularExpression) {
            let hexPart = String(baseFont[range].dropFirst(4))
            if let fixedVal = UInt64(hexPart, radix: 16), fixedVal > 0 {
                let decoded = Double(fixedVal) / 65536.0
                if decoded >= 50 && decoded <= 1000 {
                    return decoded
                }
            }
        }
        if let descriptorWeight {
            return descriptorWeight
        }
        let lower = baseFont.lowercased()
        if lower.contains("ultralight") { return 100 }
        if lower.contains("thin") { return 200 }
        if lower.contains("light") { return 300 }
        if lower.contains("medium") { return 500 }
        if lower.contains("semibold") || lower.contains("demibold") { return 600 }
        if lower.contains("extrabold") || lower.contains("heavy") { return 800 }
        if lower.contains("black") { return 900 }
        if lower.contains("bold") { return 700 }
        return 400
    }

    private func inferFontFamilyCss(fromBaseFont baseFont: String) -> String {
        // Strip PDF 6-char subset prefix like "ABCDEF+"
        let cleanName: String
        if let plusIdx = baseFont.firstIndex(of: "+") {
            cleanName = String(baseFont[baseFont.index(after: plusIdx)...])
        } else {
            cleanName = baseFont
        }
        let lower = cleanName.lowercased()
        if lower.contains("mono") || lower.contains("menlo") || lower.contains("courier") {
            return "ui-monospace, SFMono-Regular, Menlo, monospace"
        }
        if lower.contains("rounded") {
            return "ui-rounded, -apple-system, system-ui"
        }
        if lower.contains("newyork") || lower.contains("serif") || lower.contains("georgia") {
            return "ui-serif, New York, Georgia, serif"
        }
        if lower.hasPrefix(".sf") || lower.hasPrefix("sfpro") || lower.hasPrefix("sfui") || lower.hasPrefix("sfcompact") || lower == "system" {
            return "-apple-system, system-ui"
        }
        let familyPart = cleanName.split(separator: "-").first.map(String.init) ?? cleanName
        return "'\(familyPart)', -apple-system, system-ui"
    }

    private func parseCidWidthsArray(_ array: CGPDFArrayRef) -> [UInt32: CGFloat] {
        var widths: [UInt32: CGFloat] = [:]
        let count = CGPDFArrayGetCount(array)
        var i = 0
        while i < count {
            var firstCid: CGPDFInteger = 0
            guard CGPDFArrayGetInteger(array, i, &firstCid) else {
                i += 1
                continue
            }
            i += 1
            guard i < count else { break }

            var nestedArr: CGPDFArrayRef?
            if CGPDFArrayGetArray(array, i, &nestedArr), let nestedArr {
                let nums = readNumberArray(nestedArr)
                for (offset, w) in nums.enumerated() {
                    widths[UInt32(max(0, Int(firstCid) + offset))] = w
                }
                i += 1
            } else {
                var lastCid: CGPDFInteger = 0
                var widthVal: CGPDFReal = 0
                if i + 1 < count,
                   CGPDFArrayGetInteger(array, i, &lastCid),
                   CGPDFArrayGetNumber(array, i + 1, &widthVal)
                {
                    if lastCid >= firstCid && (lastCid - firstCid) < 65536 {
                        for cid in firstCid...lastCid {
                            widths[UInt32(max(0, cid))] = CGFloat(widthVal)
                        }
                    }
                    i += 2
                } else {
                    i += 1
                }
            }
        }
        return widths
    }

    private func parseToUnicodeCMap(_ text: String) -> [UInt32: String] {
        var map: [UInt32: String] = [:]

        func decodeHexToScalar(_ hex: String) -> UInt32 {
            UInt32(hex, radix: 16) ?? 0
        }

        func decodeHexToUtf16String(_ hex: String) -> String {
            var codeUnits: [UInt16] = []
            var idx = hex.startIndex
            while idx < hex.endIndex {
                let nextIdx = hex.index(idx, offsetBy: min(4, hex.distance(from: idx, to: hex.endIndex)))
                let chunk = String(hex[idx..<nextIdx])
                if let val = UInt16(chunk, radix: 16) {
                    codeUnits.append(val)
                }
                idx = nextIdx
            }
            return String(decoding: codeUnits, as: UTF16.self)
        }

        func extractHexTokens(from line: String) -> [String] {
            var tokens: [String] = []
            var current = ""
            var inside = false
            for ch in line {
                if ch == "<" {
                    inside = true
                    current = ""
                } else if ch == ">" {
                    if inside {
                        tokens.append(current)
                        inside = false
                    }
                } else if inside && !ch.isWhitespace {
                    current.append(ch)
                }
            }
            return tokens
        }

        enum Mode { case none, bfchar, bfrange }
        var mode: Mode = .none

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix("beginbfchar") {
                mode = .bfchar
                continue
            }
            if line.hasSuffix("endbfchar") {
                mode = .none
                continue
            }
            if line.hasSuffix("beginbfrange") {
                mode = .bfrange
                continue
            }
            if line.hasSuffix("endbfrange") {
                mode = .none
                continue
            }

            switch mode {
            case .none:
                break
            case .bfchar:
                let tokens = extractHexTokens(from: line)
                var i = 0
                while i + 1 < tokens.count {
                    let src = decodeHexToScalar(tokens[i])
                    let dst = decodeHexToUtf16String(tokens[i + 1])
                    if !dst.isEmpty {
                        map[src] = dst
                    }
                    i += 2
                }
            case .bfrange:
                let tokens = extractHexTokens(from: line)
                guard tokens.count >= 3 else { continue }
                let startCid = decodeHexToScalar(tokens[0])
                let endCid = decodeHexToScalar(tokens[1])
                guard endCid >= startCid && (endCid - startCid) < 4096 else { continue }
                if line.contains("[") {
                    for offset in 0...Int(endCid - startCid) {
                        let tokenIdx = 2 + offset
                        guard tokenIdx < tokens.count else { break }
                        let dst = decodeHexToUtf16String(tokens[tokenIdx])
                        if !dst.isEmpty {
                            map[startCid + UInt32(offset)] = dst
                        }
                    }
                } else {
                    let dstHex = tokens[2]
                    if dstHex.count <= 4, let baseCode = UInt32(dstHex, radix: 16) {
                        for offset in 0...Int(endCid - startCid) {
                            if let scalar = UnicodeScalar(baseCode + UInt32(offset)) {
                                map[startCid + UInt32(offset)] = String(scalar)
                            }
                        }
                    } else {
                        var baseStr = decodeHexToUtf16String(dstHex)
                        if let lastScalar = baseStr.unicodeScalars.last {
                            let prefix = String(baseStr.unicodeScalars.dropLast())
                            for offset in 0...Int(endCid - startCid) {
                                if let nextScalar = UnicodeScalar(lastScalar.value + UInt32(offset)) {
                                    map[startCid + UInt32(offset)] = prefix + String(nextScalar)
                                }
                            }
                        } else {
                            baseStr = ""
                        }
                    }
                }
            }
        }
        return map
    }

    func showTextElements(_ elements: [PdfTextShowElement]) {
        guard inTextObject, let fontName = state.fontName else { return }
        let font = resolveFont(named: fontName)

        var runCharacters = ""
        var glyphXs: [CGFloat] = []
        var firstBaselineY: CGFloat?
        var effectiveFontSizePx: CGFloat = state.fontSize
        var nonHorizontalTransform: CGAffineTransform?

        for elem in elements {
            switch elem {
            case .adjustment(let tjAmount):
                let tx = (-tjAmount / 1000.0) * state.fontSize * (state.horizontalScaling / 100.0)
                textMatrix = CGAffineTransform(translationX: tx, y: 0).concatenating(textMatrix)

            case .bytes(let rawBytes):
                let step = font.isTwoByteCid ? 2 : 1
                var idx = 0
                while idx + step <= rawBytes.count {
                    let code: UInt32
                    if step == 2 {
                        code = (UInt32(rawBytes[idx]) << 8) | UInt32(rawBytes[idx + 1])
                    } else {
                        code = UInt32(rawBytes[idx])
                    }
                    idx += step

                    // Text rendering matrix Trm = T_textState * Tm * CTM
                    let textStateMatrix = CGAffineTransform(
                        a: state.fontSize * (state.horizontalScaling / 100.0),
                        b: 0,
                        c: 0,
                        d: state.fontSize,
                        tx: 0,
                        ty: state.rise
                    )
                    let trm = textStateMatrix.concatenating(textMatrix).concatenating(state.ctm)
                    let originSvgX = trm.tx
                    let originSvgY = pageHeightPx - trm.ty

                    if firstBaselineY == nil {
                        firstBaselineY = originSvgY
                        effectiveFontSizePx = hypot(trm.a, trm.b)
                        if effectiveFontSizePx < 0.1 {
                            effectiveFontSizePx = hypot(trm.c, trm.d)
                        }
                        // Detect rotated or skewed text
                        if abs(trm.b) > 0.05 || abs(trm.c) > 0.05 {
                            let scale = max(0.001, effectiveFontSizePx)
                            nonHorizontalTransform = CGAffineTransform(
                                a: trm.a / scale,
                                b: -trm.b / scale,
                                c: -trm.c / scale,
                                d: trm.d / scale,
                                tx: originSvgX,
                                ty: originSvgY
                            )
                        }
                    }

                    let decoded: String
                    if let mapped = font.toUnicodeMap[code] {
                        decoded = mapped
                    } else if code >= 32 && code < 127, let scalar = UnicodeScalar(code) {
                        decoded = String(scalar)
                    } else {
                        decoded = ""
                    }

                    if !decoded.isEmpty {
                        runCharacters += decoded
                        for _ in decoded {
                            glyphXs.append(originSvgX)
                        }
                    }

                    let glyphWidth = font.widths[code] ?? font.defaultWidth
                    let isSpace = (decoded == " ")
                    let advanceX = ((glyphWidth / 1000.0) * state.fontSize + state.charSpacing + (isSpace ? state.wordSpacing : 0)) * (state.horizontalScaling / 100.0)
                    textMatrix = CGAffineTransform(translationX: advanceX, y: 0).concatenating(textMatrix)
                }
            }
        }

        let trimmed = runCharacters.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let baselineY = firstBaselineY, state.renderingMode != 3 else { return }

        textRuns.append(
            ExtractedPdfTextRun(
                text: runCharacters,
                fontSizePx: effectiveFontSizePx,
                fontWeight: font.fontWeight,
                fontFamilyCss: font.fontFamilyCss,
                isItalic: font.isItalic,
                glyphOriginXsPx: glyphXs,
                baselineYPx: baselineY,
                fillHex: ProtoNumberFormatter.hexCss(state.fillColor.r, state.fillColor.g, state.fillColor.b),
                fillOpacity: state.fillAlpha,
                transformMatrix: nonHorizontalTransform,
                clipPathId: state.clipPathId
            )
        )
    }

    func readNumberArray(_ array: CGPDFArrayRef) -> [CGFloat] {
        let count = CGPDFArrayGetCount(array)
        var out: [CGFloat] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            var val: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, i, &val) {
                out.append(CGFloat(val))
            }
        }
        return out
    }
}

private enum PdfTextShowElement {
    case bytes([UInt8])
    case adjustment(CGFloat)
}

enum QuartzPdfVectorAndTextExtractor {
    private static let sanFranciscoAscentRatio: CGFloat = 1950.0 / 2048.0

    static func extractSvg(
        fromPdfData pdfData: Data,
        boundsPt: CGSize,
        pixelScale: CGFloat,
        isSwiftUiDrawingLayer: Bool,
        idPrefix: String,
        nextUniqueId: @escaping () -> Int,
        suppressPdfTextOutput: Bool = false
    ) -> ExtractedPdfDrawingResult {
        guard let provider = CGDataProvider(data: pdfData as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1)
        else {
            return ExtractedPdfDrawingResult(
                svgMarkup: "",
                textRuns: [],
                vectorPathCount: 0,
                gradientCount: 0,
                encounteredEmbeddedRasterImage: false,
                encounteredSoftMaskOrComplexShading: false
            )
        }

        let mediaBox = page.getBoxRect(.mediaBox)
        let widthPx = mediaBox.width > 0 ? mediaBox.width : boundsPt.width * pixelScale
        let heightPx = mediaBox.height > 0 ? mediaBox.height : boundsPt.height * pixelScale

        let interpreter = PdfStreamInterpreter(
            pageWidthPx: widthPx,
            pageHeightPx: heightPx,
            pixelScale: pixelScale,
            idPrefix: idPrefix,
            nextUniqueId: nextUniqueId
        )

        if let pageDict = page.dictionary {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(pageDict, "Resources", &resources), let resources {
                interpreter.resourceStack.append(resources)
            }
        }

        let operatorTable = makeOperatorTable()
        let contentStream = CGPDFContentStreamCreateWithPage(page)
        interpreter.contentStreamStack.append(contentStream)
        let scanner = CGPDFScannerCreate(contentStream, operatorTable, Unmanaged.passUnretained(interpreter).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        interpreter.contentStreamStack.removeLast()
        CGPDFContentStreamRelease(contentStream)
        CGPDFOperatorTableRelease(operatorTable)

        // Coalesce adjacent text runs on the same horizontal baseline with identical styling
        // (e.g. .monospacedDigit() tabular digits or split inline glyph runs from Quartz).
        var coalescedRuns: [ExtractedPdfTextRun] = []
        for run in interpreter.textRuns {
            if let last = coalescedRuns.last,
               last.transformMatrix == nil,
               run.transformMatrix == nil,
               abs(last.baselineYPx - run.baselineYPx) <= 0.75,
               abs(last.fontSizePx - run.fontSizePx) <= 0.25,
               abs(last.fontWeight - run.fontWeight) <= 0.5,
               last.fontFamilyCss == run.fontFamilyCss,
               last.isItalic == run.isItalic,
               last.fillHex == run.fillHex,
               abs(last.fillOpacity - run.fillOpacity) <= 0.001,
               last.clipPathId == run.clipPathId,
               let prevLastX = last.glyphOriginXsPx.last,
               let nextFirstX = run.glyphOriginXsPx.first,
               nextFirstX >= prevLastX - 1.0,
               nextFirstX - prevLastX <= last.fontSizePx * 2.5
            {
                let merged = ExtractedPdfTextRun(
                    text: last.text + run.text,
                    fontSizePx: last.fontSizePx,
                    fontWeight: last.fontWeight,
                    fontFamilyCss: last.fontFamilyCss,
                    isItalic: last.isItalic,
                    glyphOriginXsPx: last.glyphOriginXsPx + run.glyphOriginXsPx,
                    baselineYPx: last.baselineYPx,
                    fillHex: last.fillHex,
                    fillOpacity: last.fillOpacity,
                    transformMatrix: nil,
                    clipPathId: last.clipPathId
                )
                coalescedRuns[coalescedRuns.count - 1] = merged
            } else {
                coalescedRuns.append(run)
            }
        }

        // Emit SVG <text> runs with San Francisco baseline pixel snapping when tight SwiftUI Text layer.
        var baselineSnapOffset: CGFloat = 0
        if isSwiftUiDrawingLayer, let firstRun = coalescedRuns.first, firstRun.transformMatrix == nil {
            let expectedBaseline = floor(firstRun.fontSizePx * sanFranciscoAscentRatio + 0.5)
            let candidateDelta = expectedBaseline - firstRun.baselineYPx.rounded()
            if abs(candidateDelta) <= max(3.0, pixelScale * 1.5) {
                baselineSnapOffset = candidateDelta
            }
        }

        var textSvgParts: [String] = []
        for run in coalescedRuns {
            let opsz = min(28.0, max(17.0, Double(run.fontSizePx / max(1.0, pixelScale))))
            var style = "font-weight:\(ProtoNumberFormatter.compact(CGFloat(run.fontWeight), maxFractionDigits: 1));"
            style += "font-variation-settings:'opsz' \(ProtoNumberFormatter.compact(CGFloat(opsz), maxFractionDigits: 2));"
            if run.fontFamilyCss != "-apple-system, system-ui" {
                style += "font-family:\(run.fontFamilyCss);"
            }
            if run.isItalic {
                style += "font-style:italic;"
            }

            let opacityAttr = run.fillOpacity < 0.999
                ? " fill-opacity=\"\(ProtoNumberFormatter.compact(run.fillOpacity, maxFractionDigits: 4))\""
                : ""
            let clipAttr = run.clipPathId.map { " clip-path=\"url(#\($0))\"" } ?? ""

            if let matrix = run.transformMatrix {
                let mStr = "\(ProtoNumberFormatter.compact(matrix.a)),\(ProtoNumberFormatter.compact(matrix.b)),\(ProtoNumberFormatter.compact(matrix.c)),\(ProtoNumberFormatter.compact(matrix.d)),\(ProtoNumberFormatter.compact(matrix.tx)),\(ProtoNumberFormatter.compact(matrix.ty))"
                textSvgParts.append(
                    "<text x=\"0\" y=\"0\" transform=\"matrix(\(mStr))\" font-size=\"\(ProtoNumberFormatter.compact(run.fontSizePx, maxFractionDigits: 2))\" style=\"\(style)\" fill=\"\(run.fillHex)\"\(opacityAttr)\(clipAttr)>\(ProtoNumberFormatter.htmlEscape(run.text))</text>"
                )
            } else {
                let xs = run.glyphOriginXsPx.map { String(Int(floor($0 + 0.0001))) }.joined(separator: " ")
                let y = Int(run.baselineYPx.rounded() + baselineSnapOffset)
                textSvgParts.append(
                    "<text x=\"\(xs)\" y=\"\(y)\" font-size=\"\(ProtoNumberFormatter.compact(run.fontSizePx, maxFractionDigits: 2))\" style=\"\(style)\" fill=\"\(run.fillHex)\"\(opacityAttr)\(clipAttr)>\(ProtoNumberFormatter.htmlEscape(run.text))</text>"
                )
            }
        }

        let defsSection = interpreter.defsMarkup.isEmpty ? "" : "<defs>\(interpreter.defsMarkup.joined())</defs>"
        let combinedInner = defsSection + interpreter.bodyMarkup.joined() + (suppressPdfTextOutput ? "" : textSvgParts.joined())

        guard !combinedInner.isEmpty else {
            return ExtractedPdfDrawingResult(
                svgMarkup: "",
                textRuns: coalescedRuns,
                vectorPathCount: interpreter.vectorPathCount,
                gradientCount: interpreter.gradientCount,
                encounteredEmbeddedRasterImage: interpreter.encounteredEmbeddedRasterImage,
                encounteredSoftMaskOrComplexShading: interpreter.encounteredSoftMaskOrComplexShading
            )
        }

        let svg = "<svg width=\"\(ProtoNumberFormatter.compact(widthPx))\" height=\"\(ProtoNumberFormatter.compact(heightPx))\" style=\"position:absolute;left:0;top:0;overflow:visible;font-family:-apple-system,system-ui;white-space:pre;-webkit-font-smoothing:antialiased;text-rendering:geometricPrecision\">\(combinedInner)</svg>"

        return ExtractedPdfDrawingResult(
            svgMarkup: svg,
            textRuns: coalescedRuns,
            vectorPathCount: interpreter.vectorPathCount,
            gradientCount: interpreter.gradientCount,
            encounteredEmbeddedRasterImage: interpreter.encounteredEmbeddedRasterImage,
            encounteredSoftMaskOrComplexShading: interpreter.encounteredSoftMaskOrComplexShading
        )
    }

    private static func makeOperatorTable() -> CGPDFOperatorTableRef {
        let table = CGPDFOperatorTableCreate()!

        @inline(__always)
        func ctx(_ info: UnsafeMutableRawPointer?) -> PdfStreamInterpreter {
            Unmanaged<PdfStreamInterpreter>.fromOpaque(info!).takeUnretainedValue()
        }

        @inline(__always)
        func popNum(_ scanner: CGPDFScannerRef) -> CGFloat {
            var v: CGPDFReal = 0
            CGPDFScannerPopNumber(scanner, &v)
            return CGFloat(v)
        }

        @inline(__always)
        func popName(_ scanner: CGPDFScannerRef) -> String? {
            var ptr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &ptr), let ptr else { return nil }
            return String(cString: ptr)
        }

        @inline(__always)
        func popBytes(_ scanner: CGPDFScannerRef) -> [UInt8]? {
            var pdfStr: CGPDFStringRef?
            guard CGPDFScannerPopString(scanner, &pdfStr), let pdfStr else { return nil }
            let length = CGPDFStringGetLength(pdfStr)
            guard length > 0, let ptr = CGPDFStringGetBytePtr(pdfStr) else { return [] }
            return Array(UnsafeBufferPointer(start: ptr, count: length))
        }

        // Graphics state
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let c = ctx(info)
            c.stateStack.append(c.state)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let c = ctx(info)
            if let popped = c.stateStack.popLast() {
                c.state = popped
            }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let f = popNum(scanner), e = popNum(scanner), d = popNum(scanner)
            let cVal = popNum(scanner), b = popNum(scanner), a = popNum(scanner)
            let m = CGAffineTransform(a: a, b: b, c: cVal, d: d, tx: e, ty: f)
            let c = ctx(info)
            c.state.ctm = m.concatenating(c.state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "w") { scanner, info in
            ctx(info).state.lineWidth = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "J") { scanner, info in
            ctx(info).state.lineCap = Int(popNum(scanner))
        }
        CGPDFOperatorTableSetCallback(table, "j") { scanner, info in
            ctx(info).state.lineJoin = Int(popNum(scanner))
        }
        CGPDFOperatorTableSetCallback(table, "M") { scanner, info in
            ctx(info).state.miterLimit = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "d") { scanner, info in
            let phase = popNum(scanner)
            var arr: CGPDFArrayRef?
            CGPDFScannerPopArray(scanner, &arr)
            let c = ctx(info)
            c.state.dashPhase = phase
            c.state.dashArray = arr.map { c.readNumberArray($0) } ?? []
        }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
            if let name = popName(scanner) {
                ctx(info).applyExtGState(named: name)
            }
        }

        // Color operators
        CGPDFOperatorTableSetCallback(table, "cs") { scanner, info in
            if let name = popName(scanner) {
                let c = ctx(info)
                c.state.fillColorSpace = c.resolveColorSpaceKind(named: name)
            }
        }
        CGPDFOperatorTableSetCallback(table, "CS") { scanner, info in
            if let name = popName(scanner) {
                let c = ctx(info)
                c.state.strokeColorSpace = c.resolveColorSpaceKind(named: name)
            }
        }
        CGPDFOperatorTableSetCallback(table, "g") { scanner, info in
            let v = popNum(scanner)
            let c = ctx(info)
            c.state.fillColorSpace = .deviceGray
            c.state.fillColor = (v, v, v)
        }
        CGPDFOperatorTableSetCallback(table, "G") { scanner, info in
            let v = popNum(scanner)
            let c = ctx(info)
            c.state.strokeColorSpace = .deviceGray
            c.state.strokeColor = (v, v, v)
        }
        CGPDFOperatorTableSetCallback(table, "rg") { scanner, info in
            let b = popNum(scanner), g = popNum(scanner), r = popNum(scanner)
            let c = ctx(info)
            c.state.fillColorSpace = .deviceRgb
            c.state.fillColor = (r, g, b)
        }
        CGPDFOperatorTableSetCallback(table, "RG") { scanner, info in
            let b = popNum(scanner), g = popNum(scanner), r = popNum(scanner)
            let c = ctx(info)
            c.state.strokeColorSpace = .deviceRgb
            c.state.strokeColor = (r, g, b)
        }
        CGPDFOperatorTableSetCallback(table, "k") { scanner, info in
            let k = popNum(scanner), y = popNum(scanner), m = popNum(scanner), cy = popNum(scanner)
            let c = ctx(info)
            c.state.fillColorSpace = .deviceCmyk
            c.state.fillColor = ((1 - cy) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k))
        }
        CGPDFOperatorTableSetCallback(table, "K") { scanner, info in
            let k = popNum(scanner), y = popNum(scanner), m = popNum(scanner), cy = popNum(scanner)
            let c = ctx(info)
            c.state.strokeColorSpace = .deviceCmyk
            c.state.strokeColor = ((1 - cy) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k))
        }

        func popColorForSpace(_ scanner: CGPDFScannerRef, kind: PdfColorSpaceKind, allowPatternName: Bool) -> (CGFloat, CGFloat, CGFloat)? {
            if allowPatternName && kind == .pattern {
                _ = popName(scanner)
                return nil
            }
            switch kind {
            case .deviceGray:
                let v = popNum(scanner)
                return (v, v, v)
            case .deviceRgb:
                let b = popNum(scanner), g = popNum(scanner), r = popNum(scanner)
                return (r, g, b)
            case .deviceCmyk:
                let k = popNum(scanner), y = popNum(scanner), m = popNum(scanner), cy = popNum(scanner)
                return ((1 - cy) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k))
            case .pattern:
                return nil
            }
        }

        CGPDFOperatorTableSetCallback(table, "sc") { scanner, info in
            let c = ctx(info)
            if let rgb = popColorForSpace(scanner, kind: c.state.fillColorSpace, allowPatternName: false) {
                c.state.fillColor = rgb
            }
        }
        CGPDFOperatorTableSetCallback(table, "SC") { scanner, info in
            let c = ctx(info)
            if let rgb = popColorForSpace(scanner, kind: c.state.strokeColorSpace, allowPatternName: false) {
                c.state.strokeColor = rgb
            }
        }
        CGPDFOperatorTableSetCallback(table, "scn") { scanner, info in
            let c = ctx(info)
            if let rgb = popColorForSpace(scanner, kind: c.state.fillColorSpace, allowPatternName: true) {
                c.state.fillColor = rgb
            }
        }
        CGPDFOperatorTableSetCallback(table, "SCN") { scanner, info in
            let c = ctx(info)
            if let rgb = popColorForSpace(scanner, kind: c.state.strokeColorSpace, allowPatternName: true) {
                c.state.strokeColor = rgb
            }
        }

        // Path construction
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            let y = popNum(scanner), x = popNum(scanner)
            let pt = CGPoint(x: x, y: y)
            let c = ctx(info)
            c.currentPath.append(.moveTo(pt))
            c.currentPoint = pt
            c.subpathStartPoint = pt
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            let y = popNum(scanner), x = popNum(scanner)
            let pt = CGPoint(x: x, y: y)
            let c = ctx(info)
            c.currentPath.append(.lineTo(pt))
            c.currentPoint = pt
        }
        CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
            let y3 = popNum(scanner), x3 = popNum(scanner)
            let y2 = popNum(scanner), x2 = popNum(scanner)
            let y1 = popNum(scanner), x1 = popNum(scanner)
            let c = ctx(info)
            c.currentPath.append(.curveTo(CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2), CGPoint(x: x3, y: y3)))
            c.currentPoint = CGPoint(x: x3, y: y3)
        }
        CGPDFOperatorTableSetCallback(table, "v") { scanner, info in
            let y3 = popNum(scanner), x3 = popNum(scanner)
            let y2 = popNum(scanner), x2 = popNum(scanner)
            let c = ctx(info)
            c.currentPath.append(.curveTo(c.currentPoint, CGPoint(x: x2, y: y2), CGPoint(x: x3, y: y3)))
            c.currentPoint = CGPoint(x: x3, y: y3)
        }
        CGPDFOperatorTableSetCallback(table, "y") { scanner, info in
            let y3 = popNum(scanner), x3 = popNum(scanner)
            let y1 = popNum(scanner), x1 = popNum(scanner)
            let endPt = CGPoint(x: x3, y: y3)
            let c = ctx(info)
            c.currentPath.append(.curveTo(CGPoint(x: x1, y: y1), endPt, endPt))
            c.currentPoint = endPt
        }
        CGPDFOperatorTableSetCallback(table, "h") { _, info in
            let c = ctx(info)
            c.currentPath.append(.closePath)
            c.currentPoint = c.subpathStartPoint
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            let h = popNum(scanner), w = popNum(scanner), y = popNum(scanner), x = popNum(scanner)
            let p0 = CGPoint(x: x, y: y)
            let c = ctx(info)
            c.currentPath.append(.moveTo(p0))
            c.currentPath.append(.lineTo(CGPoint(x: x + w, y: y)))
            c.currentPath.append(.lineTo(CGPoint(x: x + w, y: y + h)))
            c.currentPath.append(.lineTo(CGPoint(x: x, y: y + h)))
            c.currentPath.append(.closePath)
            c.currentPoint = p0
            c.subpathStartPoint = p0
        }

        // Clipping
        CGPDFOperatorTableSetCallback(table, "W") { _, info in
            ctx(info).pendingClipRule = .nonzero
        }
        CGPDFOperatorTableSetCallback(table, "W*") { _, info in
            ctx(info).pendingClipRule = .evenodd
        }

        // Path painting
        CGPDFOperatorTableSetCallback(table, "S") { _, info in
            ctx(info).paintCurrentPath(fill: false, fillEvenOdd: false, stroke: true, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "s") { _, info in
            ctx(info).paintCurrentPath(fill: false, fillEvenOdd: false, stroke: true, closeFirst: true)
        }
        CGPDFOperatorTableSetCallback(table, "f") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: false, stroke: false, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "F") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: false, stroke: false, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "f*") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: true, stroke: false, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "B") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: false, stroke: true, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "B*") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: true, stroke: true, closeFirst: false)
        }
        CGPDFOperatorTableSetCallback(table, "b") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: false, stroke: true, closeFirst: true)
        }
        CGPDFOperatorTableSetCallback(table, "b*") { _, info in
            ctx(info).paintCurrentPath(fill: true, fillEvenOdd: true, stroke: true, closeFirst: true)
        }
        CGPDFOperatorTableSetCallback(table, "n") { _, info in
            let c = ctx(info)
            c.applyPendingClipIfNeeded()
            c.currentPath.removeAll(keepingCapacity: true)
        }

        // Shadings & XObjects
        CGPDFOperatorTableSetCallback(table, "sh") { scanner, info in
            if let name = popName(scanner) {
                ctx(info).paintShading(named: name)
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            if let name = popName(scanner) {
                let nestedTable = QuartzPdfVectorAndTextExtractor.makeOperatorTable()
                ctx(info).executeXObject(named: name, operatorTable: nestedTable)
                CGPDFOperatorTableRelease(nestedTable)
            }
        }

        // Text operators
        CGPDFOperatorTableSetCallback(table, "BT") { _, info in
            let c = ctx(info)
            c.inTextObject = true
            c.textMatrix = .identity
            c.textLineMatrix = .identity
        }
        CGPDFOperatorTableSetCallback(table, "ET") { _, info in
            ctx(info).inTextObject = false
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            let size = popNum(scanner)
            let name = popName(scanner)
            let c = ctx(info)
            c.state.fontName = name
            c.state.fontSize = size
        }
        CGPDFOperatorTableSetCallback(table, "Tc") { scanner, info in
            ctx(info).state.charSpacing = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Tw") { scanner, info in
            ctx(info).state.wordSpacing = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Tz") { scanner, info in
            ctx(info).state.horizontalScaling = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "TL") { scanner, info in
            ctx(info).state.leading = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Ts") { scanner, info in
            ctx(info).state.rise = popNum(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in
            ctx(info).state.renderingMode = Int(popNum(scanner))
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
            let f = popNum(scanner), e = popNum(scanner), d = popNum(scanner)
            let cVal = popNum(scanner), b = popNum(scanner), a = popNum(scanner)
            let m = CGAffineTransform(a: a, b: b, c: cVal, d: d, tx: e, ty: f)
            let c = ctx(info)
            c.textMatrix = m
            c.textLineMatrix = m
        }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, info in
            let ty = popNum(scanner), tx = popNum(scanner)
            let c = ctx(info)
            c.textLineMatrix = CGAffineTransform(translationX: tx, y: ty).concatenating(c.textLineMatrix)
            c.textMatrix = c.textLineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "TD") { scanner, info in
            let ty = popNum(scanner), tx = popNum(scanner)
            let c = ctx(info)
            c.state.leading = -ty
            c.textLineMatrix = CGAffineTransform(translationX: tx, y: ty).concatenating(c.textLineMatrix)
            c.textMatrix = c.textLineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "T*") { _, info in
            let c = ctx(info)
            c.textLineMatrix = CGAffineTransform(translationX: 0, y: -c.state.leading).concatenating(c.textLineMatrix)
            c.textMatrix = c.textLineMatrix
        }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            if let bytes = popBytes(scanner) {
                ctx(info).showTextElements([.bytes(bytes)])
            }
        }
        CGPDFOperatorTableSetCallback(table, "'") { scanner, info in
            let c = ctx(info)
            c.textLineMatrix = CGAffineTransform(translationX: 0, y: -c.state.leading).concatenating(c.textLineMatrix)
            c.textMatrix = c.textLineMatrix
            if let bytes = popBytes(scanner) {
                c.showTextElements([.bytes(bytes)])
            }
        }
        CGPDFOperatorTableSetCallback(table, "\"") { scanner, info in
            let bytes = popBytes(scanner)
            let ac = popNum(scanner)
            let aw = popNum(scanner)
            let c = ctx(info)
            c.state.wordSpacing = aw
            c.state.charSpacing = ac
            c.textLineMatrix = CGAffineTransform(translationX: 0, y: -c.state.leading).concatenating(c.textLineMatrix)
            c.textMatrix = c.textLineMatrix
            if let bytes {
                c.showTextElements([.bytes(bytes)])
            }
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            var arr: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner, &arr), let arr else { return }
            let count = CGPDFArrayGetCount(arr)
            var elements: [PdfTextShowElement] = []
            elements.reserveCapacity(count)
            for i in 0..<count {
                var num: CGPDFReal = 0
                if CGPDFArrayGetNumber(arr, i, &num) {
                    elements.append(.adjustment(CGFloat(num)))
                    continue
                }
                var pdfStr: CGPDFStringRef?
                if CGPDFArrayGetString(arr, i, &pdfStr), let pdfStr {
                    let len = CGPDFStringGetLength(pdfStr)
                    if len > 0, let ptr = CGPDFStringGetBytePtr(pdfStr) {
                        elements.append(.bytes(Array(UnsafeBufferPointer(start: ptr, count: len))))
                    }
                }
            }
            ctx(info).showTextElements(elements)
        }

        return table
    }
}

// MARK: - LiveLayerToHtmlFragmentExporter

public struct ExportedScreenFragmentResult {
    public let fragmentHtml: String
    public let elementBoxes: ProtoRenderedScreenElementBoxes
    public let referencePngData: Data?
    public let referenceImage: UIImage?
    public let missingExpectedTexts: [String]
    public let contentHash: String
    public let vectorTextCount: Int
    public let vectorPathCount: Int
    public let gpuFallbackSliceCount: Int
    public let exportDurationMs: Int

    public init(
        fragmentHtml: String,
        elementBoxes: ProtoRenderedScreenElementBoxes,
        referencePngData: Data?,
        referenceImage: UIImage? = nil,
        missingExpectedTexts: [String],
        contentHash: String,
        vectorTextCount: Int,
        vectorPathCount: Int,
        gpuFallbackSliceCount: Int,
        exportDurationMs: Int
    ) {
        self.fragmentHtml = fragmentHtml
        self.elementBoxes = elementBoxes
        self.referencePngData = referencePngData
        self.referenceImage = referenceImage
        self.missingExpectedTexts = missingExpectedTexts
        self.contentHash = contentHash
        self.vectorTextCount = vectorTextCount
        self.vectorPathCount = vectorPathCount
        self.gpuFallbackSliceCount = gpuFallbackSliceCount
        self.exportDurationMs = exportDurationMs
    }
}

@MainActor
public final class LiveLayerToHtmlFragmentExporter {
    /// When set, deduplicates raster photos and slices by SHA-256 into `assets/<sha16>.<ext>` instead of repeating large base64 data URLs.
    public var assetOutputDirectoryUrl: URL?

    public init(assetOutputDirectoryUrl: URL? = nil) {
        self.assetOutputDirectoryUrl = assetOutputDirectoryUrl
    }

    private func persistOrInlineRasterAsset(data: Data, mime: String, ext: String) -> String {
        guard let assetsDir = assetOutputDirectoryUrl else {
            return "data:\(mime);base64,\(data.base64EncodedString())"
        }
        let digest = SHA256.hash(data: data)
        let sha16 = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let filename = "\(sha16).\(ext)"
        let fileUrl = assetsDir.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: fileUrl.path) {
            try? FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            try? data.write(to: fileUrl, options: .atomic)
        }
        return "assets/\(filename)"
    }

    /// Exports the live window's UIView/accessibility metadata and CALayer tree into a decoupled
    /// HTML/SVG fragment, ground-truth reference PNG, and matching `RenderedScreenElementBoxes` model,
    /// using lossless CoreText UTF-8 text capture and a hard Character Parity Gate.
    /// When `job.nativeOnly == true`, skips HTML/SVG synthesis and DOM parity checks completely,
    /// emitting a crisp 2x native composited PNG and foreground-only `elementBoxes`.
    public func export(
        window: UIWindow,
        job: ScreenRenderJob,
        expectedSourceTexts: [String] = []
    ) -> ExportedScreenFragmentResult {
        if job.nativeOnly {
            return exportNativeOnly(window: window, job: job)
        }

        let startTime = Date()
        let pixelScale = CGFloat(job.deviceProfile.pixelScale)

        // Ensure all layers render at the exact target iPhone pixel scale.
        prepareLayerScales(window.layer, scale: pixelScale)

        let activeTarget = ViewAndAccessibilityMetadataHarvester.resolveActivePresentationTarget(for: window)
        let activeForegroundRootLayer = activeTarget.foregroundRootView.layer

        // 1. Harvest UIView + SwiftUI accessibility tree metadata & exact window-space boxes
        //    strictly from the active foreground presentation root (never mixing dimmed background behind modals).
        let harvestedMetadata = ViewAndAccessibilityMetadataHarvester.harvest(
            from: activeTarget.foregroundRootView,
            in: activeTarget.activeWindow,
            primaryWindow: window
        )

        // Build deterministic short prefix so SVG <defs> IDs never collide across fragments mounted in one DOM.
        let prefixHash = SHA256.hash(data: Data(job.artifactStem.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
        let idPrefix = "sb_\(prefixHash)"

        var uniqueIdCounter = 0
        let nextUniqueId: () -> Int = {
            uniqueIdCounter += 1
            return uniqueIdCounter
        }

        // Shared CoreImage context for isolated IOSurface -> CGImage photo extraction (never bakes overlays).
        let sharedCiContext = CIContext(options: [.useSoftwareRenderer: false])

        // Lazy full-window snapshot used only if an un-vectorizable GPU leaf (CABackdropLayer/Metal/MapKit) is hit.
        var cachedWindowSnapshot: CGImage?
        func obtainWindowSnapshot() -> CGImage? {
            if let cachedWindowSnapshot { return cachedWindowSnapshot }
            cachedWindowSnapshot = compositeNativeWindowsImage(primaryWindow: window, scale: pixelScale)?.cgImage
            return cachedWindowSnapshot
        }

        // Track metadata bindings so every harvested stebeNodeMetadata attaches cleanly without duplicates.
        var consumedHarvestedIndices = Set<Int>()
        var emittedElementBoxes: [ProtoRenderedElementBox] = []
        var autoNodeCounter = 0
        var vectorTextCount = 0
        var vectorPathCount = 0
        var gpuFallbackSliceCount = 0

        // Pre-index direct UIView layer matches for O(1) lookup.
        var directLayerMetadataMap: [ObjectIdentifier: Int] = [:]
        for (idx, item) in harvestedMetadata.enumerated() {
            if let layerId = item.layerIdentifier, directLayerMetadataMap[layerId] == nil || item.metadata != nil {
                directLayerMetadataMap[layerId] = idx
            }
        }

        func matchMetadataForLayer(
            _ layer: CALayer,
            windowFramePt: CGRect,
            hasText: Bool,
            extractedText: String
        ) -> (index: Int, item: HarvestedViewMetadata)? {
            let layerObjId = ObjectIdentifier(layer)
            if let directIdx = directLayerMetadataMap[layerObjId], !consumedHarvestedIndices.contains(directIdx) {
                let item = harvestedMetadata[directIdx]
                if item.metadata != nil || item.uiLabelText != nil {
                    return (directIdx, item)
                }
            }

            // Spatial IoU + containment + text correlation against SwiftUI accessibility metadata nodes.
            var bestIdx: Int?
            var bestScore: Double = 0
            let layerArea = max(1.0, Double(windowFramePt.width * windowFramePt.height))
            let trimmedExtracted = extractedText.trimmingCharacters(in: .whitespacesAndNewlines)

            for (idx, item) in harvestedMetadata.enumerated() {
                guard item.metadata != nil else { continue }
                let isConsumed = consumedHarvestedIndices.contains(idx)
                // Allow a button's metadata (with copyKey) to also tag its inner text CGDrawingLayer.
                let isReusableButtonCopyMeta = hasText && !(item.metadata?.copyKey.isEmpty ?? true) && item.isInteractive
                if isConsumed && !isReusableButtonCopyMeta { continue }

                let targetRect = item.frameInWindowPt
                let intersection = windowFramePt.intersection(targetRect)
                guard !intersection.isNull, intersection.width > 0.5, intersection.height > 0.5 else { continue }

                let interArea = Double(intersection.width * intersection.height)
                let targetArea = max(1.0, Double(targetRect.width * targetRect.height))
                let unionArea = layerArea + targetArea - interArea
                let iou = interArea / max(1.0, unionArea)
                let containment = interArea / layerArea
                var score = iou

                // Boost tight match for text nodes carrying copyKey or scenario_data landing on text-bearing layers.
                if hasText, let meta = item.metadata {
                    let accLabel = item.accessibilityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let textMatches = !trimmedExtracted.isEmpty && !accLabel.isEmpty && (
                        accLabel == trimmedExtracted ||
                        accLabel.contains(trimmedExtracted) ||
                        trimmedExtracted.contains(accLabel)
                    )
                    if textMatches && containment >= 0.70 {
                        score = max(score, 0.85 + iou * 0.15)
                    } else if containment >= 0.85 && (!meta.copyKey.isEmpty || meta.textSourceKind == "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA") {
                        score = max(score, 0.55 + iou * 0.25)
                    }
                    if !meta.copyKey.isEmpty {
                        score += 0.20
                    }
                }
                if score > bestScore && score >= 0.45 {
                    bestScore = score
                    bestIdx = idx
                }
            }
            if let bestIdx {
                return (bestIdx, harvestedMetadata[bestIdx])
            }
            return nil
        }

        var gpuFallbackRects: [CGRect] = []

        // Pre-index all direct visual content layers (images, text drawing layers, shapes, gradients) so
        // standalone RenderBox `SwiftUI.Canvas` leaf layers (such as custom audio waveform bars) can be
        // distinguished cleanly from empty layout spacers without ever double-cropping sibling content!
        var directVisualLayerRects: [CGRect] = []
        func collectDirectVisualLayerRects(_ l: CALayer) {
            guard !l.isHidden, l.opacity > 0.001, l.bounds.width > 0.5, l.bounds.height > 0.5 else { return }
            let rectPt = l.convert(l.bounds, to: window.layer)
            if rectPt.maxX < -1000 || rectPt.maxY < -1000 { return }
            let overDraw = class_getMethodImplementation(type(of: l), #selector(CALayer.draw(in:)))
                != class_getMethodImplementation(CALayer.self, #selector(CALayer.draw(in:)))
            if l.contents != nil || overDraw || (l.delegate is UILabel) || (l is CAShapeLayer) || (l is CAGradientLayer) {
                directVisualLayerRects.append(rectPt)
            }
            for sub in l.sublayers ?? [] {
                collectDirectVisualLayerRects(sub)
            }
        }
        collectDirectVisualLayerRects(window.layer)

        func windowRectHasForegroundContrast(_ rectPt: CGRect) -> Bool {
            let innerPt = rectPt.insetBy(
                dx: min(10.0, rectPt.width * 0.08),
                dy: min(10.0, rectPt.height * 0.12)
            )
            guard innerPt.width >= 8, innerPt.height >= 8, let fullCg = obtainWindowSnapshot() else { return false }
            let cropPx = CGRect(
                x: max(0, floor(innerPt.origin.x * pixelScale)),
                y: max(0, floor(innerPt.origin.y * pixelScale)),
                width: min(CGFloat(fullCg.width), ceil(innerPt.size.width * pixelScale)),
                height: min(CGFloat(fullCg.height), ceil(innerPt.size.height * pixelScale))
            ).intersection(CGRect(x: 0, y: 0, width: fullCg.width, height: fullCg.height))
            guard cropPx.width >= 8, cropPx.height >= 8, let cropped = fullCg.cropping(to: cropPx) else { return false }

            let sw = 48
            let sh = 24
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: sw * sh * 4)
            defer { buf.deallocate() }
            buf.initialize(repeating: 0, count: sw * sh * 4)
            guard let ctx = CGContext(
                data: buf,
                width: sw,
                height: sh,
                bitsPerComponent: 8,
                bytesPerRow: sw * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            var minR: UInt8 = 255, maxR: UInt8 = 0
            var minG: UInt8 = 255, maxG: UInt8 = 0
            var minB: UInt8 = 255, maxB: UInt8 = 0
            for i in stride(from: 0, to: sw * sh * 4, by: 4) {
                let r = buf[i], g = buf[i + 1], b = buf[i + 2]
                if r < minR { minR = r }; if r > maxR { maxR = r }
                if g < minG { minG = g }; if g > maxG { maxG = g }
                if b < minB { minB = b }; if b > maxB { maxB = b }
            }
            let maxSpan = max(Int(maxR) - Int(minR), max(Int(maxG) - Int(minG), Int(maxB) - Int(minB)))
            return maxSpan >= 28
        }

        /// Translates simple CoreAnimation filters (`colorSaturate`, `gaussianBlur`) into CSS `filter:`
        /// so views like `.saturation(cooked ? 0 : 1)` stay clean vector + JPEG photo layers instead of
        /// triggering a composited window screenshot that bakes overlay text into the background photo.
        func inspectLayerFilters(_ layer: CALayer) -> (cssFilter: String, requiresGpuFallback: Bool) {
            let className = String(describing: type(of: layer))
            if (layer.backgroundFilters?.count ?? 0) > 0 {
                return ("", true)
            }
            let gpuKeywords = ["Backdrop", "CAMetalLayer", "CAEAGLLayer", "SCNLayer", "VKMap", "MKMap", "LiquidGlass", "GlassLayer"]
            for keyword in gpuKeywords {
                if className.contains(keyword) {
                    return ("", true)
                }
            }
            guard let filters = layer.filters, !filters.isEmpty else {
                return ("", false)
            }
            var cssParts: [String] = []
            for rawFilter in filters {
                guard let obj = rawFilter as? NSObject else { return ("", true) }
                let filterName = ((obj.value(forKey: "type") as? String) ?? (obj.value(forKey: "name") as? String) ?? "")
                if filterName == "colorSaturate" || filterName == "saturate" {
                    let amount = (obj.value(forKey: "inputAmount") as? NSNumber)?.doubleValue ?? 1.0
                    if abs(amount - 1.0) >= 0.01 {
                        cssParts.append("saturate(\(ProtoNumberFormatter.compact(CGFloat(amount), maxFractionDigits: 3)))")
                    }
                } else if filterName == "gaussianBlur" {
                    let radius = (obj.value(forKey: "inputRadius") as? NSNumber)?.doubleValue ?? 0.0
                    if radius > 0.01 {
                        cssParts.append("blur(\(ProtoNumberFormatter.compact(CGFloat(radius) * pixelScale, maxFractionDigits: 2))px)")
                    }
                } else {
                    if ProcessInfo.processInfo.environment["STEBE_DEBUG_FILTERS"] == "1" {
                        fputs("GPU_FILTER layer=\(className) filterType=\(filterName) desc=\(obj)\n", stderr)
                    }
                    return ("", true)
                }
            }
            return (cssParts.joined(separator: " "), false)
        }

        func cgImageIsVisuallyOpaque(_ cgImage: CGImage) -> Bool {
            let info = cgImage.alphaInfo
            if info == .none || info == .noneSkipFirst || info == .noneSkipLast {
                return true
            }
            // Sample 5 interior points using a stable heap buffer (never a reassigned Swift Array!)
            // so opaque food photos encode cleanly as ~25KB JPEGs while transparent shadows/icons stay PNG.
            let w = cgImage.width
            let h = cgImage.height
            guard w >= 8, h >= 8 else { return false }
            let pts: [(Int, Int)] = [
                (w / 6, h / 6),
                (5 * w / 6, h / 6),
                (w / 6, 5 * h / 6),
                (5 * w / 6, 5 * h / 6),
                (w / 2, h / 2),
            ]
            let pixelBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
            defer { pixelBuf.deallocate() }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: pixelBuf,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            for (px, py) in pts {
                guard let onePx = cgImage.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return false }
                pixelBuf[0] = 0; pixelBuf[1] = 0; pixelBuf[2] = 0; pixelBuf[3] = 0
                ctx.draw(onePx, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                if pixelBuf[3] < 248 { return false }
            }
            return true
        }

        func sliceWindowSnapshotDataUrl(forWindowRectPt rectPt: CGRect, allowJpeg: Bool, maxOutputScale: CGFloat? = nil) -> String? {
            guard let fullCg = obtainWindowSnapshot() else { return nil }
            let cropPx = CGRect(
                x: max(0, floor(rectPt.origin.x * pixelScale)),
                y: max(0, floor(rectPt.origin.y * pixelScale)),
                width: min(CGFloat(fullCg.width), ceil(rectPt.size.width * pixelScale)),
                height: min(CGFloat(fullCg.height), ceil(rectPt.size.height * pixelScale))
            ).intersection(CGRect(x: 0, y: 0, width: fullCg.width, height: fullCg.height))

            guard cropPx.width >= 1, cropPx.height >= 1,
                  let cropped = fullCg.cropping(to: cropPx)
            else {
                return nil
            }
            var uiImg = UIImage(cgImage: cropped, scale: pixelScale, orientation: .up)
            if let maxScale = maxOutputScale, maxScale < pixelScale, rectPt.width >= 2, rectPt.height >= 2 {
                let fmt = UIGraphicsImageRendererFormat()
                fmt.scale = maxScale
                fmt.opaque = false
                uiImg = UIGraphicsImageRenderer(size: rectPt.size, format: fmt).image { _ in
                    uiImg.draw(in: CGRect(origin: .zero, size: rectPt.size))
                }
            }
            if (allowJpeg || cgImageIsVisuallyOpaque(cropped)) && cropPx.width * cropPx.height >= 40_000,
               let jpegData = uiImg.jpegData(compressionQuality: 0.85)
            {
                return persistOrInlineRasterAsset(data: jpegData, mime: "image/jpeg", ext: "jpg")
            }
            guard let pngData = uiImg.pngData() else { return nil }
            return persistOrInlineRasterAsset(data: pngData, mime: "image/png", ext: "png")
        }

        func cgImageHasVisiblePixels(_ cgImage: CGImage) -> Bool {
            let w = min(64, max(1, cgImage.width))
            let h = min(64, max(1, cgImage.height))
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
            defer { buf.deallocate() }
            buf.initialize(repeating: 0, count: w * h * 4)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: buf,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in stride(from: 3, to: w * h * 4, by: 4) {
                if buf[i] > 2 { return true }
            }
            return false
        }

        /// Renders ONLY an isolated `CALayer` (never baking overlay siblings from the full window)
        /// for `CGDrawingLayer` nodes that contain an embedded SwiftUI raster photo or unsupported shading/gradient.
        func renderIsolatedLayerDataUrl(_ layer: CALayer, outputScale: CGFloat? = nil, requireVisiblePixels: Bool = false) -> String? {
            guard layer.bounds.width >= 0.5, layer.bounds.height >= 0.5 else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = outputScale ?? min(pixelScale, 2.0)
            format.opaque = false
            let img = UIGraphicsImageRenderer(size: layer.bounds.size, format: format).image { ctx in
                ctx.cgContext.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
                layer.draw(in: ctx.cgContext)
            }
            if requireVisiblePixels, let cg = img.cgImage, !cgImageHasVisiblePixels(cg) {
                return nil
            }
            let pxArea = (layer.bounds.width * format.scale) * (layer.bounds.height * format.scale)
            if pxArea >= 40_000, let cg = img.cgImage, cgImageIsVisuallyOpaque(cg),
               let jpegData = img.jpegData(compressionQuality: 0.85)
            {
                return persistOrInlineRasterAsset(data: jpegData, mime: "image/jpeg", ext: "jpg")
            }
            guard let pngData = img.pngData() else { return nil }
            return persistOrInlineRasterAsset(data: pngData, mime: "image/png", ext: "png")
        }

        func extractCornerShape(for layer: CALayer, insetPt: CGFloat = 0) -> (svgPathPx: String, cornerRadiusPt: CGFloat)? {
            var radii = [CGFloat](repeating: 0, count: 8)
            if layer.responds(to: NSSelectorFromString("cornerRadii")),
               let value = layer.value(forKey: "cornerRadii") as? NSValue
            {
                var size = 0
                NSGetSizeAndAlignment(value.objCType, &size, nil)
                if size == MemoryLayout<CGFloat>.size * 8 {
                    value.getValue(&radii, size: size)
                }
            }

            let maxPerCorner = radii.max() ?? 0
            let effectiveRadius = layer.cornerRadius > 0 ? layer.cornerRadius : maxPerCorner
            guard effectiveRadius > 0.01 else { return nil }

            let insetBounds = CGRect(origin: .zero, size: layer.bounds.size).insetBy(dx: insetPt, dy: insetPt)
            guard insetBounds.width > 0.1, insetBounds.height > 0.1 else { return nil }
            let clampedRadius = min(max(0, effectiveRadius - insetPt), min(insetBounds.width, insetBounds.height) / 2.0)
            let roundTop = layer.cornerRadius > 0 || radii[4] > 0 || radii[6] > 0
            let roundBottom = layer.cornerRadius > 0 || radii[0] > 0 || radii[2] > 0
            let box = CGRect(
                x: insetBounds.minX,
                y: insetBounds.minY + (roundTop ? 0 : -3 * clampedRadius),
                width: insetBounds.width,
                height: insetBounds.height + (roundTop ? 0 : 3 * clampedRadius) + (roundBottom ? 0 : 3 * clampedRadius)
            )

            let bezier: UIBezierPath
            if layer.cornerCurve == .continuous {
                bezier = UIBezierPath(roundedRect: box, cornerRadius: clampedRadius)
            } else {
                bezier = UIBezierPath(
                    roundedRect: box,
                    byRoundingCorners: .allCorners,
                    cornerRadii: CGSize(width: clampedRadius, height: clampedRadius)
                )
            }

            var pathData = ""
            bezier.cgPath.applyWithBlock { elementPointer in
                let element = elementPointer.pointee
                let points = element.points
                switch element.type {
                case .moveToPoint:
                    pathData += "M\(ProtoNumberFormatter.compact(points[0].x * pixelScale)) \(ProtoNumberFormatter.compact(points[0].y * pixelScale))"
                case .addLineToPoint:
                    pathData += "L\(ProtoNumberFormatter.compact(points[0].x * pixelScale)) \(ProtoNumberFormatter.compact(points[0].y * pixelScale))"
                case .addQuadCurveToPoint:
                    pathData += "Q\(ProtoNumberFormatter.compact(points[0].x * pixelScale)) \(ProtoNumberFormatter.compact(points[0].y * pixelScale)) \(ProtoNumberFormatter.compact(points[1].x * pixelScale)) \(ProtoNumberFormatter.compact(points[1].y * pixelScale))"
                case .addCurveToPoint:
                    pathData += "C\(ProtoNumberFormatter.compact(points[0].x * pixelScale)) \(ProtoNumberFormatter.compact(points[0].y * pixelScale)) \(ProtoNumberFormatter.compact(points[1].x * pixelScale)) \(ProtoNumberFormatter.compact(points[1].y * pixelScale)) \(ProtoNumberFormatter.compact(points[2].x * pixelScale)) \(ProtoNumberFormatter.compact(points[2].y * pixelScale))"
                case .closeSubpath:
                    pathData += "Z"
                @unknown default:
                    break
                }
            }
            return (pathData, clampedRadius)
        }

        func cssTransform3D(for layer: CALayer) -> String? {
            let t = layer.transform
            guard !CATransform3DIsIdentity(t) else { return nil }
            let vals: [CGFloat] = [
                t.m11, t.m12, t.m13, t.m14,
                t.m21, t.m22, t.m23, t.m24,
                t.m31, t.m32, t.m33, t.m34,
                t.m41 * pixelScale, t.m42 * pixelScale, t.m43 * pixelScale, t.m44,
            ]
            let matrixCss = vals.map { ProtoNumberFormatter.compact($0, maxFractionDigits: 5) }.joined(separator: ",")
            let anchorX = ProtoNumberFormatter.compact(layer.anchorPoint.x * 100, maxFractionDigits: 2)
            let anchorY = ProtoNumberFormatter.compact(layer.anchorPoint.y * 100, maxFractionDigits: 2)
            return "transform:matrix3d(\(matrixCss));transform-origin:\(anchorX)% \(anchorY)%;"
        }

        func emitImageContentsHtml(for layer: CALayer, cgImage: CGImage) -> String {
            let uiImage = UIImage(cgImage: cgImage)
            let isOpaque = cgImageIsVisuallyOpaque(cgImage)
            let dataUrl: String
            if isOpaque && cgImage.width >= 128 && cgImage.height >= 128,
               let jpegData = uiImage.jpegData(compressionQuality: 0.85)
            {
                dataUrl = persistOrInlineRasterAsset(data: jpegData, mime: "image/jpeg", ext: "jpg")
            } else if let pngData = uiImage.pngData() {
                dataUrl = persistOrInlineRasterAsset(data: pngData, mime: "image/png", ext: "png")
            } else {
                return ""
            }
            let imageW = CGFloat(cgImage.width)
            let imageH = CGFloat(cgImage.height)
            let c = layer.contentsCenter
            let contentScale = layer.contentsScale > 0 ? layer.contentsScale : 1.0

            // 9-slice contentsCenter handling (respecting contentsMultiplyColor alpha for UIKit sheet drop shadows!)
            if abs(c.origin.x) > 0.001 || abs(c.origin.y) > 0.001 || abs(c.size.width - 1.0) > 0.001 || abs(c.size.height - 1.0) > 0.001 {
                let sliceTop = c.origin.y * imageH
                let sliceLeft = c.origin.x * imageW
                let sliceRight = (1.0 - c.origin.x - c.size.width) * imageW
                let sliceBottom = (1.0 - c.origin.y - c.size.height) * imageH
                let bwTop = ProtoNumberFormatter.compact(sliceTop / contentScale * pixelScale)
                let bwRight = ProtoNumberFormatter.compact(sliceRight / contentScale * pixelScale)
                let bwBottom = ProtoNumberFormatter.compact(sliceBottom / contentScale * pixelScale)
                let bwLeft = ProtoNumberFormatter.compact(sliceLeft / contentScale * pixelScale)
                var opacityCss = ""
                if layer.responds(to: NSSelectorFromString("contentsMultiplyColor")),
                   let rawMultiply = layer.value(forKey: "contentsMultiplyColor")
                {
                    let cgColor = rawMultiply as! CGColor
                    if let comps = ProtoNumberFormatter.srgbComponents(of: cgColor), comps.a < 0.999 {
                        opacityCss = "opacity:\(ProtoNumberFormatter.compact(comps.a, maxFractionDigits: 4));"
                    }
                }
                return "<div style=\"position:absolute;inset:0;box-sizing:border-box;\(opacityCss)border-style:solid;border-width:\(bwTop)px \(bwRight)px \(bwBottom)px \(bwLeft)px;border-image:url(\(dataUrl)) \(Int(sliceTop.rounded())) \(Int(sliceRight.rounded())) \(Int(sliceBottom.rounded())) \(Int(sliceLeft.rounded())) fill stretch\"></div>"
            }

            // contentsMultiplyColor tint mask handling
            if layer.responds(to: NSSelectorFromString("contentsMultiplyColor")),
               let rawMultiply = layer.value(forKey: "contentsMultiplyColor")
            {
                let cgColor = rawMultiply as! CGColor
                if let comps = ProtoNumberFormatter.srgbComponents(of: cgColor),
                   !(comps.r > 0.999 && comps.g > 0.999 && comps.b > 0.999 && comps.a > 0.999)
                {
                    let rgba = ProtoNumberFormatter.rgbaCss(comps.r, comps.g, comps.b, comps.a)
                    return "<div style=\"position:absolute;inset:0;background:\(rgba);mask:url(\(dataUrl)) 0 0/100% 100%;-webkit-mask:url(\(dataUrl)) 0 0/100% 100%\"></div>"
                }
            }

            let objectFit: String
            switch layer.contentsGravity {
            case .resizeAspect: objectFit = "contain"
            case .resizeAspectFill: objectFit = "cover"
            default: objectFit = "fill"
            }
            return "<img src=\"\(dataUrl)\" style=\"position:absolute;left:0;top:0;width:100%;height:100%;object-fit:\(objectFit)\"/>"
        }

        func classifyHorizontalAlignment(framePt: CGRect) -> String {
            let screenW = CGFloat(job.deviceProfile.logicalWidthPt)
            if framePt.width >= screenW * 0.92 && framePt.minX <= 8.0 {
                return "full_bleed"
            }
            let centerOffset = abs(framePt.midX - screenW / 2.0)
            if centerOffset <= 4.0 && framePt.minX > 24.0 {
                return "center"
            }
            let trailingGap = screenW - framePt.maxX
            if trailingGap < framePt.minX - 12.0 && framePt.minX > screenW * 0.35 {
                return "trailing"
            }
            return "leading"
        }

        func measureIntrinsicSingleLineWidthPt(text: String, fontSizePt: Double, fontWeight: Double) -> Double {
            guard !text.isEmpty, fontSizePt > 0 else { return 0 }
            let weight: UIFont.Weight
            switch fontWeight {
            case ..<150: weight = .ultraLight
            case ..<250: weight = .thin
            case ..<350: weight = .light
            case ..<450: weight = .regular
            case ..<550: weight = .medium
            case ..<650: weight = .semibold
            case ..<750: weight = .bold
            case ..<850: weight = .heavy
            default: weight = .black
            }
            let font = UIFont.systemFont(ofSize: CGFloat(fontSizePt), weight: weight)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            return Double(ceil(width))
        }

        func walkLayer(_ layer: CALayer, isRoot: Bool, parentNodeId: String) -> String {
            // Core Animation: when layer.transform is non-identity (e.g. .rotationEffect(.degrees(-90))),
            // layer.frame is already post-transform, whereas CSS left/top + transform expects the pre-transform origin.
            let hasTransform = !CATransform3DIsIdentity(layer.transform)
            let originXPt = hasTransform
                ? (layer.position.x - layer.bounds.width * layer.anchorPoint.x)
                : layer.frame.minX
            let originYPt = hasTransform
                ? (layer.position.y - layer.bounds.height * layer.anchorPoint.y)
                : layer.frame.minY
            let xPx = originXPt * pixelScale
            let yPx = originYPt * pixelScale
            let wPx = layer.bounds.width * pixelScale
            let hPx = layer.bounds.height * pixelScale
            let windowFramePt = layer.convert(layer.bounds, to: window.layer)
            let layerClassName = String(describing: type(of: layer))
            let delegateClassName = layer.delegate.map { String(describing: type(of: $0)) } ?? ""

            // Skip off-screen compile-time menu probe containers (`x < -2000` / `y < -2000`) and
            // invisible iOS 27 scroll-edge pocket / tab-bar sibling SDF backdrop layers.
            if !isRoot && (
                windowFramePt.maxX < -1000
                || windowFramePt.maxY < -1000
                || layerClassName.contains("ScrollPocket")
                || layerClassName.contains("EdgeEffect")
                || delegateClassName.contains("ScrollPocket")
                || delegateClassName.contains("EdgeEffect")
                || delegateClassName == "UISDFBackdropView"
                || delegateClassName == "UISDFView"
                || (delegateClassName == "BackdropView" && windowFramePt.width >= window.bounds.width * 0.9 && (windowFramePt.minY >= window.bounds.height - 160 || windowFramePt.minY <= 180))
            ) {
                return ""
            }

            // If an ancestor or earlier sibling on this same presentation layer already emitted a composited
            // `gpuFallbackRect` covering >=80% of this `UILabel` (specifically `UISegmentedControl`'s selected
            // Liquid Glass pill `CABackdropLayer`), suppress duplicate `<svg><text>` while preserving metadata!
            let alreadyCompositedInGpuSlice: Bool = !isRoot
                && (layer.delegate is UILabel)
                && gpuFallbackRects.contains { rect in
                    let inter = rect.intersection(windowFramePt)
                    guard !inter.isNull, !inter.isEmpty else { return false }
                    let area = max(1.0, windowFramePt.width * windowFramePt.height)
                    return (inter.width * inter.height) / area >= 0.80
                }

            var style = "position:absolute;box-sizing:border-box;left:\(ProtoNumberFormatter.compact(xPx))px;top:\(ProtoNumberFormatter.compact(yPx))px;width:\(ProtoNumberFormatter.compact(wPx))px;height:\(ProtoNumberFormatter.compact(hPx))px;"
            if layer.opacity < 0.999 {
                style += "opacity:\(ProtoNumberFormatter.compact(CGFloat(layer.opacity), maxFractionDigits: 4));"
            }
            if let transformCss = cssTransform3D(for: layer) {
                style += transformCss
            }

            var innerHtml = ""
            let cornerShape = extractCornerShape(for: layer)
            let bgColor = ProtoNumberFormatter.srgbComponents(of: layer.backgroundColor)
            var hasVisibleBg = (bgColor?.a ?? 0) > 0.001

            // Background + continuous squircle clipping
            if let cornerShape {
                if layer.masksToBounds && !isRoot {
                    style += "clip-path:path('\(cornerShape.svgPathPx)');"
                }
                if let bgColor, hasVisibleBg {
                    let fillCss = ProtoNumberFormatter.rgbaCss(bgColor.r, bgColor.g, bgColor.b, bgColor.a)
                    vectorPathCount += 1
                    innerHtml += "<svg width=\"\(ProtoNumberFormatter.compact(wPx))\" height=\"\(ProtoNumberFormatter.compact(hPx))\" style=\"position:absolute;left:0;top:0;overflow:hidden\"><path d=\"\(cornerShape.svgPathPx)\" fill=\"\(fillCss)\"/></svg>"
                }
            } else {
                if layer.masksToBounds && !isRoot {
                    style += "overflow:hidden;"
                }
                if let bgColor, hasVisibleBg {
                    style += "background:\(ProtoNumberFormatter.rgbaCss(bgColor.r, bgColor.g, bgColor.b, bgColor.a));"
                }
            }

            // Borders (CALayer borders draw inward from bounds; inset path by borderWidth / 2)
            if layer.borderWidth > 0.01, let borderComps = ProtoNumberFormatter.srgbComponents(of: layer.borderColor), borderComps.a > 0.001 {
                let borderCss = ProtoNumberFormatter.rgbaCss(borderComps.r, borderComps.g, borderComps.b, borderComps.a)
                let bwPx = layer.borderWidth * pixelScale
                if let insetCornerShape = extractCornerShape(for: layer, insetPt: layer.borderWidth / 2.0) {
                    vectorPathCount += 1
                    innerHtml += "<svg width=\"\(ProtoNumberFormatter.compact(wPx))\" height=\"\(ProtoNumberFormatter.compact(hPx))\" style=\"position:absolute;left:0;top:0;overflow:visible;pointer-events:none\"><path d=\"\(insetCornerShape.svgPathPx)\" fill=\"none\" stroke=\"\(borderCss)\" stroke-width=\"\(ProtoNumberFormatter.compact(bwPx))\"/></svg>"
                } else {
                    style += "border:\(ProtoNumberFormatter.compact(bwPx))px solid \(borderCss);"
                }
            }

            // Shadows
            if layer.shadowOpacity > 0.001, let shadowComps = ProtoNumberFormatter.srgbComponents(of: layer.shadowColor) {
                let effectiveAlpha = shadowComps.a * CGFloat(layer.shadowOpacity)
                if effectiveAlpha > 0.001 {
                    let shadowCss = ProtoNumberFormatter.rgbaCss(shadowComps.r, shadowComps.g, shadowComps.b, effectiveAlpha)
                    let sx = ProtoNumberFormatter.compact(layer.shadowOffset.width * pixelScale)
                    let sy = ProtoNumberFormatter.compact(layer.shadowOffset.height * pixelScale)
                    let sr = ProtoNumberFormatter.compact(layer.shadowRadius * pixelScale)
                    if cornerShape != nil && layer.masksToBounds {
                        style += "filter:drop-shadow(\(sx)px \(sy)px \(sr)px \(shadowCss));"
                    } else {
                        style += "box-shadow:\(sx)px \(sy)px \(sr)px 0 \(shadowCss);"
                    }
                }
            }

            // Content extraction: UITabBar glass platter OR GPU-private leaf OR CAGradientLayer OR CAShapeLayer OR pure Swift PDF/CoreText OR image-backed contents
            var extractedTextRuns: [ExtractedPdfTextRun] = []
            var layerCoreTextTruncated = false
            var skipChildrenForGpuLeaf = false
            let filterCheck = inspectLayerFilters(layer)
            if !filterCheck.cssFilter.isEmpty {
                style += "filter:\(filterCheck.cssFilter);"
            }

            // Style UINavigationBar `_UIBarBackground` with translucent blur ONLY when its platter subview is active
            // (so unscrolled `scrollEdgeAppearance` large-title headers are never covered by an opaque frosted veil).
            if !isRoot && delegateClassName == "_UIBarBackground" && windowFramePt.minY <= 120 && windowFramePt.width >= window.bounds.width * 0.9 {
                let barView = layer.delegate as? UIView
                let hasActivePlatter = barView?.subviews.contains(where: { !$0.isHidden && $0.alpha > 0.05 && $0.bounds.height > 10 }) ?? false
                if hasActivePlatter && windowFramePt.height <= 120 {
                    let barFill = job.appearance == .dark ? "rgba(22,24,28,0.84)" : "rgba(246,247,249,0.86)"
                    style += "background:\(barFill);backdrop-filter:blur(16px);-webkit-backdrop-filter:blur(16px);"
                    hasVisibleBg = true
                }
            }
            let isNativeTabBar = !isRoot && (layer.delegate is UITabBar)
            if alreadyCompositedInGpuSlice {
                // Visual pixels for this layer were already captured inside an enclosing/earlier `gpuFallbackRect`
                // (e.g. `UISegmentedControl`'s selected segment `CABackdropLayer`). Still extract text runs silently
                // if needed for `ProtoRenderedElementBox` / `data-copy-key`, without emitting a duplicate `<svg><text>`!
                if let label = layer.delegate as? UILabel, let t = label.text, !t.isEmpty {
                    extractedTextRuns = [
                        ExtractedPdfTextRun(
                            text: t,
                            fontSizePx: label.font.pointSize * pixelScale,
                            fontWeight: 500,
                            fontFamilyCss: "-apple-system, system-ui",
                            isItalic: false,
                            glyphOriginXsPx: [0],
                            baselineYPx: label.font.ascender * pixelScale,
                            fillHex: "#000000",
                            fillOpacity: 1.0,
                            transformMatrix: nil,
                            clipPathId: nil
                        ),
                    ]
                }
            } else if isNativeTabBar {
                // Capture floating iOS 27 Liquid Glass UITabBar as ONE crisp 1.5x transparent PNG slice
                // (avoids 25 duplicate CABackdropLayer/CASDFLayer mask artifacts and keeps fragments tiny).
                if let sliceUrl = sliceWindowSnapshotDataUrl(forWindowRectPt: windowFramePt, allowJpeg: false, maxOutputScale: 1.5) {
                    gpuFallbackSliceCount += 1
                    gpuFallbackRects.append(windowFramePt)
                    innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"native-tabbar\" style=\"position:absolute;left:0;top:0;width:100%;height:100%\"/>"
                    skipChildrenForGpuLeaf = true
                }
            } else if !isRoot && filterCheck.requiresGpuFallback {
                if ProcessInfo.processInfo.environment["STEBE_DEBUG_GRAD"] == "1" && windowFramePt.width >= 150 {
                    fputs("GPU_FALLBACK class=\(layerClassName) del=\(delegateClassName) frame=\(windowFramePt)\n", stderr)
                }
                if let sliceUrl = sliceWindowSnapshotDataUrl(forWindowRectPt: windowFramePt, allowJpeg: layer.masksToBounds, maxOutputScale: 1.5) {
                    gpuFallbackSliceCount += 1
                    gpuFallbackRects.append(windowFramePt)
                    innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"gpu-leaf\" style=\"position:absolute;left:0;top:0;width:100%;height:100%\"/>"
                    skipChildrenForGpuLeaf = true
                }
            } else if let gradLayer = layer as? CAGradientLayer, let rawColors = gradLayer.colors, !rawColors.isEmpty {
                let start = gradLayer.startPoint
                let end = gradLayer.endPoint
                let dx = (end.x - start.x) * max(1, layer.bounds.width)
                let dy = (end.y - start.y) * max(1, layer.bounds.height)
                let angleDeg = atan2(dx, -dy) * 180.0 / .pi
                let locs = gradLayer.locations?.map { $0.doubleValue }
                var stopParts: [String] = []
                for (i, raw) in rawColors.enumerated() {
                    let cgCol = raw as! CGColor
                    if let c = ProtoNumberFormatter.srgbComponents(of: cgCol) {
                        let rgba = ProtoNumberFormatter.rgbaCss(c.r, c.g, c.b, c.a)
                        if let locs, i < locs.count {
                            stopParts.append("\(rgba) \(ProtoNumberFormatter.compact(CGFloat(locs[i] * 100.0), maxFractionDigits: 2))%")
                        } else {
                            stopParts.append(rgba)
                        }
                    }
                }
                if !stopParts.isEmpty {
                    hasVisibleBg = true
                    style += "background:linear-gradient(\(ProtoNumberFormatter.compact(angleDeg, maxFractionDigits: 2))deg,\(stopParts.joined(separator: ",")));"
                }
            } else if let shapeLayer = layer as? CAShapeLayer, let cgPath = shapeLayer.path {
                var pathD = ""
                cgPath.applyWithBlock { elementPointer in
                    let element = elementPointer.pointee
                    let pts = element.points
                    switch element.type {
                    case .moveToPoint:
                        pathD += "M\(ProtoNumberFormatter.compact(pts[0].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[0].y * pixelScale))"
                    case .addLineToPoint:
                        pathD += "L\(ProtoNumberFormatter.compact(pts[0].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[0].y * pixelScale))"
                    case .addQuadCurveToPoint:
                        pathD += "Q\(ProtoNumberFormatter.compact(pts[0].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[0].y * pixelScale)) \(ProtoNumberFormatter.compact(pts[1].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[1].y * pixelScale))"
                    case .addCurveToPoint:
                        pathD += "C\(ProtoNumberFormatter.compact(pts[0].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[0].y * pixelScale)) \(ProtoNumberFormatter.compact(pts[1].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[1].y * pixelScale)) \(ProtoNumberFormatter.compact(pts[2].x * pixelScale)) \(ProtoNumberFormatter.compact(pts[2].y * pixelScale))"
                    case .closeSubpath:
                        pathD += "Z"
                    @unknown default:
                        break
                    }
                }
                if !pathD.isEmpty {
                    let fillComps = ProtoNumberFormatter.srgbComponents(of: shapeLayer.fillColor)
                    let strokeComps = ProtoNumberFormatter.srgbComponents(of: shapeLayer.strokeColor)
                    let fillCss = (fillComps != nil && fillComps!.a > 0.001)
                        ? ProtoNumberFormatter.rgbaCss(fillComps!.r, fillComps!.g, fillComps!.b, fillComps!.a)
                        : "none"
                    let strokeCss = (strokeComps != nil && strokeComps!.a > 0.001 && shapeLayer.lineWidth > 0.01)
                        ? ProtoNumberFormatter.rgbaCss(strokeComps!.r, strokeComps!.g, strokeComps!.b, strokeComps!.a)
                        : "none"
                    if fillCss != "none" || strokeCss != "none" {
                        let fillRuleAttr = shapeLayer.fillRule == .evenOdd ? " fill-rule=\"evenodd\"" : ""
                        var strokeAttrs = ""
                        if strokeCss != "none" {
                            let swPx = ProtoNumberFormatter.compact(shapeLayer.lineWidth * pixelScale)
                            let cap: String
                            switch shapeLayer.lineCap {
                            case .round: cap = "round"
                            case .square: cap = "square"
                            default: cap = "butt"
                            }
                            let join: String
                            switch shapeLayer.lineJoin {
                            case .round: join = "round"
                            case .bevel: join = "bevel"
                            default: join = "miter"
                            }
                            strokeAttrs = " stroke=\"\(strokeCss)\" stroke-width=\"\(swPx)\" stroke-linecap=\"\(cap)\" stroke-linejoin=\"\(join)\""
                            if let dashes = shapeLayer.lineDashPattern, !dashes.isEmpty {
                                let dashCss = dashes.map { ProtoNumberFormatter.compact(CGFloat($0.doubleValue) * pixelScale) }.joined(separator: " ")
                                strokeAttrs += " stroke-dasharray=\"\(dashCss)\""
                            }
                        }
                        vectorPathCount += 1
                        let svgW = max(1, wPx)
                        let svgH = max(1, hPx)
                        innerHtml += "<svg width=\"\(ProtoNumberFormatter.compact(svgW))\" height=\"\(ProtoNumberFormatter.compact(svgH))\" style=\"position:absolute;left:0;top:0;overflow:visible;pointer-events:none\"><path d=\"\(pathD)\" fill=\"\(fillCss)\"\(fillRuleAttr)\(strokeAttrs)/></svg>"
                    }
                }
            } else {
                let overridesDrawInContext =
                    class_getMethodImplementation(type(of: layer), #selector(CALayer.draw(in:)))
                    != class_getMethodImplementation(CALayer.self, #selector(CALayer.draw(in:)))
                let isLabelLayer = layer.delegate is UILabel

                if (overridesDrawInContext || isLabelLayer) && layer.bounds.width > 0.1 && layer.bounds.height > 0.1 {
                    let pdfRect = CGRect(x: 0, y: 0, width: layer.bounds.width * pixelScale, height: layer.bounds.height * pixelScale)
                    CoreTextCaptureBridge.beginCapture(layerHeightPx: pdfRect.height, pixelScale: pixelScale)
                    let pdfRenderer = UIGraphicsPDFRenderer(bounds: pdfRect)
                    let drawTraits = UITraitCollection(userInterfaceStyle: job.appearance.uiInterfaceStyle)
                    let pdfData = pdfRenderer.pdfData { ctx in
                        drawTraits.performAsCurrent {
                            ctx.beginPage()
                            ctx.cgContext.scaleBy(x: pixelScale, y: pixelScale)
                            UIGraphicsPushContext(ctx.cgContext)
                            if let label = layer.delegate as? UILabel {
                                label.overrideUserInterfaceStyle = job.appearance.uiInterfaceStyle
                                label.drawText(in: label.bounds)
                            } else {
                                ctx.cgContext.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
                                layer.draw(in: ctx.cgContext)
                            }
                            UIGraphicsPopContext()
                        }
                    }
                    let rawCoreTextRuns = CoreTextCaptureBridge.endCapture()
                    let directCoreTextRuns = rawCoreTextRuns.filter { $0.hasText && !$0.text.isEmpty && !($0.truncated && $0.text == "…") }
                    let geometryOnlyCoreTextRuns = rawCoreTextRuns.filter { !$0.hasText || ($0.truncated && $0.text == "…") }

                    let pdfResultPre = QuartzPdfVectorAndTextExtractor.extractSvg(
                        fromPdfData: pdfData,
                        boundsPt: layer.bounds.size,
                        pixelScale: pixelScale,
                        isSwiftUiDrawingLayer: layerClassName == "CGDrawingLayer",
                        idPrefix: idPrefix,
                        nextUniqueId: nextUniqueId,
                        suppressPdfTextOutput: true
                    )

                    // Look up harvested SwiftUI accessibility text or UILabel text by tight spatial IoU ONLY
                    // (never splitting accessibility strings on commas, which would corrupt titles containing commas).
                    let harvestedLosslessUtf8: String = {
                        if let label = layer.delegate as? UILabel, let t = label.text, !t.isEmpty { return t }
                        var bestText = ""
                        var bestScore: Double = 0
                        let layerArea = max(1.0, Double(windowFramePt.width * windowFramePt.height))
                        for item in harvestedMetadata {
                            let candidate = (item.uiLabelText?.isEmpty == false ? item.uiLabelText! : item.accessibilityLabel)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !candidate.isEmpty else { continue }
                            if item.isInteractive && item.uiLabelText == nil &&
                                (item.frameInWindowPt.height > windowFramePt.height * 1.4 || item.frameInWindowPt.width > windowFramePt.width * 1.4)
                            {
                                continue
                            }
                            let inter = windowFramePt.intersection(item.frameInWindowPt)
                            guard !inter.isNull && !inter.isEmpty else { continue }
                            let interArea = Double(inter.width * inter.height)
                            let unionArea = layerArea + Double(item.frameInWindowPt.width * item.frameInWindowPt.height) - interArea
                            let iou = interArea / max(1.0, unionArea)
                            guard iou >= 0.58 else { continue }
                            let bonus = (item.uiLabelText != nil ? 0.15 : (item.isInteractive ? 0.0 : 0.08))
                            let score = iou + bonus
                            if score > bestScore {
                                bestScore = score
                                bestText = candidate
                            }
                        }
                        return bestText
                    }()

                    let hasPdfDecodedTextRuns = !pdfResultPre.textRuns.isEmpty
                        && pdfResultPre.textRuns.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    let useDirectCoreText = !directCoreTextRuns.isEmpty
                    let usePdfPairedWithCoreTextTraits = !useDirectCoreText && !geometryOnlyCoreTextRuns.isEmpty && hasPdfDecodedTextRuns
                    let useLosslessRewrappedText = !useDirectCoreText && !usePdfPairedWithCoreTextTraits && !geometryOnlyCoreTextRuns.isEmpty && !harvestedLosslessUtf8.isEmpty

                    let pdfResult = (useDirectCoreText || usePdfPairedWithCoreTextTraits || useLosslessRewrappedText)
                        ? pdfResultPre
                        : QuartzPdfVectorAndTextExtractor.extractSvg(
                            fromPdfData: pdfData,
                            boundsPt: layer.bounds.size,
                            pixelScale: pixelScale,
                            isSwiftUiDrawingLayer: layerClassName == "CGDrawingLayer",
                            idPrefix: idPrefix,
                            nextUniqueId: nextUniqueId,
                            suppressPdfTextOutput: false
                        )

                    let totalDrawnGlyphs = rawCoreTextRuns.reduce(0) { $0 + $1.glyphCount }
                    let totalDrawnCharsNonEllipsis = rawCoreTextRuns.reduce(0) { $0 + ($1.truncated && $1.glyphCount == 1 ? 1 : $1.charCount) }
                    let pdfHasEllipsis = pdfResult.textRuns.contains { $0.text.contains("…") }
                    let fullHarvestedHadEllipsis = harvestedLosslessUtf8.contains("…")
                    let nonSpaceHarvestedCount = harvestedLosslessUtf8.filter { !$0.isWhitespace }.count
                    let coreTextDroppedTail = !harvestedLosslessUtf8.isEmpty
                        && totalDrawnGlyphs > 0
                        && (totalDrawnGlyphs + 3) < nonSpaceHarvestedCount
                    if rawCoreTextRuns.contains(where: { $0.truncated })
                        || (pdfHasEllipsis && !fullHarvestedHadEllipsis)
                        || coreTextDroppedTail
                    {
                        layerCoreTextTruncated = true
                    }

                    if useDirectCoreText || usePdfPairedWithCoreTextTraits || useLosslessRewrappedText {
                        var ctExtractedRuns: [ExtractedPdfTextRun] = []
                        var ctSvgTextParts: [String] = []

                        let fallbackPdfColorHex = pdfResult.textRuns.first?.fillHex ?? (job.appearance == .dark ? "#ffffff" : "#000000")
                        let fallbackPdfAlpha = pdfResult.textRuns.first?.fillOpacity ?? 1.0

                        // Build unified line runs:
                        // 1. Direct CoreText captured UTF-8, OR
                        // 2. Exact per-baseline Quartz PDF `/ToUnicode` text paired with CoreText font/weight/condensed/family traits, OR
                        // 3. Lossless UTF-8 split across CoreText baselines when PDF had no `/ToUnicode` mapping.
                        var mergedCtRuns: [CapturedCoreTextRun] = []
                        if useDirectCoreText {
                            for r in directCoreTextRuns {
                                if let last = mergedCtRuns.last,
                                   abs(last.yPx - r.yPx) <= 1.0,
                                   abs(last.fontSizePx - r.fontSizePx) <= 0.4,
                                   abs(last.weight - r.weight) <= 0.5,
                                   abs(last.widthTrait - r.widthTrait) <= 0.05,
                                   last.italic == r.italic,
                                   last.hasColor == r.hasColor,
                                   last.colorHex == r.colorHex,
                                   abs(last.colorAlpha - r.colorAlpha) <= 0.01,
                                   r.xPx >= last.xPx + last.widthPx - 2.0,
                                   r.xPx <= last.xPx + last.widthPx + max(4.0, last.fontSizePx * 0.6)
                                {
                                    mergedCtRuns[mergedCtRuns.count - 1] = CapturedCoreTextRun(
                                        text: last.text + r.text,
                                        psName: last.psName,
                                        familyName: last.familyName,
                                        hasText: true,
                                        charCount: last.charCount + r.charCount,
                                        glyphCount: last.glyphCount + r.glyphCount,
                                        xPx: last.xPx,
                                        yPx: last.yPx,
                                        widthPx: (r.xPx - last.xPx) + r.widthPx,
                                        fontSizePx: last.fontSizePx,
                                        weight: last.weight,
                                        widthTrait: last.widthTrait,
                                        italic: last.italic,
                                        hasColor: last.hasColor,
                                        colorHex: last.colorHex,
                                        colorAlpha: last.colorAlpha,
                                        truncated: last.truncated || r.truncated
                                    )
                                } else {
                                    mergedCtRuns.append(r)
                                }
                            }
                        } else {
                            // Group geometry-only CoreText runs by horizontal baseline row.
                            var baselineRows: [CapturedCoreTextRun] = []
                            for r in geometryOnlyCoreTextRuns {
                                if let last = baselineRows.last, abs(last.yPx - r.yPx) <= 2.0 {
                                    baselineRows[baselineRows.count - 1] = CapturedCoreTextRun(
                                        text: "",
                                        psName: last.psName,
                                        familyName: last.familyName ?? r.familyName,
                                        hasText: true,
                                        charCount: last.charCount + r.charCount,
                                        glyphCount: last.glyphCount + r.glyphCount,
                                        xPx: min(last.xPx, r.xPx),
                                        yPx: last.yPx,
                                        widthPx: max(last.xPx + last.widthPx, r.xPx + r.widthPx) - min(last.xPx, r.xPx),
                                        fontSizePx: last.fontSizePx,
                                        weight: last.weight,
                                        widthTrait: last.widthTrait,
                                        italic: last.italic,
                                        hasColor: last.hasColor,
                                        colorHex: last.colorHex,
                                        colorAlpha: last.colorAlpha,
                                        truncated: last.truncated || r.truncated
                                    )
                                } else {
                                    baselineRows.append(r)
                                }
                            }

                            if usePdfPairedWithCoreTextTraits {
                                // Group PDF `/ToUnicode` runs by baseline so each rendered line preserves its exact
                                // CoreText wrap boundary across multi-line titles.
                                var pdfLines: [(xPx: Double, yPx: Double, text: String, hex: String, alpha: CGFloat)] = []
                                for pr in pdfResult.textRuns {
                                    let t = pr.text.trimmingCharacters(in: .newlines)
                                    guard !t.isEmpty else { continue }
                                    let px = Double(pr.glyphOriginXsPx.first ?? 0)
                                    let py = Double(pr.baselineYPx)
                                    if let lastIdx = pdfLines.indices.last, abs(pdfLines[lastIdx].yPx - py) <= 2.5 {
                                        let sep = (pdfLines[lastIdx].text.hasSuffix(" ") || t.hasPrefix(" ")) ? "" : " "
                                        pdfLines[lastIdx].text += sep + t
                                    } else {
                                        pdfLines.append((px, py, t, pr.fillHex, pr.fillOpacity))
                                    }
                                }
                                for (idx, pLine) in pdfLines.enumerated() {
                                    let matchedRow = baselineRows.min(by: { abs($0.yPx - pLine.yPx) < abs($1.yPx - pLine.yPx) })
                                        ?? (idx < baselineRows.count ? baselineRows[idx] : baselineRows.first!)
                                    var lineText = pLine.text
                                    if matchedRow.truncated && !lineText.hasSuffix("…") && idx == pdfLines.count - 1 {
                                        lineText += "…"
                                    }
                                    mergedCtRuns.append(
                                        CapturedCoreTextRun(
                                            text: lineText,
                                            psName: matchedRow.psName,
                                            familyName: matchedRow.familyName,
                                            hasText: true,
                                            charCount: lineText.count,
                                            glyphCount: lineText.count,
                                            xPx: pLine.xPx,
                                            yPx: pLine.yPx,
                                            widthPx: matchedRow.widthPx,
                                            fontSizePx: matchedRow.fontSizePx,
                                            weight: matchedRow.weight,
                                            widthTrait: matchedRow.widthTrait,
                                            italic: matchedRow.italic,
                                            hasColor: matchedRow.hasColor,
                                            colorHex: matchedRow.hasColor ? matchedRow.colorHex : pLine.hex,
                                            colorAlpha: matchedRow.hasColor ? matchedRow.colorAlpha : Double(pLine.alpha),
                                            truncated: matchedRow.truncated
                                        )
                                    )
                                }
                            } else {
                                let sourceForWrapping: String
                                if layerCoreTextTruncated && totalDrawnCharsNonEllipsis > 2 && totalDrawnCharsNonEllipsis < harvestedLosslessUtf8.count {
                                    let keepCount = max(1, totalDrawnCharsNonEllipsis - 1)
                                    sourceForWrapping = String(harvestedLosslessUtf8.prefix(keepCount)) + "…"
                                } else {
                                    sourceForWrapping = harvestedLosslessUtf8
                                }
                                let lineStrings = splitLosslessUtf8AcrossBaselines(
                                    fullText: sourceForWrapping,
                                    lineCount: baselineRows.count,
                                    charCounts: baselineRows.map { $0.truncated && $0.glyphCount < $0.charCount ? $0.glyphCount : $0.charCount }
                                )
                                let pdfLooksUpper = !pdfResult.textRuns.isEmpty && pdfResult.textRuns.allSatisfy { r in
                                    let letters = r.text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
                                    return !letters.isEmpty && letters.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
                                }
                                for (idx, row) in baselineRows.enumerated() {
                                    let rawLine = idx < lineStrings.count ? lineStrings[idx] : ""
                                    let finalLine = pdfLooksUpper ? rawLine.uppercased() : rawLine
                                    guard !finalLine.isEmpty else { continue }
                                    mergedCtRuns.append(
                                        CapturedCoreTextRun(
                                            text: finalLine,
                                            psName: row.psName,
                                            familyName: row.familyName,
                                            hasText: true,
                                            charCount: finalLine.count,
                                            glyphCount: finalLine.count,
                                            xPx: row.xPx,
                                            yPx: row.yPx,
                                            widthPx: row.widthPx,
                                            fontSizePx: row.fontSizePx,
                                            weight: row.weight,
                                            widthTrait: row.widthTrait,
                                            italic: row.italic,
                                            hasColor: row.hasColor,
                                            colorHex: row.colorHex,
                                            colorAlpha: row.colorAlpha,
                                            truncated: row.truncated
                                        )
                                    )
                                }
                            }
                        }

                        for (runIdx, run) in mergedCtRuns.enumerated() {
                            let pdfMatchedRun = runIdx < pdfResult.textRuns.count ? pdfResult.textRuns[runIdx] : pdfResult.textRuns.first
                            let fillHex = run.hasColor ? run.colorHex : (pdfMatchedRun?.fillHex ?? fallbackPdfColorHex)
                            let fillAlpha = run.hasColor ? CGFloat(run.colorAlpha) : (pdfMatchedRun?.fillOpacity ?? fallbackPdfAlpha)
                            let familyCss = resolveCoreTextFontFamilyCss(familyName: run.familyName, psName: run.psName)

                            var style = "font-weight:\(ProtoNumberFormatter.compact(CGFloat(run.weight), maxFractionDigits: 1));"
                            if familyCss != "-apple-system, system-ui" {
                                style += "font-family:\(familyCss);"
                            }
                            if run.widthTrait <= -0.10 {
                                style += "font-stretch:condensed;"
                            } else if run.widthTrait >= 0.15 {
                                style += "font-stretch:expanded;"
                            }
                            if run.italic {
                                style += "font-style:italic;"
                            }
                            let opacityAttr = fillAlpha < 0.999
                                ? " fill-opacity=\"\(ProtoNumberFormatter.compact(fillAlpha, maxFractionDigits: 4))\""
                                : ""

                            let xVal = usePdfPairedWithCoreTextTraits
                                ? CGFloat(run.xPx)
                                : (pdfMatchedRun?.glyphOriginXsPx.first ?? CGFloat(run.xPx))
                            let yVal = usePdfPairedWithCoreTextTraits
                                ? CGFloat(run.yPx)
                                : (pdfMatchedRun?.baselineYPx ?? CGFloat(run.yPx))

                            ctSvgTextParts.append(
                                "<text x=\"\(ProtoNumberFormatter.compact(xVal, maxFractionDigits: 1))\" y=\"\(ProtoNumberFormatter.compact(yVal, maxFractionDigits: 1))\" font-size=\"\(ProtoNumberFormatter.compact(CGFloat(run.fontSizePx), maxFractionDigits: 2))\" style=\"\(style)\" fill=\"\(fillHex)\"\(opacityAttr)>\(ProtoNumberFormatter.htmlEscape(run.text))</text>"
                            )
                            ctExtractedRuns.append(
                                ExtractedPdfTextRun(
                                    text: run.text,
                                    fontSizePx: CGFloat(run.fontSizePx),
                                    fontWeight: run.weight,
                                    fontFamilyCss: familyCss,
                                    isItalic: run.italic,
                                    glyphOriginXsPx: [xVal],
                                    baselineYPx: yVal,
                                    fillHex: fillHex,
                                    fillOpacity: fillAlpha,
                                    transformMatrix: nil,
                                    clipPathId: nil
                                )
                            )
                        }

                        extractedTextRuns = ctExtractedRuns
                        vectorTextCount += ctExtractedRuns.count
                        vectorPathCount += pdfResult.vectorPathCount

                        if !pdfResult.svgMarkup.isEmpty {
                            innerHtml += pdfResult.svgMarkup
                        }
                        if !ctSvgTextParts.isEmpty {
                            let svgW = ProtoNumberFormatter.compact(pdfRect.width)
                            let svgH = ProtoNumberFormatter.compact(pdfRect.height)
                            innerHtml += "<svg width=\"\(svgW)\" height=\"\(svgH)\" style=\"position:absolute;left:0;top:0;overflow:visible;font-family:-apple-system,system-ui;white-space:pre;-webkit-font-smoothing:antialiased;text-rendering:geometricPrecision\">\(ctSvgTextParts.joined())</svg>"
                        }
                    } else {
                        extractedTextRuns = pdfResult.textRuns
                        vectorTextCount += pdfResult.textRuns.count
                        vectorPathCount += pdfResult.vectorPathCount

                        if pdfResult.encounteredSoftMaskOrComplexShading && pdfResult.textRuns.isEmpty {
                            // Pure transparency gradient / soft-mask layer (e.g. SwiftUI LinearGradient photo scrim):
                            // render ONLY this isolated CGDrawingLayer cleanly (zero photo/text baked in, ~1KB PNG!).
                            if let sliceUrl = renderIsolatedLayerDataUrl(layer, outputScale: 1.5, requireVisiblePixels: true) {
                                innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"alpha-gradient\" style=\"position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none\"/>"
                            }
                        } else {
                            if pdfResult.encounteredEmbeddedRasterImage,
                               let sliceUrl = renderIsolatedLayerDataUrl(layer)
                            {
                                gpuFallbackSliceCount += 1
                                innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"embedded-raster\" style=\"position:absolute;left:0;top:0;width:100%;height:100%\"/>"
                            }
                            if !pdfResult.svgMarkup.isEmpty {
                                innerHtml += pdfResult.svgMarkup
                            } else if !pdfResult.encounteredEmbeddedRasterImage && pdfResult.textRuns.isEmpty,
                                      let sliceUrl = renderIsolatedLayerDataUrl(layer, outputScale: 1.5, requireVisiblePixels: true)
                            {
                                // Catch-all for any CGDrawingLayer (e.g. SwiftUI LinearGradient / Canvas / shader)
                                // that drew visible pixels via operators not emitted by the PDF-to-SVG subset.
                                innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"drawing-layer-raster\" style=\"position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none\"/>"
                            }
                        }
                    }
                } else if let rawContents = layer.contents {
                    let cfObj = rawContents as CFTypeRef
                    let cfTypeId = CFGetTypeID(cfObj)
                    if cfTypeId == CGImage.typeID {
                        let cgImage = rawContents as! CGImage
                        innerHtml += emitImageContentsHtml(for: layer, cgImage: cgImage)
                    } else if cfTypeId == IOSurfaceGetTypeID(), layer.bounds.width >= 1, layer.bounds.height >= 1 {
                        // SwiftUI ImageLayer / Catalyst IOSurface contents: extract pure isolated pixels directly
                        // from the IOSurface (zero overlay text baked in, zero CALayer.render segfault!).
                        let surface = rawContents as! IOSurfaceRef
                        let ciImage = CIImage(ioSurface: surface)
                        if let cg = sharedCiContext.createCGImage(ciImage, from: ciImage.extent) {
                            innerHtml += emitImageContentsHtml(for: layer, cgImage: cg)
                        }
                    } else if let imgView = layer.delegate as? UIImageView, let cg = imgView.image?.cgImage {
                        innerHtml += emitImageContentsHtml(for: layer, cgImage: cg)
                    } else if layer.bounds.width >= 1, layer.bounds.height >= 1 {
                        // SwiftUI ImageLayer wraps UIImage/CGImage in a CAImageProvider (CFType) that cannot be
                        // drawn via CALayer.render(in:). Render ONLY this isolated layer's contents inside a
                        // temporary sibling-free host view via UIKit's real drawHierarchy compositor so ZERO
                        // overlay text or buttons ever get baked into the photo, then JPEG-encode via emitImageContentsHtml!
                        let tmpHost = UIView(frame: CGRect(origin: .zero, size: layer.bounds.size))
                        tmpHost.backgroundColor = .clear
                        tmpHost.isOpaque = false
                        tmpHost.clipsToBounds = true
                        tmpHost.layer.contents = rawContents
                        tmpHost.layer.contentsRect = layer.contentsRect
                        tmpHost.layer.contentsGravity = layer.contentsGravity
                        tmpHost.layer.contentsScale = layer.contentsScale
                        tmpHost.layer.contentsCenter = layer.contentsCenter
                        tmpHost.layer.masksToBounds = true
                        window.addSubview(tmpHost)
                        defer { tmpHost.removeFromSuperview() }

                        let fmt = UIGraphicsImageRendererFormat()
                        fmt.scale = min(pixelScale, 2.0) // crisp 2x photo backing (~30-60KB JPEG)
                        fmt.opaque = false
                        let isolatedImg = UIGraphicsImageRenderer(size: tmpHost.bounds.size, format: fmt).image { _ in
                            _ = tmpHost.drawHierarchy(in: tmpHost.bounds, afterScreenUpdates: true)
                        }
                        if let cg = isolatedImg.cgImage {
                            innerHtml += emitImageContentsHtml(for: layer, cgImage: cg)
                        } else if let sliceUrl = sliceWindowSnapshotDataUrl(forWindowRectPt: windowFramePt, allowJpeg: true) {
                            gpuFallbackSliceCount += 1
                            innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"contents-surface\" style=\"position:absolute;left:0;top:0;width:100%;height:100%\"/>"
                        }
                    }
                } else if !isRoot,
                          (layer.sublayers?.isEmpty ?? true),
                          innerHtml.isEmpty,
                          !hasVisibleBg,
                          layer.borderWidth <= 0.01,
                          delegateClassName.contains("_SwiftUILayerDelegate"),
                          windowFramePt.width >= 20,
                          windowFramePt.height >= 20
                {
                    // Standalone iOS 27 `SwiftUI.Canvas` RenderBox leaf layer (e.g. custom audio waveform drawings):
                    // verify no smaller text/icon/shape/image layer overlaps this rect ( only larger ancestor panels may enclose it )
                    // and that `obtainWindowSnapshot()` contains drawn foreground contrast inside the interior bounds.
                    let selfArea = windowFramePt.width * windowFramePt.height
                    let overlapsOtherContent = directVisualLayerRects.contains { r in
                        let inter = r.intersection(windowFramePt.insetBy(dx: 2, dy: 2))
                        guard !inter.isNull, !inter.isEmpty else { return false }
                        let rArea = r.width * r.height
                        // Ancestor solid background panels (like `SignPanel` 370x386 enclosing `ClipWaveform` 322x110)
                        // strictly contain `windowFramePt` with much larger area; smaller/equal content layers block slicing.
                        return rArea <= selfArea * 1.15
                    }
                    if !overlapsOtherContent && windowRectHasForegroundContrast(windowFramePt),
                       let sliceUrl = sliceWindowSnapshotDataUrl(forWindowRectPt: windowFramePt, allowJpeg: false, maxOutputScale: 2.0)
                    {
                        gpuFallbackSliceCount += 1
                        gpuFallbackRects.append(windowFramePt)
                        innerHtml += "<img src=\"\(sliceUrl)\" data-stebe-fallback=\"swiftui-canvas\" style=\"position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none\"/>"
                    }
                }
            }

            // Join multi-line runs cleanly without doubling spaces at soft line wraps.
            let combinedPdfText: String = extractedTextRuns.reduce(into: "") { acc, run in
                if acc.isEmpty {
                    acc = run.text
                } else if acc.last?.isWhitespace == true || run.text.first?.isWhitespace == true {
                    acc += run.text
                } else {
                    acc += " " + run.text
                }
            }.trimmingCharacters(in: .whitespacesAndNewlines)

            // Correlate against harvested UIView / accessibility metadata
            let hasExtractedText = !extractedTextRuns.isEmpty || (layer.delegate is UILabel)
            var matchedHarvested: HarvestedViewMetadata?
            if !isRoot, let match = matchMetadataForLayer(layer, windowFramePt: windowFramePt, hasText: hasExtractedText, extractedText: combinedPdfText) {
                consumedHarvestedIndices.insert(match.index)
                matchedHarvested = match.item
            }

            // Build data-* attributes and record RenderedElementBox when meaningful
            var dataAttrs = ""
            var currentNodeIdForChildren = parentNodeId

            let fallbackAccessibleText: String
            if combinedPdfText.isEmpty,
               let h = matchedHarvested,
               (h.isInteractive || !(h.metadata?.copyKey.isEmpty ?? true)),
               !h.accessibilityLabel.isEmpty
            {
                fallbackAccessibleText = h.accessibilityLabel
            } else {
                fallbackAccessibleText = ""
            }

            let isInActiveForegroundSubtree: Bool = {
                if !activeTarget.isModalPresentation { return true }
                var cur: CALayer? = layer
                while let l = cur {
                    if l === activeForegroundRootLayer { return true }
                    cur = l.superlayer
                }
                return false
            }()

            let resolvedText = matchedHarvested?.uiLabelText ?? (combinedPdfText.isEmpty ? fallbackAccessibleText : combinedPdfText)
            let shouldRecordBox = !isRoot && isInActiveForegroundSubtree && (
                matchedHarvested?.metadata != nil
                || !resolvedText.isEmpty
                || (matchedHarvested?.isInteractive ?? false)
                || (hasVisibleBg && (cornerShape != nil || windowFramePt.width >= 32 && windowFramePt.height >= 24))
            )

            if shouldRecordBox {
                let meta = matchedHarvested?.metadata
                let nodeId: String
                if let explicitId = meta?.nodeId, !explicitId.isEmpty {
                    nodeId = explicitId
                } else {
                    autoNodeCounter += 1
                    nodeId = "layer-\(autoNodeCounter)"
                }
                currentNodeIdForChildren = nodeId

                if let meta {
                    dataAttrs += " data-stebe-node-id=\"\(ProtoNumberFormatter.htmlEscape(nodeId))\""
                    if !meta.copyKey.isEmpty {
                        dataAttrs += " data-copy-key=\"\(ProtoNumberFormatter.htmlEscape(meta.copyKey))\""
                        dataAttrs += " data-text-source=\"editable_copy\""
                    } else if meta.textSourceKind == "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA" {
                        dataAttrs += " data-text-source=\"scenario_data\""
                    }
                    if !meta.swiftComponentName.isEmpty {
                        dataAttrs += " data-component=\"\(ProtoNumberFormatter.htmlEscape(meta.swiftComponentName))\""
                    }
                    if !meta.sourceFile.isEmpty {
                        dataAttrs += " data-file=\"\(ProtoNumberFormatter.htmlEscape(meta.sourceFile))\""
                    }
                    if meta.sourceLine > 0 {
                        dataAttrs += " data-line=\"\(meta.sourceLine)\""
                    }
                } else {
                    dataAttrs += " data-stebe-node-id=\"\(ProtoNumberFormatter.htmlEscape(nodeId))\""
                    #if !STEBE_NATIVE_STORYBOARD_ONLY
                    // Automatic copy provenance lookup via EditableCopyRuntimeStore (covers native `Text(copy)`
                    // and UIKit-hosted labels like UISegmentedControl / UINavigationBar / UITabBar with zero wrappers!).
                    if let copyProvenance = EditableCopyRuntimeStore.shared.lookupProvenance(forRenderedText: resolvedText) {
                        dataAttrs += " data-copy-key=\"\(ProtoNumberFormatter.htmlEscape(copyProvenance.key))\""
                        dataAttrs += " data-text-source=\"editable_copy\""
                        if !copyProvenance.sourceFile.isEmpty {
                            dataAttrs += " data-file=\"\(ProtoNumberFormatter.htmlEscape(copyProvenance.sourceFile))\""
                        }
                        if copyProvenance.sourceLine > 0 {
                            dataAttrs += " data-line=\"\(copyProvenance.sourceLine)\""
                        }
                    } else if !resolvedText.isEmpty {
                        dataAttrs += " data-text-source=\"scenario_data\""
                    }
                    #else
                    if !resolvedText.isEmpty {
                        dataAttrs += " data-text-source=\"scenario_data\""
                    }
                    #endif
                }

                let fontSizePt: Double
                let intrinsicWidthPt: Double
                let isTruncated: Bool
                if let h = matchedHarvested, h.uiLabelText != nil {
                    fontSizePt = h.uiLabelFontSizePt
                    intrinsicWidthPt = h.uiLabelIsTruncated ? h.uiLabelIntrinsicWidthPt : Double(windowFramePt.width)
                    isTruncated = h.uiLabelIsTruncated
                } else if let firstRun = extractedTextRuns.first {
                    fontSizePt = ProtoNumberFormatter.round2(Double(firstRun.fontSizePx / max(1.0, pixelScale)))
                    let endsWithEllipsis = resolvedText.hasSuffix("…") || resolvedText.hasSuffix("...")
                    let labelHadEllipsis = (matchedHarvested?.accessibilityLabel.hasSuffix("…") ?? false)
                    let accLabel = matchedHarvested?.accessibilityLabel ?? ""
                    // Strict, honest truncation detection (zero CMap threshold loosening).
                    let normResolved = resolvedText.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
                    let normExpected = accLabel.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
                    let clippedTail = !normExpected.isEmpty
                        && !normResolved.isEmpty
                        && normExpected.count > normResolved.count + 2
                        && normExpected.hasPrefix(String(normResolved.prefix(min(6, normResolved.count))))
                    isTruncated = layerCoreTextTruncated || (endsWithEllipsis && !labelHadEllipsis) || clippedTail
                    if isTruncated {
                        let fullExpectedText = !accLabel.isEmpty ? accLabel : resolvedText
                        intrinsicWidthPt = max(
                            Double(windowFramePt.width) + 8.0,
                            measureIntrinsicSingleLineWidthPt(
                                text: fullExpectedText,
                                fontSizePt: fontSizePt,
                                fontWeight: firstRun.fontWeight
                            )
                        )
                    } else {
                        intrinsicWidthPt = Double(windowFramePt.width)
                    }
                } else {
                    fontSizePt = 0
                    intrinsicWidthPt = 0
                    isTruncated = false
                }

                #if !STEBE_NATIVE_STORYBOARD_ONLY
                let inferredCopy = (meta?.copyKey.isEmpty == false)
                    ? nil
                    : EditableCopyRuntimeStore.shared.lookupProvenance(forRenderedText: resolvedText)
                #else
                let inferredCopy: (key: String, sourceFile: String, sourceLine: Int)? = nil
                #endif
                let resolvedCopyKey = (meta?.copyKey.isEmpty == false) ? meta!.copyKey : (inferredCopy?.key ?? "")

                let sourceLocation: ProtoSourceCodeLocation?
                if let meta, (!meta.sourceFile.isEmpty || meta.sourceLine > 0) {
                    sourceLocation = ProtoSourceCodeLocation(
                        relativeFilePath: meta.sourceFile,
                        startLine: meta.sourceLine,
                        startColumn: meta.sourceColumn,
                        endLine: meta.endLine,
                        endColumn: meta.endColumn
                    )
                } else if let inferredCopy, (!inferredCopy.sourceFile.isEmpty || inferredCopy.sourceLine > 0) {
                    sourceLocation = ProtoSourceCodeLocation(
                        relativeFilePath: inferredCopy.sourceFile,
                        startLine: UInt32(inferredCopy.sourceLine),
                        startColumn: 0,
                        endLine: 0,
                        endColumn: 0
                    )
                } else {
                    sourceLocation = nil
                }

                let harvestedViewClass = matchedHarvested?.uiViewClassName ?? ""
                let isNativeUIKitControl = (layer.delegate is UIStepper)
                    || (layer.delegate is UISegmentedControl)
                    || (layer.delegate is UISwitch)
                    || (layer.delegate is UISlider)
                    || harvestedViewClass.contains("UIStepper")
                    || harvestedViewClass.contains("UISegmentedControl")
                    || harvestedViewClass.contains("UISwitch")
                    || harvestedViewClass.contains("UISlider")
                    || (matchedHarvested?.isInteractive == true && (
                        (abs(windowFramePt.width - 94.0) < 2.0 && abs(windowFramePt.height - 32.0) < 2.0)
                        || (windowFramePt.width > 120.0 && abs(windowFramePt.height - 31.0) < 2.5)
                    ))
                let visualOrigin = isNativeUIKitControl
                    ? "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
                    : (meta?.visualOrigin ?? (
                        layer.delegate is UILabel || layer.delegate is UIControl
                            ? "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
                            : "ELEMENT_VISUAL_ORIGIN_SCREEN_LOCAL_COMPOSITION"
                    ))
                let textSourceKind: String
                if let mKind = meta?.textSourceKind, !mKind.isEmpty, mKind != "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED" {
                    textSourceKind = mKind
                } else if !resolvedCopyKey.isEmpty {
                    textSourceKind = "ELEMENT_TEXT_SOURCE_KIND_EDITABLE_COPY"
                } else if !resolvedText.isEmpty {
                    textSourceKind = "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA"
                } else {
                    textSourceKind = "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED"
                }
                let resolvedComponentName: String
                if isNativeUIKitControl {
                    if let delegateObj = layer.delegate {
                        resolvedComponentName = String(describing: type(of: delegateObj))
                    } else if !harvestedViewClass.isEmpty {
                        resolvedComponentName = harvestedViewClass
                    } else {
                        resolvedComponentName = "NativeAppleControl"
                    }
                } else if let mName = meta?.swiftComponentName, !mName.isEmpty {
                    resolvedComponentName = mName
                } else {
                    resolvedComponentName = !harvestedViewClass.isEmpty ? harvestedViewClass : layerClassName
                }

                // For SwiftUI text-only CGDrawingLayers, Apple pads the backing layer origin outward by ~2-4pt
                // for overhanging glyphs/diacritics (e.g. Vietnamese). Report the true visual glyph rail in
                // ProtoRenderedElementBox while keeping the full padded SVG viewport intact so glyphs never clip.
                var reportedBoxRect = windowFramePt
                if layerClassName == "CGDrawingLayer", !extractedTextRuns.isEmpty {
                    let minGlyphXPt = extractedTextRuns.compactMap { $0.glyphOriginXsPx.first }.map { $0 / max(1.0, pixelScale) }.min() ?? 0
                    if minGlyphXPt > 0.5 && minGlyphXPt < 8.0 {
                        reportedBoxRect.origin.x += minGlyphXPt
                        reportedBoxRect.size.width = max(0, reportedBoxRect.size.width - minGlyphXPt)
                    }
                }
                let finalIntrinsicWidthPt = isTruncated ? intrinsicWidthPt : min(intrinsicWidthPt, Double(reportedBoxRect.width))

                // When a Button's metadata is shared onto its inner CGDrawingLayer text run (for data-copy-key),
                // the text glyph layer (~20pt tall) is NOT the button's tap target — the enclosing button's
                // frameInWindowPt (>= 44pt) is. Only mark is_interactive=true on layers whose own frame is the hit target
                // (or when the enclosing interactive accessibility frame itself is < 44pt so genuine sub-44pt buttons still fail!).
                let interactiveTargetRect = matchedHarvested?.frameInWindowPt ?? reportedBoxRect
                let isInnerTextOfLargerInteractiveControl = hasExtractedText
                    && (matchedHarvested?.isInteractive == true)
                    && interactiveTargetRect.height > reportedBoxRect.height + 8.0
                    && interactiveTargetRect.width >= 43.5
                    && interactiveTargetRect.height >= 43.5

                emittedElementBoxes.append(
                    ProtoRenderedElementBox(
                        node_id: nodeId,
                        parent_node_id: meta?.parentNodeId.isEmpty == false ? meta!.parentNodeId : parentNodeId,
                        frame_pt: ProtoRectPoints(rect: reportedBoxRect),
                        swift_component_name: resolvedComponentName,
                        visual_origin: visualOrigin,
                        text_source_kind: textSourceKind,
                        copy_key: resolvedCopyKey,
                        rendered_text: resolvedText,
                        intrinsic_text_width_pt: ProtoNumberFormatter.round2(finalIntrinsicWidthPt),
                        is_text_truncated: isTruncated,
                        corner_radius_pt: ProtoNumberFormatter.round2(Double(cornerShape?.cornerRadiusPt ?? 0)),
                        font_size_pt: ProtoNumberFormatter.round2(fontSizePt),
                        is_interactive: isInnerTextOfLargerInteractiveControl ? false : (matchedHarvested?.isInteractive ?? false),
                        horizontal_alignment_mode: classifyHorizontalAlignment(framePt: windowFramePt),
                        design_token_names: meta?.designTokenNames ?? [],
                        source_location: sourceLocation
                    )
                )
            }

            // Recurse into visible sublayers ordered by zPosition
            var childrenHtml = ""
            if !skipChildrenForGpuLeaf {
                let visibleSublayers = (layer.sublayers ?? [])
                    .filter { !$0.isHidden && $0.opacity > 0.001 && $0.bounds.width > 0 && $0.bounds.height > 0 }
                    .sorted { $0.zPosition < $1.zPosition }

                childrenHtml = visibleSublayers
                    .map { walkLayer($0, isRoot: false, parentNodeId: currentNodeIdForChildren) }
                    .joined()
            }

            if !childrenHtml.isEmpty && (abs(layer.bounds.minX) > 0.001 || abs(layer.bounds.minY) > 0.001) {
                let ox = ProtoNumberFormatter.compact(-layer.bounds.minX * pixelScale)
                let oy = ProtoNumberFormatter.compact(-layer.bounds.minY * pixelScale)
                childrenHtml = "<div style=\"position:absolute;left:\(ox)px;top:\(oy)px;width:0;height:0\">\(childrenHtml)</div>"
            }

            if innerHtml.isEmpty && childrenHtml.isEmpty && !hasVisibleBg && dataAttrs.isEmpty && layer.borderWidth <= 0.01 {
                return ""
            }

            return "<div\(dataAttrs) style=\"\(style)\">\(innerHtml)\(childrenHtml)</div>"
        }

        // Identify any non-fullscreen presented modal sheet root container so we emit genuine iOS sheet background dimming.
        var presentedSheetTopTransitionLayer: CALayer?
        if let rootVC = window.rootViewController, var topPresented = rootVC.presentedViewController {
            while let next = topPresented.presentedViewController { topPresented = next }
            if let pView = topPresented.view {
                let pFrame = pView.convert(pView.bounds, to: window)
                if pFrame.minY > 12.0 && pFrame.height < window.bounds.height - 12.0 {
                    var cur: CALayer? = pView.layer
                    while let parent = cur?.superlayer, parent !== window.layer {
                        cur = parent
                    }
                    if cur?.superlayer === window.layer {
                        presentedSheetTopTransitionLayer = cur
                    }
                }
            }
        }

        // Recurse into visible sublayers ordered by zPosition (inserting iOS dimming scrim right behind partial-height modal sheets)
        func renderSublayers(of layer: CALayer, isRoot: Bool, parentNodeId: String) -> String {
            let visibleSublayers = (layer.sublayers ?? [])
                .filter { !$0.isHidden && $0.opacity > 0.001 && $0.bounds.width > 0 && $0.bounds.height > 0 }
                .sorted { $0.zPosition < $1.zPosition }
            var parts: [String] = []
            for sub in visibleSublayers {
                if isRoot, let sheetRoot = presentedSheetTopTransitionLayer, sub === sheetRoot {
                    // Never let background-screen `gpuFallbackRects` (such as an underlying `UITabBar` behind a modal sheet)
                    // suppress foreground modal sheet layers!
                    gpuFallbackRects.removeAll()
                    let fullW = ProtoNumberFormatter.compact(window.bounds.width * pixelScale)
                    let fullH = ProtoNumberFormatter.compact(window.bounds.height * pixelScale)
                    parts.append("<div data-stebe-sheet-dim=\"true\" style=\"position:absolute;left:0;top:0;width:\(fullW)px;height:\(fullH)px;background:rgba(0,0,0,0.24);pointer-events:none\"></div>")
                }
                parts.append(walkLayer(sub, isRoot: false, parentNodeId: parentNodeId))
            }
            return parts.joined()
        }

        // Capture any RenderBox `SwiftUI.Canvas` drawings (such as custom vector waveform bars inside
        // `"Hear it again"`) that SwiftUI drew directly into `_UIHostingView`'s display list without a dedicated
        // child `CALayer`: check foreground `harvestedMetadata` regions with zero smaller/equal `directVisualLayerRects`
        // and visible foreground pixel contrast in `obtainWindowSnapshot()`.
        var canvasOverlaysHtml = ""
        var emittedCanvasRects: [CGRect] = []
        let foregroundMinY: CGFloat = {
            if let sheetLayer = presentedSheetTopTransitionLayer {
                return sheetLayer.convert(sheetLayer.bounds, to: window.layer).minY
            }
            return 0
        }()
        for item in harvestedMetadata {
            guard !item.isInsideTabBar else { continue }
            let rect = item.frameInWindowPt
            guard rect.width >= 48, rect.height >= 36,
                  rect.width <= window.bounds.width * 0.96,
                  rect.height <= window.bounds.height * 0.55,
                  rect.minY >= foregroundMinY,
                  window.bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
            else { continue }

            let rectArea = rect.width * rect.height
            let hasDirectLayer = directVisualLayerRects.contains { r in
                let inter = r.intersection(rect.insetBy(dx: 3, dy: 3))
                guard !inter.isNull, !inter.isEmpty else { return false }
                return (r.width * r.height) <= rectArea * 1.12
            }
            if hasDirectLayer { continue }

            let overlapsGpuOrPrevCanvas = (gpuFallbackRects + emittedCanvasRects).contains { r in
                let inter = r.intersection(rect)
                guard !inter.isNull, !inter.isEmpty else { return false }
                return (inter.width * inter.height) / max(1.0, min(rectArea, r.width * r.height)) >= 0.30
            }
            if overlapsGpuOrPrevCanvas { continue }

            guard windowRectHasForegroundContrast(rect),
                  let sliceUrl = sliceWindowSnapshotDataUrl(forWindowRectPt: rect, allowJpeg: false, maxOutputScale: 2.0)
            else { continue }

            emittedCanvasRects.append(rect)
            gpuFallbackSliceCount += 1
            let xPx = ProtoNumberFormatter.compact(rect.minX * pixelScale)
            let yPx = ProtoNumberFormatter.compact(rect.minY * pixelScale)
            let wPx = ProtoNumberFormatter.compact(rect.width * pixelScale)
            let hPx = ProtoNumberFormatter.compact(rect.height * pixelScale)
            canvasOverlaysHtml += "<div style=\"position:absolute;left:\(xPx)px;top:\(yPx)px;width:\(wPx)px;height:\(hPx)px;pointer-events:none\"><img src=\"\(sliceUrl)\" data-stebe-fallback=\"swiftui-canvas\" style=\"position:absolute;left:0;top:0;width:100%;height:100%\"/></div>"
        }

        let layersHtml = "<div style=\"position:absolute;box-sizing:border-box;left:0px;top:0px;width:\(ProtoNumberFormatter.compact(window.bounds.width * pixelScale))px;height:\(ProtoNumberFormatter.compact(window.bounds.height * pixelScale))px;\">\(renderSublayers(of: window.layer, isRoot: true, parentNodeId: ""))\(canvasOverlaysHtml)</div>"

        // Emit transparent metadata anchors for any tagged accessibility nodes that did not bind to a dedicated CALayer
        // (e.g. SwiftUI interactive hit containers or grouped cards).
        var orphanAnchorsHtml = ""
        for (idx, item) in harvestedMetadata.enumerated() where !consumedHarvestedIndices.contains(idx) {
            guard let meta = item.metadata else { continue }
            let nodeId = meta.nodeId.isEmpty ? "meta-\(idx + 1)" : meta.nodeId
            let framePt = item.frameInWindowPt
            let xPx = ProtoNumberFormatter.compact(framePt.minX * pixelScale)
            let yPx = ProtoNumberFormatter.compact(framePt.minY * pixelScale)
            let wPx = ProtoNumberFormatter.compact(framePt.width * pixelScale)
            let hPx = ProtoNumberFormatter.compact(framePt.height * pixelScale)

            var attrs = " data-stebe-node-id=\"\(ProtoNumberFormatter.htmlEscape(nodeId))\""
            if !meta.copyKey.isEmpty {
                attrs += " data-copy-key=\"\(ProtoNumberFormatter.htmlEscape(meta.copyKey))\""
            }
            if !meta.swiftComponentName.isEmpty {
                attrs += " data-component=\"\(ProtoNumberFormatter.htmlEscape(meta.swiftComponentName))\""
            }
            if !meta.sourceFile.isEmpty {
                attrs += " data-file=\"\(ProtoNumberFormatter.htmlEscape(meta.sourceFile))\""
            }
            if meta.sourceLine > 0 {
                attrs += " data-line=\"\(meta.sourceLine)\""
            }

            orphanAnchorsHtml += "<div\(attrs) style=\"position:absolute;left:\(xPx)px;top:\(yPx)px;width:\(wPx)px;height:\(hPx)px;pointer-events:none\"></div>"

            let sourceLocation: ProtoSourceCodeLocation? = (!meta.sourceFile.isEmpty || meta.sourceLine > 0)
                ? ProtoSourceCodeLocation(
                    relativeFilePath: meta.sourceFile,
                    startLine: meta.sourceLine,
                    startColumn: meta.sourceColumn,
                    endLine: meta.endLine,
                    endColumn: meta.endColumn
                )
                : nil

            emittedElementBoxes.append(
                ProtoRenderedElementBox(
                    node_id: nodeId,
                    parent_node_id: meta.parentNodeId,
                    frame_pt: ProtoRectPoints(rect: framePt),
                    swift_component_name: meta.swiftComponentName.isEmpty ? item.uiViewClassName : meta.swiftComponentName,
                    visual_origin: meta.visualOrigin,
                    text_source_kind: meta.textSourceKind,
                    copy_key: meta.copyKey,
                    rendered_text: item.uiLabelText ?? item.accessibilityLabel,
                    intrinsic_text_width_pt: ProtoNumberFormatter.round2(item.uiLabelIntrinsicWidthPt),
                    is_text_truncated: item.uiLabelIsTruncated,
                    corner_radius_pt: 0,
                    font_size_pt: ProtoNumberFormatter.round2(item.uiLabelFontSizePt),
                    is_interactive: item.isInteractive,
                    horizontal_alignment_mode: classifyHorizontalAlignment(framePt: framePt),
                    design_token_names: meta.designTokenNames,
                    source_location: sourceLocation
                )
            )
        }

        let surfaceW = ProtoNumberFormatter.compact(CGFloat(job.deviceProfile.logicalWidthPt) * pixelScale)
        let surfaceH = ProtoNumberFormatter.compact(CGFloat(job.deviceProfile.logicalHeightPt) * pixelScale)
        let invScale = String(format: "%.8f", 1.0 / Double(pixelScale))
        let widthPtStr = ProtoNumberFormatter.compact(CGFloat(job.deviceProfile.logicalWidthPt))
        let heightPtStr = ProtoNumberFormatter.compact(CGFloat(job.deviceProfile.logicalHeightPt))

        let statusBarHtml = renderAuthenticIphoneStatusBarHtml(
            profile: job.deviceProfile,
            appearance: job.appearance,
            pixelScale: pixelScale
        )

        let fragmentHtml = """
        <div class="stebe-screen-fragment" data-screen-site-id="\(ProtoNumberFormatter.htmlEscape(job.screenSiteId))" data-state-id="\(ProtoNumberFormatter.htmlEscape(job.stateId))" data-device-profile-id="\(ProtoNumberFormatter.htmlEscape(job.deviceProfile.profileId))" data-appearance="\(job.appearance.rawValue)" data-dynamic-type-size="\(job.dynamicTypePreset.rawValue)" data-scenario-id="\(ProtoNumberFormatter.htmlEscape(job.scenarioId))" data-width-pt="\(widthPtStr)" data-height-pt="\(heightPtStr)" data-pixel-scale="\(ProtoNumberFormatter.compact(pixelScale))" style="position:relative;width:\(widthPtStr)px;height:\(heightPtStr)px;overflow:hidden;isolation:isolate"><div class="stebe-screen-surface" style="position:absolute;left:0;top:0;width:\(surfaceW)px;height:\(surfaceH)px;transform:scale(\(invScale));transform-origin:0 0">\(layersHtml)\(orphanAnchorsHtml)\(statusBarHtml)</div></div>
        """

        // Hard Character Parity Gate: verify EVERY harvested UIKit/SwiftUI foreground string (both editable copy
        // AND domain scenario text like multilingual Unicode titles) survived intact into the
        // emitted vector HTML text with zero dropped glyphs.
        var allExpectedTexts = expectedSourceTexts
        let topVisibleFrame = window.bounds
        for item in harvestedMetadata {
            // Skip icon-only accessibility descriptions (SF Symbols such as "calendar", "bookmark") and
            // Liquid Glass UITabBar items captured inside GPU backdrop slices (verified via pixel parity).
            if item.isImageOnly && item.uiLabelText == nil { continue }
            if item.isInsideTabBar { continue }

            let candidate = (item.uiLabelText?.isEmpty == false ? item.uiLabelText! : item.accessibilityLabel)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            // Only enforce on text actually intersecting the visible viewport (not off-screen scrolled rows).
            guard item.frameInWindowPt.intersects(topVisibleFrame) else { continue }
            // Skip text rendered exclusively inside a GPU backdrop slice (verified by Catalyst-vs-HTML pixel parity).
            let insideGpuBackdrop = gpuFallbackRects.contains { rect in
                let inter = rect.intersection(item.frameInWindowPt)
                guard !inter.isNull && !inter.isEmpty else { return false }
                let itemArea = max(1.0, item.frameInWindowPt.width * item.frameInWindowPt.height)
                return (inter.width * inter.height) / itemArea >= 0.85
            }
            if insideGpuBackdrop { continue }
            // Skip purely numeric or symbol-only accessibility hints.
            let hasLetters = candidate.unicodeScalars.contains { CharacterSet.letters.contains($0) }
            guard hasLetters else { continue }
            // Only require text that actually drew on screen (skip invisible accessibility-only labels on icon-only buttons).
            let looksLikeIconButtonLabel = item.isInteractive && item.uiLabelText == nil && item.frameInWindowPt.width <= 46 && item.frameInWindowPt.height <= 46
            if looksLikeIconButtonLabel { continue }
            if !allExpectedTexts.contains(candidate) {
                allExpectedTexts.append(candidate)
            }
        }

        // Strip markup tags to inspect pure visible DOM/SVG text cleanly (handles wrapped CJK without false positives).
        let strippedDomText = fragmentHtml
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .precomposedStringWithCanonicalMapping
            .lowercased()
        let compactHtml = strippedDomText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        let compactNoSpaceHtml = strippedDomText.components(separatedBy: .whitespacesAndNewlines).joined()

        let nativelyTruncatedPrefixes: [String] = emittedElementBoxes
            .filter { $0.is_text_truncated && !$0.rendered_text.isEmpty }
            .map {
                $0.rendered_text
                    .replacingOccurrences(of: "…", with: "")
                    .precomposedStringWithCanonicalMapping
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
            }
            .filter { $0.count >= 4 }

        var missingExpectedTexts: [String] = []
        let syntheticJoinPunct = CharacterSet(charactersIn: ",.;:!?()[]")
        for rawExpected in allExpectedTexts {
            let normExpected = rawExpected
                .precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !normExpected.isEmpty else { continue }
            if nativelyTruncatedPrefixes.contains(where: { normExpected.hasPrefix($0) }) {
                continue
            }
            // Check every whitespace-separated word of expected text exists intact in the emitted HTML
            // (stripping UIKit's synthetic `, ` accessibility join punctuation while catching ANY single dropped character!).
            let words = normExpected
                .components(separatedBy: .whitespacesAndNewlines)
                .map { $0.trimmingCharacters(in: syntheticJoinPunct) }
                .filter { !$0.isEmpty }
            let anyMissing = words.contains { word in
                !compactHtml.contains(word) && !compactNoSpaceHtml.contains(word)
            }
            if anyMissing {
                missingExpectedTexts.append(rawExpected)
            }
        }

        // Capture ground-truth Apple window bitmap PNG at crisp 1.5x scale only on parity-checked variants (saving ~85% SSD writes).
        var referencePngData: Data? = nil
        if job.captureReferencePng, let cgSnapshot = obtainWindowSnapshot() {
            let targetSize = CGSize(width: window.bounds.width * 1.5, height: window.bounds.height * 1.5)
            let scaledFormat = UIGraphicsImageRendererFormat()
            scaledFormat.scale = 1.0
            scaledFormat.opaque = true
            let resized = UIGraphicsImageRenderer(size: targetSize, format: scaledFormat).image { _ in
                UIImage(cgImage: cgSnapshot).draw(in: CGRect(origin: .zero, size: targetSize))
            }
            referencePngData = resized.pngData()
        }

        let elementBoxes = ProtoRenderedScreenElementBoxes(
            screen_site_id: job.screenSiteId,
            state_id: job.stateId,
            device_profile_id: job.deviceProfile.profileId,
            appearance: job.appearance.rawValue,
            dynamic_type_size: job.dynamicTypePreset.rawValue,
            scenario_id: job.scenarioId,
            logical_width_pt: job.deviceProfile.logicalWidthPt,
            logical_height_pt: job.deviceProfile.logicalHeightPt,
            elements: emittedElementBoxes
        )

        let hashDigest = SHA256.hash(data: Data(fragmentHtml.utf8))
        let contentHash = hashDigest.map { String(format: "%02x", $0) }.joined()
        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)

        return ExportedScreenFragmentResult(
            fragmentHtml: fragmentHtml,
            elementBoxes: elementBoxes,
            referencePngData: referencePngData,
            missingExpectedTexts: missingExpectedTexts,
            contentHash: contentHash,
            vectorTextCount: vectorTextCount,
            vectorPathCount: vectorPathCount,
            gpuFallbackSliceCount: gpuFallbackSliceCount,
            exportDurationMs: elapsedMs
        )
    }

    private func compositeNativeWindowsImage(primaryWindow: UIWindow, scale: CGFloat) -> UIImage? {
        let windows = ViewAndAccessibilityMetadataHarvester.visibleCompositeWindows(for: primaryWindow)
        for w in windows {
            prepareLayerScales(w.layer, scale: scale)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: primaryWindow.bounds.size, format: format).image { ctx in
            for w in windows {
                let drawRect: CGRect
                if w === primaryWindow {
                    drawRect = primaryWindow.bounds
                } else if abs(w.bounds.width - primaryWindow.bounds.width) < 1 &&
                          abs(w.bounds.height - primaryWindow.bounds.height) < 1
                {
                    drawRect = primaryWindow.bounds
                } else {
                    drawRect = w.convert(w.bounds, to: primaryWindow)
                }
                if !w.drawHierarchy(in: drawRect, afterScreenUpdates: true) {
                    ctx.cgContext.saveGState()
                    ctx.cgContext.translateBy(x: drawRect.minX, y: drawRect.minY)
                    w.layer.render(in: ctx.cgContext)
                    ctx.cgContext.restoreGState()
                }
            }
        }
    }

    private func exportNativeOnly(
        window: UIWindow,
        job: ScreenRenderJob
    ) -> ExportedScreenFragmentResult {
        let startTime = Date()
        let nativeCaptureScale: CGFloat = 2.0
        let pixelScale = CGFloat(job.deviceProfile.pixelScale)

        let activeTarget = ViewAndAccessibilityMetadataHarvester.resolveActivePresentationTarget(for: window)
        let activeWindow = activeTarget.activeWindow
        let foregroundRootView = activeTarget.foregroundRootView

        // Capture real native composited UIImage at crisp 2x scale across all visible scene windows
        // (including `.sheet` modals and `UIAlertController` alerts living in separate presentation windows).
        // PNG compression and SHA-256 hashing are deferred off the MainActor to a concurrent I/O queue.
        let referenceImage: UIImage? = job.captureReferencePng
            ? compositeNativeWindowsImage(primaryWindow: window, scale: nativeCaptureScale)
            : nil

        // Harvest UIView + SwiftUI accessibility tree strictly from the active foreground presentation subtree
        // (never mixing dimmed background elements behind a sheet or alert).
        let harvestedMetadata = ViewAndAccessibilityMetadataHarvester.harvest(
            from: foregroundRootView,
            in: activeWindow,
            primaryWindow: window
        )

        var directLayerMetadataMap: [ObjectIdentifier: Int] = [:]
        for (idx, item) in harvestedMetadata.enumerated() {
            if let layerId = item.layerIdentifier, directLayerMetadataMap[layerId] == nil || item.metadata != nil {
                directLayerMetadataMap[layerId] = idx
            }
        }

        func convertLayerRectToPrimaryWindow(_ layer: CALayer) -> CGRect {
            let inActive = layer.convert(layer.bounds, to: activeWindow.layer)
            if activeWindow === window {
                return inActive
            }
            if abs(activeWindow.bounds.width - window.bounds.width) < 1 &&
               abs(activeWindow.bounds.height - window.bounds.height) < 1
            {
                return inActive
            }
            return activeWindow.convert(inActive, to: window)
        }

        func classifyHorizontalAlignment(framePt: CGRect) -> String {
            let screenW = CGFloat(job.deviceProfile.logicalWidthPt)
            if framePt.width >= screenW * 0.92 && framePt.minX <= 8.0 {
                return "full_bleed"
            }
            let centerOffset = abs(framePt.midX - screenW / 2.0)
            if centerOffset <= 4.0 && framePt.minX > 24.0 {
                return "center"
            }
            let trailingGap = screenW - framePt.maxX
            if trailingGap < framePt.minX - 12.0 && framePt.minX > screenW * 0.35 {
                return "trailing"
            }
            return "leading"
        }

        var emittedElementBoxes: [ProtoRenderedElementBox] = []
        var emittedTextRects: [CGRect] = []
        var consumedHarvestedIndices = Set<Int>()
        var autoNodeCounter = 0

        func nextNodeId(_ explicit: String?) -> String {
            if let explicit, !explicit.isEmpty { return explicit }
            autoNodeCounter += 1
            return "layer-\(autoNodeCounter)"
        }

        func matchHarvestedForRect(
            _ layer: CALayer,
            windowFramePt: CGRect,
            hasText: Bool,
            extractedText: String
        ) -> (index: Int, item: HarvestedViewMetadata)? {
            let layerId = ObjectIdentifier(layer)
            if let directIdx = directLayerMetadataMap[layerId], !consumedHarvestedIndices.contains(directIdx) {
                let item = harvestedMetadata[directIdx]
                if item.metadata != nil || item.uiLabelText != nil || item.isInteractive || item.isImageOnly {
                    return (directIdx, item)
                }
            }
            var bestIdx: Int?
            var bestScore: Double = 0
            let layerArea = max(1.0, Double(windowFramePt.width * windowFramePt.height))
            let trimmedExtracted = extractedText.trimmingCharacters(in: .whitespacesAndNewlines)

            for (idx, item) in harvestedMetadata.enumerated() {
                if consumedHarvestedIndices.contains(idx) { continue }
                let targetRect = item.frameInWindowPt
                let inter = windowFramePt.intersection(targetRect)
                guard !inter.isNull, inter.width > 0.5, inter.height > 0.5 else { continue }
                let interArea = Double(inter.width * inter.height)
                let targetArea = max(1.0, Double(targetRect.width * targetRect.height))
                let iou = interArea / max(1.0, layerArea + targetArea - interArea)
                let containment = interArea / layerArea
                var score = iou
                if hasText {
                    let accLabel = (item.uiLabelText ?? item.accessibilityLabel).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedExtracted.isEmpty && !accLabel.isEmpty &&
                        (accLabel == trimmedExtracted || accLabel.contains(trimmedExtracted) || trimmedExtracted.contains(accLabel))
                        && containment >= 0.70
                    {
                        score = max(score, 0.85 + iou * 0.15)
                    }
                }
                if score > bestScore && score >= 0.50 {
                    bestScore = score
                    bestIdx = idx
                }
            }
            if let bestIdx {
                return (bestIdx, harvestedMetadata[bestIdx])
            }
            return nil
        }

        func walkNativeLayer(_ layer: CALayer, isRoot: Bool, parentNodeId: String) {
            guard !layer.isHidden, layer.opacity > 0.001, layer.bounds.width > 0.5, layer.bounds.height > 0.5 else {
                return
            }
            let windowFramePt = convertLayerRectToPrimaryWindow(layer)
            let layerClassName = String(describing: type(of: layer))
            let delegateClassName = layer.delegate.map { String(describing: type(of: $0)) } ?? ""

            if !isRoot && (
                windowFramePt.maxX < -1000
                || windowFramePt.maxY < -1000
                || layerClassName.contains("ScrollPocket")
                || layerClassName.contains("EdgeEffect")
                || delegateClassName.contains("ScrollPocket")
                || delegateClassName.contains("EdgeEffect")
                || delegateClassName == "UISDFBackdropView"
                || delegateClassName == "UISDFView"
            ) {
                return
            }

            var resolvedText = ""
            var fontSizePt: Double = 0
            var intrinsicWidthPt: Double = Double(windowFramePt.width)
            var isTruncated = false
            var reportedBoxRect = windowFramePt

            if let label = layer.delegate as? UILabel {
                let text = (label.text ?? label.attributedText?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    resolvedText = text
                    let font = label.font ?? UIFont.systemFont(ofSize: 17)
                    fontSizePt = Double(font.pointSize)
                    let unconstrained = (text as NSString).size(withAttributes: [.font: font])
                    intrinsicWidthPt = Double(ceil(unconstrained.width))
                    if label.numberOfLines == 1 {
                        isTruncated = Double(unconstrained.width) > Double(label.bounds.width) + 1.0
                    } else if label.numberOfLines > 1 {
                        let fitted = label.sizeThatFits(CGSize(width: max(1, label.bounds.width), height: .greatestFiniteMagnitude))
                        isTruncated = fitted.height > label.bounds.height + 1.0
                    }
                }
            } else if layerClassName == "CGDrawingLayer",
                      class_getMethodImplementation(type(of: layer), #selector(CALayer.draw(in:)))
                      != class_getMethodImplementation(CALayer.self, #selector(CALayer.draw(in:)))
            {
                // Fast path: match tight UIKit/SwiftUI accessibility text first to avoid spinning up a
                // full UIGraphicsPDFRenderer for every SwiftUI text layer on every screen.
                var fastMatchedText = ""
                var fastFontPt: Double = 0
                var fastTruncated = false
                var fastScore: Double = 0
                let layerArea = max(1.0, Double(windowFramePt.width * windowFramePt.height))
                for item in harvestedMetadata {
                    let cand = (item.uiLabelText?.isEmpty == false ? item.uiLabelText! : item.accessibilityLabel)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cand.isEmpty else { continue }
                    if item.isInteractive && item.uiLabelText == nil &&
                        (item.frameInWindowPt.height > windowFramePt.height * 1.4 || item.frameInWindowPt.width > windowFramePt.width * 1.4)
                    {
                        continue
                    }
                    let inter = windowFramePt.intersection(item.frameInWindowPt)
                    guard !inter.isNull, !inter.isEmpty else { continue }
                    let interArea = Double(inter.width * inter.height)
                    let unionArea = layerArea + Double(item.frameInWindowPt.width * item.frameInWindowPt.height) - interArea
                    let iou = interArea / max(1.0, unionArea)
                    if iou >= 0.58 && iou > fastScore {
                        fastScore = iou
                        fastMatchedText = cand
                        fastFontPt = item.uiLabelFontSizePt
                        fastTruncated = item.uiLabelIsTruncated
                    }
                }
                if !fastMatchedText.isEmpty {
                    resolvedText = fastMatchedText
                    fontSizePt = fastFontPt > 0 ? fastFontPt : ProtoNumberFormatter.round2(Double(min(windowFramePt.height * 0.78, 34.0)))
                    isTruncated = fastTruncated || resolvedText.hasSuffix("…")
                    intrinsicWidthPt = Double(reportedBoxRect.width)
                } else {
                    let pdfRect = CGRect(x: 0, y: 0, width: layer.bounds.width * pixelScale, height: layer.bounds.height * pixelScale)
                    CoreTextCaptureBridge.beginCapture(layerHeightPx: pdfRect.height, pixelScale: pixelScale)
                    let pdfRenderer = UIGraphicsPDFRenderer(bounds: pdfRect)
                    let drawTraits = UITraitCollection(userInterfaceStyle: job.appearance.uiInterfaceStyle)
                    _ = pdfRenderer.pdfData { ctx in
                        drawTraits.performAsCurrent {
                            ctx.beginPage()
                            ctx.cgContext.scaleBy(x: pixelScale, y: pixelScale)
                            UIGraphicsPushContext(ctx.cgContext)
                            ctx.cgContext.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
                            layer.draw(in: ctx.cgContext)
                            UIGraphicsPopContext()
                        }
                    }
                    let rawRuns = CoreTextCaptureBridge.endCapture()
                    if !rawRuns.isEmpty {
                        let directRuns = rawRuns.filter { $0.hasText && !$0.text.isEmpty && !($0.truncated && $0.text == "…") }
                        if !directRuns.isEmpty {
                            resolvedText = directRuns.reduce(into: "") { acc, run in
                                if acc.isEmpty {
                                    acc = run.text
                                } else if acc.last?.isWhitespace == true || run.text.first?.isWhitespace == true {
                                    acc += run.text
                                } else {
                                    acc += " " + run.text
                                }
                            }.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if let first = rawRuns.first {
                            fontSizePt = ProtoNumberFormatter.round2(first.fontSizePx / Double(max(1.0, pixelScale)))
                            let minGlyphXPt = CGFloat(rawRuns.map { $0.xPx }.min() ?? 0) / max(1.0, pixelScale)
                            if minGlyphXPt > 0.5 && minGlyphXPt < 8.0 {
                                reportedBoxRect.origin.x += minGlyphXPt
                                reportedBoxRect.size.width = max(0, reportedBoxRect.size.width - minGlyphXPt)
                            }
                        }
                        isTruncated = rawRuns.contains(where: { $0.truncated }) || resolvedText.hasSuffix("…")
                        intrinsicWidthPt = Double(reportedBoxRect.width)
                    }
                }
            }

            let hasText = !resolvedText.isEmpty
            let matched = !isRoot ? matchHarvestedForRect(layer, windowFramePt: windowFramePt, hasText: hasText, extractedText: resolvedText) : nil
            if let matched {
                consumedHarvestedIndices.insert(matched.index)
            }
            let matchedItem = matched?.item
            let meta = matchedItem?.metadata
            if resolvedText.isEmpty, let matchedItem, matchedItem.isInteractive {
                let fallbackLabel = (matchedItem.uiLabelText?.isEmpty == false ? matchedItem.uiLabelText! : matchedItem.accessibilityLabel)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !fallbackLabel.isEmpty {
                    resolvedText = fallbackLabel
                }
            }
            let effectiveHasText = !resolvedText.isEmpty

            let isDivider = !isRoot && !effectiveHasText && windowFramePt.height > 0 && windowFramePt.height <= 1.5 && windowFramePt.width >= 120
            let isIcon = !isRoot && !effectiveHasText && (
                (layer.delegate is UIImageView)
                || (matchedItem?.isImageOnly == true)
                || (layer.contents != nil && windowFramePt.width >= 10 && windowFramePt.width <= 44 && windowFramePt.height >= 10 && windowFramePt.height <= 44)
            )
            let isInteractive = matchedItem?.isInteractive ?? (layer.delegate is UIControl)

            var currentNodeIdForChildren = parentNodeId
            if !isRoot && (effectiveHasText || isDivider || isIcon || isInteractive || meta != nil) {
                let nodeId = nextNodeId(meta?.nodeId)
                currentNodeIdForChildren = nodeId

                let interactiveTargetRect = matchedItem?.frameInWindowPt ?? reportedBoxRect
                let isInnerTextOfLargerInteractiveControl = hasText
                    && isInteractive
                    && interactiveTargetRect.height > reportedBoxRect.height + 8.0
                    && interactiveTargetRect.width >= 43.5
                    && interactiveTargetRect.height >= 43.5

                let componentName = (meta?.swiftComponentName.isEmpty == false)
                    ? meta!.swiftComponentName
                    : ((matchedItem?.uiViewClassName.isEmpty == false) ? matchedItem!.uiViewClassName : layerClassName)

                let visualOrigin = (layer.delegate is UILabel || layer.delegate is UIControl)
                    ? "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL"
                    : (meta?.visualOrigin ?? "ELEMENT_VISUAL_ORIGIN_SCREEN_LOCAL_COMPOSITION")

                let textSourceKind = effectiveHasText
                    ? (meta?.textSourceKind ?? "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA")
                    : "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED"

                let sourceLocation: ProtoSourceCodeLocation? = {
                    guard let meta, (!meta.sourceFile.isEmpty || meta.sourceLine > 0) else { return nil }
                    return ProtoSourceCodeLocation(
                        relativeFilePath: meta.sourceFile,
                        startLine: meta.sourceLine,
                        startColumn: meta.sourceColumn,
                        endLine: meta.endLine,
                        endColumn: meta.endColumn
                    )
                }()

                emittedElementBoxes.append(
                    ProtoRenderedElementBox(
                        node_id: nodeId,
                        parent_node_id: (meta?.parentNodeId.isEmpty == false) ? meta!.parentNodeId : parentNodeId,
                        frame_pt: ProtoRectPoints(rect: reportedBoxRect),
                        swift_component_name: componentName,
                        visual_origin: visualOrigin,
                        text_source_kind: textSourceKind,
                        copy_key: meta?.copyKey ?? "",
                        rendered_text: resolvedText,
                        intrinsic_text_width_pt: ProtoNumberFormatter.round2(intrinsicWidthPt),
                        is_text_truncated: isTruncated,
                        corner_radius_pt: ProtoNumberFormatter.round2(Double(layer.cornerRadius)),
                        font_size_pt: ProtoNumberFormatter.round2(fontSizePt),
                        is_interactive: isInnerTextOfLargerInteractiveControl ? false : isInteractive,
                        horizontal_alignment_mode: classifyHorizontalAlignment(framePt: reportedBoxRect),
                        design_token_names: meta?.designTokenNames ?? [],
                        source_location: sourceLocation
                    )
                )
                if hasText {
                    emittedTextRects.append(reportedBoxRect)
                }
            }

            let visibleSublayers = (layer.sublayers ?? [])
                .filter { !$0.isHidden && $0.opacity > 0.001 && $0.bounds.width > 0.5 && $0.bounds.height > 0.5 }
                .sorted { $0.zPosition < $1.zPosition }
            for sub in visibleSublayers {
                walkNativeLayer(sub, isRoot: false, parentNodeId: currentNodeIdForChildren)
            }
        }

        walkNativeLayer(foregroundRootView.layer, isRoot: true, parentNodeId: "")

        // Emit unconsumed interactive accessibility controls (e.g. SwiftUI Buttons / NavigationLinks / alert actions)
        // strictly from the foreground subtree so hit-target checks and canvas hotspots stay accurate without
        // duplicating inner text labels as overlapping text boxes.
        for (idx, item) in harvestedMetadata.enumerated() where !consumedHarvestedIndices.contains(idx) {
            guard item.isInteractive || item.metadata != nil else { continue }
            let framePt = item.frameInWindowPt
            guard framePt.width > 1, framePt.height > 1,
                  framePt.maxX >= 0, framePt.minX <= window.bounds.width,
                  framePt.maxY >= 0, framePt.minY <= window.bounds.height
            else { continue }

            let overlapsEmittedText = emittedTextRects.contains { r in
                let inter = r.intersection(framePt)
                return !inter.isNull && inter.width > 4 && inter.height > 4
            }
            let boxText = overlapsEmittedText
                ? ""
                : (item.uiLabelText ?? item.accessibilityLabel).trimmingCharacters(in: .whitespacesAndNewlines)
            let nodeId = nextNodeId(item.metadata?.nodeId)
            emittedElementBoxes.append(
                ProtoRenderedElementBox(
                    node_id: nodeId,
                    parent_node_id: item.metadata?.parentNodeId ?? "",
                    frame_pt: ProtoRectPoints(rect: framePt),
                    swift_component_name: item.metadata?.swiftComponentName.isEmpty == false ? item.metadata!.swiftComponentName : item.uiViewClassName,
                    visual_origin: item.metadata?.visualOrigin ?? "ELEMENT_VISUAL_ORIGIN_NATIVE_APPLE_CONTROL",
                    text_source_kind: boxText.isEmpty ? "ELEMENT_TEXT_SOURCE_KIND_UNSPECIFIED" : "ELEMENT_TEXT_SOURCE_KIND_SCENARIO_DATA",
                    copy_key: item.metadata?.copyKey ?? "",
                    rendered_text: boxText,
                    intrinsic_text_width_pt: ProtoNumberFormatter.round2(item.uiLabelIntrinsicWidthPt),
                    is_text_truncated: item.uiLabelIsTruncated,
                    corner_radius_pt: 0,
                    font_size_pt: ProtoNumberFormatter.round2(item.uiLabelFontSizePt),
                    is_interactive: item.isInteractive,
                    horizontal_alignment_mode: classifyHorizontalAlignment(framePt: framePt),
                    design_token_names: item.metadata?.designTokenNames ?? [],
                    source_location: nil
                )
            )
        }

        let elementBoxes = ProtoRenderedScreenElementBoxes(
            screen_site_id: job.screenSiteId,
            state_id: job.stateId,
            device_profile_id: job.deviceProfile.profileId,
            appearance: job.appearance.rawValue,
            dynamic_type_size: job.dynamicTypePreset.rawValue,
            scenario_id: job.scenarioId,
            logical_width_pt: job.deviceProfile.logicalWidthPt,
            logical_height_pt: job.deviceProfile.logicalHeightPt,
            elements: emittedElementBoxes
        )

        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)

        return ExportedScreenFragmentResult(
            fragmentHtml: "",
            elementBoxes: elementBoxes,
            referencePngData: nil,
            referenceImage: referenceImage,
            missingExpectedTexts: [],
            contentHash: "",
            vectorTextCount: 0,
            vectorPathCount: 0,
            gpuFallbackSliceCount: 0,
            exportDurationMs: elapsedMs
        )
    }

    private func prepareLayerScales(_ layer: CALayer, scale: CGFloat) {
        layer.contentsScale = scale
        layer.rasterizationScale = scale
        if layer.delegate is UILabel || String(describing: type(of: layer)) == "CGDrawingLayer" {
            layer.setNeedsDisplay()
            layer.displayIfNeeded()
        }
        layer.sublayers?.forEach { prepareLayerScales($0, scale: scale) }
    }
}
