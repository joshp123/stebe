// Stebe Optical & Alignment Redliner
// Evaluates rendered iOS screens against principal-designer optical invariants:
//   1. Minimal vertical rails & sibling leading-edge drift
//   2. Leading icon alignment to first text line (not multi-line block center)
//   3. Horizontal divider alignment to text rail
//   4. Text/content overlap & floating bar collision
//   5. Text truncation & sub-44pt interactive targets
// Emits BOTH a dense plain-text LLM critique and a visual redline overlay PNG.
//
// Usage: optical-redline <export_dir> <output_png> [cols]

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RectPt: Decodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midY: Double { y + height / 2.0 }
}

struct ElementBox: Decodable {
    let node_id: String
    let parent_node_id: String?
    let frame_pt: RectPt
    let swift_component_name: String?
    let rendered_text: String?
    let is_text_truncated: Bool?
    let font_size_pt: Double?
    let is_interactive: Bool?
}

struct ScreenBoxes: Decodable {
    let screen_site_id: String
    let logical_width_pt: Double
    let logical_height_pt: Double
    let elements: [ElementBox]
}

struct ManifestEntry: Decodable {
    let screen_site_id: String
    let state_id: String?
    let device_profile_id: String?
    let appearance: String?
    let dynamic_type_size: String?
    let scenario_id: String?
    let element_boxes_json_path: String
    let reference_png_path: String?
}

struct OpticalFinding {
    enum Severity: String { case error = "ERROR", warn = "WARN" }
    let severity: Severity
    let code: String
    let rect: RectPt
    let detail: String
    let fix: String
}

struct Rail {
    let x: Double
    let count: Int
}

struct ScreenAudit {
    let screenId: String
    let titleLine: String
    let subtitleLine: String
    let widthPt: Double
    let heightPt: Double
    let pngPath: URL
    let rails: [Rail]
    let findings: [OpticalFinding]
}

func formatDeviceTag(_ profileId: String?) -> String? {
    guard let raw = profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return nil
    }
    switch raw {
    case "iphone-17-pro": return "17 Pro"
    case "iphone-12-mini": return "12 mini"
    case "iphone-13-mini": return "13 mini"
    default: return raw
    }
}

func formatAppearanceTag(_ appearance: String?) -> String? {
    guard let raw = appearance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return nil
    }
    switch raw.lowercased() {
    case "light": return "Light"
    case "dark": return "Dark"
    default: return raw
    }
}

func formatDynamicTypeTag(_ dyn: String?) -> String? {
    guard let raw = dyn?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return nil
    }
    switch raw.lowercased() {
    case "default": return "100%"
    case "accessibility_large": return "AX1"
    default: return raw
    }
}

func buildTileHeaderLines(for entry: ManifestEntry) -> (title: String, subtitle: String, logId: String) {
    let site = entry.screen_site_id
    let state = (entry.state_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let lastSiteSegment = site.split(separator: ".").last.map(String.init) ?? site
    let title: String
    if !state.isEmpty && state != lastSiteSegment && state != site {
        title = "\(site) · \(state)"
    } else {
        title = site
    }

    var metaParts: [String] = []
    if let dev = formatDeviceTag(entry.device_profile_id) { metaParts.append(dev) }
    if let app = formatAppearanceTag(entry.appearance) { metaParts.append(app) }
    if let dyn = formatDynamicTypeTag(entry.dynamic_type_size) { metaParts.append(dyn) }
    let subtitle = metaParts.joined(separator: " · ")

    let logId = subtitle.isEmpty ? title : "\(title) [\(subtitle)]"
    return (title, subtitle, logId)
}

func overlapRect(_ a: RectPt, _ b: RectPt) -> RectPt? {
    let ox = max(a.x, b.x)
    let oy = max(a.y, b.y)
    let rx = min(a.maxX, b.maxX)
    let ry = min(a.maxY, b.maxY)
    if rx - ox > 0 && ry - oy > 0 {
        return RectPt(x: ox, y: oy, width: rx - ox, height: ry - oy)
    }
    return nil
}

func isNativeBarButtonChrome(_ componentName: String?) -> Bool {
    guard let name = componentName, !name.isEmpty else { return false }
    return name.contains("_UIButtonBarButton")
        || name.contains("_UIModernBarButton")
        || name.contains("UINavigationButton")
        || name.contains("_UIBackButtonContainerView")
        || name.contains("_UINavigationBarTitleControl")
        || name.contains("UIAccessibilityBackButtonElement")
        || name.contains("_UITabButton")
        || name.contains("UITabBar")
}

func isNativeFormOrSystemInputChrome(_ el: ElementBox) -> Bool {
    if isNativeBarButtonChrome(el.swift_component_name) { return true }
    let cls = el.swift_component_name ?? ""
    if cls.contains("UIKitTextField")
        || cls.contains("UITextField")
        || cls.contains("UISlider")
        || cls.contains("UISwitch")
        || cls.contains("UIDatePicker")
        || cls.contains("UIKitIconPreferringButton")
    {
        return true
    }
    let txt = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // Anonymous backing CALayers nested inside a native control inherit is_interactive from their parent.
    if txt.isEmpty && cls == "CALayer" && !(el.parent_node_id ?? "").isEmpty {
        return true
    }
    return false
}

func isNativeBackButtonInnerElement(_ el: ElementBox, allElements: [ElementBox]) -> Bool {
    let txt = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard txt == "Back", el.frame_pt.y < 105, el.frame_pt.x < 70 else { return false }
    return allElements.contains { other in
        (other.swift_component_name ?? "").contains("UIAccessibilityBackButtonElement")
            && overlapRect(other.frame_pt, el.frame_pt) != nil
    }
}

func auditScreen(_ entry: ManifestEntry, baseDir: URL) throws -> ScreenAudit {
    let boxData = try Data(contentsOf: baseDir.appendingPathComponent(entry.element_boxes_json_path))
    let screen = try JSONDecoder().decode(ScreenBoxes.self, from: boxData)
    let W = screen.logical_width_pt
    let H = screen.logical_height_pt
    var findings: [OpticalFinding] = []

    let tabBarRects: [RectPt] = screen.elements.compactMap { el in
        let cls = el.swift_component_name ?? ""
        if cls.contains("_UITabButton") || cls.contains("UITabBar") {
            return el.frame_pt
        }
        return nil
    }
    func isInsideNativeTabBar(_ rect: RectPt) -> Bool {
        for tr in tabBarRects {
            if rect.x >= tr.x - 2 && rect.y >= tr.y - 2 && rect.maxX <= tr.maxX + 2 && rect.maxY <= tr.maxY + 2 {
                return true
            }
        }
        return false
    }

    let rawTextBoxes = screen.elements.filter { el in
        let t = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && el.frame_pt.width > 2 && el.frame_pt.height > 2
            && el.frame_pt.y >= 0 && el.frame_pt.maxY <= H + 2 else { return false }
        if isNativeBarButtonChrome(el.swift_component_name) || isInsideNativeTabBar(el.frame_pt) {
            return false
        }
        return true
    }

    // SwiftUI synthesizes a combined interactive AccessibilityNode for multi-text Buttons
    // (e.g. "3, Today" enclosing child CGDrawingLayers "3" and "Today"). Exclude composite
    // container nodes from text-rail/overlap checks while keeping them for hit-target audits.
    let textBoxes = rawTextBoxes.filter { el in
        guard el.is_interactive == true, el.swift_component_name == "AccessibilityNode" else {
            return true
        }
        let combined = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let f = el.frame_pt
        let enclosedChildren = rawTextBoxes.filter { other in
            guard other.node_id != el.node_id, other.is_interactive != true else { return false }
            let ot = (other.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ot.isEmpty, ot != combined, combined.contains(ot) else { return false }
            let of = other.frame_pt
            return of.x >= f.x - 2 && of.y >= f.y - 2 && of.maxX <= f.maxX + 2 && of.maxY <= f.maxY + 2
        }
        return enclosedChildren.count < 2
    }

    // 1. Text truncation
    for tb in textBoxes {
        let txt = (tb.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if tb.is_text_truncated == true || txt.contains("…") {
            findings.append(OpticalFinding(
                severity: .error, code: "TEXT_TRUNCATED", rect: tb.frame_pt,
                detail: "\"\(txt)\" truncated at (\(Int(tb.frame_pt.x)),\(Int(tb.frame_pt.y)))",
                fix: "widen container, remove competing inline chip, or allow native toolbar pill sizing"
            ))
        }
    }

    // 2. Dominant leading vertical rails in content area (left half of screen, below status bar)
    let bodyTexts = textBoxes.filter { $0.frame_pt.y > 48 && $0.frame_pt.y < H - 80 && $0.frame_pt.x < W * 0.55 }
    var clusters: [(sum: Double, count: Int)] = []
    for tb in bodyTexts.sorted(by: { $0.frame_pt.x < $1.frame_pt.x }) {
        if let idx = clusters.firstIndex(where: { abs(($0.sum / Double($0.count)) - tb.frame_pt.x) <= 2.0 }) {
            clusters[idx].sum += tb.frame_pt.x
            clusters[idx].count += 1
        } else {
            clusters.append((tb.frame_pt.x, 1))
        }
    }
    let dominantRails = clusters
        .filter { $0.count >= 2 }
        .map { Rail(x: ($0.sum / Double($0.count)).rounded(), count: $0.count) }
        .sorted(by: { $0.x < $1.x })

    if dominantRails.count > 5 {
        let xs = dominantRails.map { "\(Int($0.x))pt(\($0.count))" }.joined(separator: ", ")
        findings.append(OpticalFinding(
            severity: .warn, code: "EXCESSIVE_RAILS",
            rect: RectPt(x: 8, y: 56, width: W - 16, height: H - 120),
            detail: "\(dominantRails.count) leading text rails [\(xs)] (aim for 2-4 clean axes)",
            fix: "align sibling rows to shared outer margin and fixed-width optical icon slot"
        ))
    }

    // Flag jittery rail drift (2.5pt .. 7.5pt off a strong rail of count >= 3)
    let strongRails = dominantRails.filter { $0.count >= 3 }
    for tb in bodyTexts where !isNativeBarButtonChrome(tb.swift_component_name) {
        if let nearest = strongRails.min(by: { abs($0.x - tb.frame_pt.x) < abs($1.x - tb.frame_pt.x) }) {
            let delta = abs(tb.frame_pt.x - nearest.x)
            if delta >= 2.5 && delta <= 7.5 {
                let txt = String((tb.rendered_text ?? "").prefix(28))
                findings.append(OpticalFinding(
                    severity: .warn, code: "RAIL_DRIFT", rect: tb.frame_pt,
                    detail: "\"\(txt)\" starts at x=\(Int(tb.frame_pt.x))pt (\(String(format: "%.1f", delta))pt off \(Int(nearest.x))pt rail)",
                    fix: "snap leading edge to \(Int(nearest.x))pt rail or use fixed-width icon slot / Label"
                ))
            }
        }
    }

    // 3. Leading icon alignment (both single-line optical centering AND multi-line first-line alignment)
    let iconBoxes = screen.elements.filter { el in
        let t = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let f = el.frame_pt
        return t.isEmpty && f.width >= 10 && f.width <= 44 && f.height >= 10 && f.height <= 44
            && abs(f.width - f.height) <= 12 && f.y > 54 && f.y < H - 80
    }
    for tb in bodyTexts {
        let fs = max(11.0, tb.font_size_pt ?? 15.0)
        let isMultiLine = tb.frame_pt.height >= fs * 2.1
        let targetMidY = isMultiLine ? (tb.frame_pt.y + fs * 0.65) : tb.frame_pt.midY
        for ic in iconBoxes {
            let hGap = tb.frame_pt.x - ic.frame_pt.maxX
            if hGap >= 1 && hGap <= 28 && ic.frame_pt.maxY >= tb.frame_pt.y - 4 && ic.frame_pt.y <= tb.frame_pt.maxY + 4 {
                let dy = abs(ic.frame_pt.midY - targetMidY)
                // An icon on the left of a stacked VStack of Texts belongs to the vertically closest line (line 1),
                // not a subtitle line below whose top edge merely passes near the icon's bottom.
                let belongsToCloserLine = bodyTexts.contains { other in
                    other.node_id != tb.node_id
                        && abs(other.frame_pt.x - tb.frame_pt.x) <= 4.0
                        && abs(ic.frame_pt.midY - other.frame_pt.midY) + 1.0 < dy
                }
                if belongsToCloserLine { continue }
                if isMultiLine && dy > 9.0 {
                    let txt = String((tb.rendered_text ?? "").prefix(26))
                    findings.append(OpticalFinding(
                        severity: .warn, code: "ICON_OFF_FIRST_LINE", rect: ic.frame_pt,
                        detail: "icon midY=\(Int(ic.frame_pt.midY))pt is \(Int(dy))pt off line 1 of \"\(txt)\" (midY=\(Int(targetMidY))pt)",
                        fix: "align leading icon to .firstTextBaseline or top of title instead of vertically centering on multi-line row"
                    ))
                    break
                } else if !isMultiLine && (dy > 4.5 || hGap > 22.0) {
                    let txt = String((tb.rendered_text ?? "").prefix(26))
                    findings.append(OpticalFinding(
                        severity: .warn, code: "ICON_TEXT_MISALIGNED", rect: ic.frame_pt,
                        detail: "icon beside \"\(txt)\" has dy=\(String(format: "%.1f", dy))pt, gap=\(String(format: "%.1f", hGap))pt",
                        fix: "use native Label or tight HStack(alignment: .center) spacing so icon and text align cleanly"
                    ))
                    break
                }
            }
        }
    }

    // 3b. Interactive hit target floor (< 44pt), excluding native iOS navigation bar and Form row sub-controls
    for el in screen.elements where el.is_interactive == true && !isNativeFormOrSystemInputChrome(el) && !isNativeBackButtonInnerElement(el, allElements: screen.elements) {
        let f = el.frame_pt
        if f.width > 1 && f.height > 1 && f.y >= 44 && f.maxY <= H + 2 {
            if f.width < 43.5 || f.height < 43.5 {
                let label = (el.rendered_text ?? el.swift_component_name ?? el.node_id)
                findings.append(OpticalFinding(
                    severity: .error, code: "SMALL_HIT_TARGET", rect: f,
                    detail: "interactive \"\(String(label.prefix(24)))\" is \(Int(f.width))x\(Int(f.height))pt (< 44pt Apple HIG floor)",
                    fix: "expand hit region to at least 44x44pt via .frame(minWidth: 44, minHeight: 44) or native toolbar/control chrome"
                ))
            }
        }
    }

    // 3c. Compact badge/pill text wrapping awkwardly across multiple lines (e.g., DE- / LAYED / 25M)
    for tb in bodyTexts where (tb.font_size_pt ?? 0) > 0 && !isNativeBarButtonChrome(tb.swift_component_name) {
        let txt = (tb.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fs = max(9.0, tb.font_size_pt ?? 13.0)
        if txt.count >= 4 && txt.count <= 16 && tb.frame_pt.width < 96 && tb.frame_pt.height > fs * 2.0 {
            findings.append(OpticalFinding(
                severity: .error, code: "WRAPPED_BADGE", rect: tb.frame_pt,
                detail: "compact label \"\(txt)\" wrapped into \(Int(tb.frame_pt.width))x\(Int(tb.frame_pt.height))pt box",
                fix: "apply .fixedSize(horizontal: true, vertical: false) or widen badge container"
            ))
        }
    }

    // 4. Horizontal dividers starting halfway under leading icons
    let dividers = screen.elements.filter { el in
        let t = (el.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let f = el.frame_pt
        return t.isEmpty && f.height > 0 && f.height <= 1.5 && f.width >= 120 && f.width < W - 4 && f.y > 60 && f.y < H - 60
    }
    for dv in dividers {
        let nearbyTexts = bodyTexts.filter { abs($0.frame_pt.maxY - dv.frame_pt.y) < 36 && $0.frame_pt.x > 40 }
        if let textRail = nearbyTexts.map({ $0.frame_pt.x }).min(), dv.frame_pt.x > 20 && abs(dv.frame_pt.x - textRail) > 8 {
            findings.append(OpticalFinding(
                severity: .warn, code: "DIVIDER_OFF_RAIL", rect: dv.frame_pt,
                detail: "divider starts at x=\(Int(dv.frame_pt.x))pt under icon column (text rail is \(Int(textRail))pt)",
                fix: "use native SwiftUI List separators or align divider to text rail (\(Int(textRail))pt)"
            ))
            break // one representative divider warning per screen
        }
    }

    // 5. Text overlap / floating chrome collision
    var reportedPairs = Set<String>()
    for i in 0..<textBoxes.count {
        for j in (i + 1)..<textBoxes.count {
            let a = textBoxes[i], b = textBoxes[j]
            let ta = (a.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tb = (b.rendered_text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if ta == tb { continue }
            if a.parent_node_id == b.node_id || b.parent_node_id == a.node_id { continue }
            if isNativeFormOrSystemInputChrome(a) || isNativeFormOrSystemInputChrome(b) { continue }
            if (isNativeBarButtonChrome(a.swift_component_name) || isNativeBackButtonInnerElement(a, allElements: screen.elements))
                && (isNativeBarButtonChrome(b.swift_component_name) || isNativeBackButtonInnerElement(b, allElements: screen.elements))
            {
                continue
            }
            if let ov = overlapRect(a.frame_pt, b.frame_pt), ov.width > 6 && ov.height > 6 {
                let key = "\(min(ta, tb))|\(max(ta, tb))"
                if reportedPairs.insert(key).inserted {
                    let isBar = a.frame_pt.y > H - 96 || b.frame_pt.y > H - 96
                    findings.append(OpticalFinding(
                        severity: .error,
                        code: isBar ? "BAR_OVERLAP" : "TEXT_OVERLAP",
                        rect: ov,
                        detail: "\"\(String(ta.prefix(20)))\" collides with \"\(String(tb.prefix(20)))\" (\(Int(ov.width))x\(Int(ov.height))pt)",
                        fix: isBar ? "add bottom safe-area inset or use native List/ScrollView inset behind floating TabView" : "separate sibling frames or increase container width"
                    ))
                }
            }
        }
    }

    let header = buildTileHeaderLines(for: entry)
    return ScreenAudit(
        screenId: header.logId,
        titleLine: header.title,
        subtitleLine: header.subtitle,
        widthPt: W,
        heightPt: H,
        pngPath: baseDir.appendingPathComponent(entry.reference_png_path ?? ""),
        rails: dominantRails,
        findings: findings
    )
}

func drawFittedHeaderText(_ text: String, in rect: NSRect, baseSize: CGFloat, minSize: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingMiddle
    var fontSize = baseSize
    var attrs: [NSAttributedString.Key: Any] = [:]
    while fontSize >= minSize {
        attrs = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let measured = (text as NSString).size(withAttributes: attrs)
        if measured.width <= rect.width {
            break
        }
        fontSize -= 0.5
    }
    (text as NSString).draw(in: rect, withAttributes: attrs)
}

func renderRedlineSheet(_ audits: [ScreenAudit], cols: Int, destPath: String) throws {
    guard !audits.isEmpty else { return }
    let effectiveCols = max(1, min(cols, audits.count))
    let tw: CGFloat = 340
    let ratio = CGFloat(audits[0].heightPt / max(1.0, audits[0].widthPt))
    let th = round(tw * ratio)
    let pad: CGFloat = 24
    let hdr: CGFloat = 58
    let ftr: CGFloat = 28
    let rows = (audits.count + effectiveCols - 1) / effectiveCols
    let W = CGFloat(effectiveCols) * tw + CGFloat(effectiveCols + 1) * pad
    let H = CGFloat(rows) * (th + hdr + ftr) + CGFloat(rows + 1) * pad

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx

    NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: W, height: H).fill()

    let titleColor = NSColor(calibratedRed: 0.94, green: 0.96, blue: 0.99, alpha: 1)
    let subtitleColor = NSColor(calibratedRed: 0.64, green: 0.70, blue: 0.80, alpha: 1)
    let tickAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.98, alpha: 0.95),
    ]

    for (idx, a) in audits.enumerated() {
        let r = idx / effectiveCols
        let c = idx % effectiveCols
        let x = pad + CGFloat(c) * (tw + pad)
        let topY = H - pad - CGFloat(r) * (th + hdr + ftr + pad)

        drawFittedHeaderText(
            a.titleLine,
            in: NSRect(x: x + 2, y: topY - 21, width: tw - 4, height: 20),
            baseSize: 13.5,
            minSize: 9.5,
            weight: .semibold,
            color: titleColor
        )
        if !a.subtitleLine.isEmpty {
            drawFittedHeaderText(
                a.subtitleLine,
                in: NSRect(x: x + 2, y: topY - 37, width: tw - 4, height: 15),
                baseSize: 10.5,
                minSize: 8.5,
                weight: .medium,
                color: subtitleColor
            )
        }
        let imgRect = NSRect(x: x, y: topY - hdr - th, width: tw, height: th)
        let scaleX = tw / CGFloat(max(1.0, a.widthPt))
        let scaleY = th / CGFloat(max(1.0, a.heightPt))

        // Draw screenshot inside rounded bezel
        let clipPath = NSBezierPath(roundedRect: imgRect, xRadius: 24, yRadius: 24)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        if let img = NSImage(contentsOf: a.pngPath) {
            img.draw(in: imgRect)
        }

        // Draw cyan vertical optical rails
        let railColor = NSColor(calibratedRed: 0.15, green: 0.82, blue: 0.98, alpha: 0.55)
        railColor.setStroke()
        for rail in a.rails {
            let rx = imgRect.minX + CGFloat(rail.x) * scaleX
            let line = NSBezierPath()
            line.move(to: NSPoint(x: rx, y: imgRect.minY + 12))
            line.line(to: NSPoint(x: rx, y: imgRect.maxY - 20))
            line.setLineDash([4, 3], count: 2, phase: 0)
            line.lineWidth = 1.0
            line.stroke()
        }

        // Draw magenta/red finding highlights
        for f in a.findings {
            let fx = imgRect.minX + CGFloat(f.rect.x) * scaleX
            let fy = imgRect.maxY - CGFloat(f.rect.maxY) * scaleY
            let fw = max(6, CGFloat(f.rect.width) * scaleX)
            let fh = max(6, CGFloat(f.rect.height) * scaleY)
            let box = NSRect(x: fx, y: fy, width: fw, height: fh)
            let strokeCol = f.severity == .error
                ? NSColor(calibratedRed: 1.0, green: 0.22, blue: 0.28, alpha: 0.95)
                : NSColor(calibratedRed: 1.0, green: 0.35, blue: 0.80, alpha: 0.90)
            strokeCol.withAlphaComponent(0.18).setFill()
            box.fill()
            strokeCol.setStroke()
            let bp = NSBezierPath(rect: box)
            bp.lineWidth = 1.6
            bp.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Rail ruler labels just above phone frame
        for rail in a.rails.prefix(5) {
            let rx = imgRect.minX + CGFloat(rail.x) * scaleX
            ("\(Int(rail.x))" as NSString).draw(at: NSPoint(x: rx - 6, y: imgRect.maxY + 4), withAttributes: tickAttrs)
        }

        NSColor(calibratedWhite: 1.0, alpha: 0.18).setStroke()
        clipPath.lineWidth = 1.2
        clipPath.stroke()

        // Footer summary badge
        let errs = a.findings.filter { $0.severity == .error }.count
        let warns = a.findings.filter { $0.severity == .warn }.count
        let statusText = errs == 0 && warns == 0
            ? "CLEAN · \(a.rails.count) rails"
            : "\(errs) err, \(warns) warn · \(a.rails.count) rails"
        let statusCol = errs > 0
            ? NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.45, alpha: 1)
            : (warns > 0 ? NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.32, alpha: 1) : NSColor(calibratedRed: 0.35, green: 0.90, blue: 0.56, alpha: 1))
        let ftrAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: statusCol,
        ]
        (statusText as NSString).draw(in: NSRect(x: x + 4, y: imgRect.minY - 22, width: tw - 8, height: 18), withAttributes: ftrAttrs)
    }

    NSGraphicsContext.restoreGraphicsState()
    if let cgImg = rep.cgImage,
       let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: destPath) as CFURL, UTType.png.identifier as CFString, 1, nil)
    {
        // Fast PNG filter (NONE = 0x08) cuts contact-sheet encode time ~4x while remaining lossless PNG.
        let opts: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGCompressionFilter: 0x08,
            ],
        ]
        CGImageDestinationAddImage(dest, cgImg, opts as CFDictionary)
        if !CGImageDestinationFinalize(dest) {
            let png = rep.representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: destPath))
        }
    } else {
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: destPath))
    }
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("usage: optical-redline <export_dir> <output_png> [cols]\n", stderr)
    exit(2)
}
let exportDir = URL(fileURLWithPath: args[1])
let outPng = args[2]
let cols = args.count >= 4 ? (Int(args[3]) ?? 4) : 4

let manifestData = try Data(contentsOf: exportDir.appendingPathComponent("render_manifest.json"))
let manifest = try JSONDecoder().decode([ManifestEntry].self, from: manifestData)

var audits: [ScreenAudit] = []
var totalErrors = 0
var totalWarns = 0
var skippedNoPng = 0
let fm = FileManager.default
for entry in manifest {
    guard let refPng = entry.reference_png_path, !refPng.isEmpty else {
        skippedNoPng += 1
        continue
    }
    let pngUrl = exportDir.appendingPathComponent(refPng)
    guard fm.fileExists(atPath: pngUrl.path) else {
        skippedNoPng += 1
        continue
    }
    let a = try auditScreen(entry, baseDir: exportDir)
    audits.append(a)
    let railList = a.rails.map { "\(Int($0.x))pt(\($0.count))" }.joined(separator: ", ")
    print("SCREEN \(a.screenId): rails=[\(railList)] findings=\(a.findings.count)")
    for f in a.findings {
        if f.severity == .error { totalErrors += 1 } else { totalWarns += 1 }
        print("  [\(f.severity.rawValue)] \(f.code): \(f.detail) -> \(f.fix)")
    }
}
try renderRedlineSheet(audits, cols: cols, destPath: outPng)
print("OPTICAL REDLINE COMPLETE: \(audits.count) screens (\(skippedNoPng) variants without reference PNG skipped), \(totalErrors) errors, \(totalWarns) warnings -> \(outPng)")
if totalErrors > 0 {
    fputs("error[E_OPTICAL_REDLINE]: optical audit failed with \(totalErrors) error(s) across \(audits.count) screen(s); inspect layout.txt and \(outPng)\n", stderr)
    exit(1)
}
