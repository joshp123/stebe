
import Foundation
import ObjectiveC
import UIKit

/// Overrides Mac Catalyst's macOS-resolved semantic UIColors with authentic iOS 27
/// Light and Dark system colour tables, and overrides `UIScreen.scale` / `nativeScale`
/// to match the target iPhone profile (3.0 for 3x devices, 2.0 for 2x devices).
public enum IphoneSystemColourPalette {
    private nonisolated(unsafe) static var hasInstalledColourSwizzle = false
    private nonisolated(unsafe) static var hasInstalledScreenScaleSwizzle = false

    /// Active pixel scale returned by `UIScreen.scale` and `UIScreen.nativeScale`.
    /// Update this before mounting a view for a 2x or 3x device profile.
    public nonisolated(unsafe) static var activeDisplayScale: CGFloat = 3.0

    private static func srgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1.0) -> UIColor {
        UIColor(red: red / 255.0, green: green / 255.0, blue: blue / 255.0, alpha: alpha)
    }

    /// Full iOS 27 Light and Dark semantic colour palette keyed by UIKit's internal `_systemColorName`.
    private static let semanticColourTable: [String: (light: UIColor, dark: UIColor)] = [
        // Labels
        "labelColor": (srgb(0, 0, 0), srgb(255, 255, 255)),
        "secondaryLabelColor": (srgb(60, 60, 67, 0.60), srgb(235, 235, 245, 0.60)),
        "tertiaryLabelColor": (srgb(60, 60, 67, 0.30), srgb(235, 235, 245, 0.30)),
        "quaternaryLabelColor": (srgb(60, 60, 67, 0.18), srgb(235, 235, 245, 0.16)),
        "placeholderTextColor": (srgb(60, 60, 67, 0.30), srgb(235, 235, 245, 0.30)),

        // Separators
        "separatorColor": (srgb(0, 0, 0, 0.09), srgb(255, 255, 255, 0.12)),
        "opaqueSeparatorColor": (srgb(198, 198, 200), srgb(56, 56, 58)),

        // Standard and grouped backgrounds (including UIKit internal table* system color aliases)
        "systemBackgroundColor": (srgb(255, 255, 255), srgb(0, 0, 0)),
        "secondarySystemBackgroundColor": (srgb(242, 242, 247), srgb(28, 28, 30)),
        "tertiarySystemBackgroundColor": (srgb(255, 255, 255), srgb(44, 44, 46)),
        "systemGroupedBackgroundColor": (srgb(242, 242, 247), srgb(0, 0, 0)),
        "secondarySystemGroupedBackgroundColor": (srgb(255, 255, 255), srgb(28, 28, 30)),
        "tertiarySystemGroupedBackgroundColor": (srgb(242, 242, 247), srgb(44, 44, 46)),
        "tableBackgroundColor": (srgb(242, 242, 247), srgb(0, 0, 0)),
        "tableCellGroupedBackgroundColor": (srgb(255, 255, 255), srgb(28, 28, 30)),
        "tableCellPlainBackgroundColor": (srgb(255, 255, 255), srgb(0, 0, 0)),

        // Fills
        "systemFillColor": (srgb(120, 120, 128, 0.20), srgb(120, 120, 128, 0.36)),
        "secondarySystemFillColor": (srgb(120, 120, 128, 0.16), srgb(120, 120, 128, 0.32)),
        "tertiarySystemFillColor": (srgb(118, 118, 128, 0.12), srgb(118, 118, 128, 0.24)),
        "quaternarySystemFillColor": (srgb(116, 116, 128, 0.08), srgb(118, 118, 128, 0.18)),

        // Semantic system tints (iOS 27 measured values)
        "systemBlueColor": (srgb(0, 136, 255), srgb(0, 145, 255)),
        "linkColor": (srgb(0, 136, 255), srgb(0, 145, 255)),
        "systemGreenColor": (srgb(52, 199, 89), srgb(48, 209, 88)),
        "systemRedColor": (srgb(255, 59, 48), srgb(255, 69, 58)),
        "systemOrangeColor": (srgb(255, 149, 0), srgb(255, 159, 10)),
        "systemYellowColor": (srgb(255, 204, 0), srgb(255, 214, 10)),
        "systemIndigoColor": (srgb(88, 86, 214), srgb(94, 92, 230)),
        "systemPurpleColor": (srgb(175, 82, 222), srgb(191, 90, 242)),
        "systemPinkColor": (srgb(255, 45, 85), srgb(255, 55, 95)),
        "systemTealColor": (srgb(48, 176, 199), srgb(64, 200, 224)),
        "systemCyanColor": (srgb(50, 173, 230), srgb(100, 210, 255)),
        "systemMintColor": (srgb(0, 199, 190), srgb(99, 230, 226)),
        "systemBrownColor": (srgb(162, 132, 94), srgb(172, 142, 104)),

        // System greys
        "systemGrayColor": (srgb(142, 142, 147), srgb(142, 142, 147)),
        "systemGray2Color": (srgb(174, 174, 178), srgb(99, 99, 102)),
        "systemGray3Color": (srgb(199, 199, 204), srgb(72, 72, 74)),
        "systemGray4Color": (srgb(209, 209, 214), srgb(58, 58, 60)),
        "systemGray5Color": (srgb(229, 229, 234), srgb(44, 44, 46)),
        "systemGray6Color": (srgb(242, 242, 247), srgb(28, 28, 30)),
    ]

    /// Installs both the iOS 27 semantic colour swizzle and the dynamic UIScreen scale override.
    public static func install(displayScale: CGFloat = 3.0) {
        activeDisplayScale = displayScale
        installSemanticColourSwizzle()
        installDisplayScaleSwizzle()
    }

    public static func installSemanticColourSwizzle() {
        guard !hasInstalledColourSwizzle else { return }
        hasInstalledColourSwizzle = true

        let resolveSelector = NSSelectorFromString("_resolvedColorWithTraitCollection:")
        typealias ResolveFunction = @convention(c) (AnyObject, Selector, UITraitCollection) -> UIColor

        let dynamicColourClasses = [
            "UIDynamicCatalogSystemColor",
            "UIDynamicSystemColor",
            "UIMacSystemColor",
        ]

        for className in dynamicColourClasses {
            guard let targetClass = NSClassFromString(className),
                  let method = class_getInstanceMethod(targetClass, resolveSelector)
            else {
                continue
            }

            let originalImpl = unsafeBitCast(method_getImplementation(method), to: ResolveFunction.self)
            let replacementBlock: @convention(block) (AnyObject, UITraitCollection) -> UIColor = { receiver, traitCollection in
                if let systemName = receiver.value(forKey: "_systemColorName") as? String,
                   let pair = semanticColourTable[systemName]
                {
                    return traitCollection.userInterfaceStyle == .dark ? pair.dark : pair.light
                }
                return originalImpl(receiver, resolveSelector, traitCollection)
            }
            method_setImplementation(method, imp_implementationWithBlock(replacementBlock))
        }
    }

    public static func installDisplayScaleSwizzle() {
        guard !hasInstalledScreenScaleSwizzle else { return }
        hasInstalledScreenScaleSwizzle = true

        let scaleBlock: @convention(block) (AnyObject) -> CGFloat = { _ in
            IphoneSystemColourPalette.activeDisplayScale
        }
        let scaleImp = imp_implementationWithBlock(scaleBlock)

        for selectorName in ["scale", "nativeScale"] {
            if let method = class_getInstanceMethod(UIScreen.self, NSSelectorFromString(selectorName)) {
                method_setImplementation(method, scaleImp)
            }
        }
    }
}
