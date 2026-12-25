// Zero-wrapper SwiftSyntax AST extractor and compile-time staged instrumenter for Stebe Primitives 1 & 2.
// Links against Xcode's host SwiftSyntax + SwiftParser libraries (zero regex parsing).
// Works on untouched, idiomatic SwiftUI source trees across one or more directories:
//   - Discovers every SwiftUI View struct, `@main App` struct (and root `.preferredColorScheme`), and `#Preview`
//   - Extracts static presentation edges (TabView, NavigationLink, navigationDestination, sheet, popover, fullScreenCover)
//   - Extracts every conditional `@ViewBuilder` `if` / `switch` branch for exact compile-time coverage denominators
//   - Extracts unverified interactive constructs (swipeActions, DragGesture, UIViewRepresentable, AnyView)
//   - Extracts copy definitions (Copy catalogues + UI literals), design tokens, and domain/model symbols
//   - Optionally instruments a staged source copy (`--instrument-src` / `--instrument-dst`) with zero-size
//     `_StebeProbe.view(...)`, `_StebeProbe.branch(...)`, and `@MainActor _StebeProbe.action(...)` call-site wrappers.

import Foundation
import SwiftParser
import SwiftSyntax

// MARK: - Output JSON Contract

struct AstSourceLocation: Codable {
    let relativeFilePath: String
    let startLine: Int
    let startColumn: Int
    let endLine: Int
    let endColumn: Int
}

struct AstStaticPresentation: Codable {
    let kind: String // "tab" | "push" | "sheet" | "popover" | "full_screen_cover"
    let targetViewTypeName: String
    let labelExpr: String
    let location: AstSourceLocation
}

struct AstUnverifiedConstruct: Codable {
    let kind: String // "unopened_menu" | "swipe_actions" | "custom_gesture" | "uikit_representable" | "unresolved_dynamic_view"
    let label: String
    let reason: String
    let location: AstSourceLocation
}

struct AstViewBranchRecord: Codable {
    let branchId: String // e.g. "Sources/Screens/HomeScreen.swift:18:if.then"
    let enclosingViewType: String
    let branchKind: String // "if_then" | "if_else" | "switch_case"
    let conditionSummary: String
    let location: AstSourceLocation
}

struct AstPreviewRecord: Codable {
    let previewId: String
    let title: String
    let location: AstSourceLocation
}

struct AstCopyDefinition: Codable {
    let symbol: String
    let previewText: String
    let location: AstSourceLocation
}

struct AstDesignTokenRecord: Codable {
    let axis: String
    let tokenName: String
    let location: AstSourceLocation
}

struct AstGeneralSymbolRecord: Codable {
    let symbolName: String
    let symbolKind: String // "struct" | "class" | "enum" | "protocol" | "function" | "property"
    let referencedIdentifiers: [String]
    let location: AstSourceLocation
}

struct AstViewDeclaration: Codable {
    let typeName: String
    let classification: String // "root_container" | "screen_or_sheet" | "reusable_component"
    let location: AstSourceLocation
    let referencedTypeNames: [String]
    let referencedIdentifiers: [String]
    let directCopySymbols: [String]
    let directUiStringLiterals: [String]
    let directDesignTokens: [String]
    let staticPresentations: [AstStaticPresentation]
    let unverifiedConstructs: [AstUnverifiedConstruct]
    let viewBranches: [AstViewBranchRecord]
    let hasNavigationTitle: Bool
    let usesTabView: Bool
    let usesNavigationStack: Bool
    let transitiveComponents: [String]
    let transitiveCopySymbols: [String]
    let transitiveDesignTokens: [String]
    let unresolvedSymbolReferences: [String]
}

struct SwiftSyntaxAnalysisReport: Codable {
    let schemaVersion: Int
    let scannedDirectories: [String]
    let sourceTreeHash: String
    let analyzedFileCount: Int
    let appStructName: String
    let lockedColorScheme: String // "" | "light" | "dark"
    let discoveredPreviews: [AstPreviewRecord]
    let views: [AstViewDeclaration]
    let branches: [AstViewBranchRecord]
    let copyDefinitions: [AstCopyDefinition]
    let designTokens: [AstDesignTokenRecord]
    let generalSymbols: [AstGeneralSymbolRecord]
}

// MARK: - Well-Known Apple Framework Types

let knownAppleTypes: Set<String> = [
    "View", "App", "Scene", "WindowGroup", "ViewModifier", "ButtonStyle", "PrimitiveButtonStyle",
    "Text", "Button", "Label", "Image", "AsyncImage", "Link", "NavigationLink", "NavigationStack",
    "NavigationSplitView", "TabView", "Tab", "List", "Form", "Section", "ScrollView", "ScrollViewReader",
    "VStack", "HStack", "ZStack", "LazyVStack", "LazyHStack", "LazyVGrid", "LazyHGrid", "Grid", "GridRow",
    "GridItem", "Spacer", "Divider", "Group", "ForEach", "EmptyView", "AnyView", "TupleView",
    "GeometryReader", "ViewThatFits", "TimelineView", "Canvas", "TimelineSchedule",
    "Picker", "DatePicker", "ColorPicker", "Toggle", "Slider", "Stepper", "TextField", "SecureField", "TextEditor",
    "Menu", "ProgressView", "Gauge", "ShareLink", "ContentUnavailableView",
    "Color", "Font", "LinearGradient", "RadialGradient", "AngularGradient", "EllipticalGradient", "Gradient",
    "Rectangle", "RoundedRectangle", "Capsule", "Circle", "Ellipse", "Path", "ContainerRelativeShape",
    "EdgeInsets", "Alignment", "HorizontalAlignment", "VerticalAlignment", "UnitPoint", "Angle",
    "CGFloat", "CGSize", "CGPoint", "CGRect", "CGVector", "CGImage", "CGColor",
    "Binding", "State", "Bindable", "Environment", "EnvironmentValues", "EnvironmentKey", "AppStorage", "SceneStorage",
    "FocusState", "Namespace", "GestureState", "ObservedObject", "StateObject", "Published",
    "DragGesture", "TapGesture", "LongPressGesture", "MagnifyGesture", "RotateGesture",
    "Animation", "AnyTransition", "Transaction", "ContentTransition", "SensoryFeedback",
    "String", "Substring", "Character", "Int", "Int64", "Int32", "UInt", "UInt64", "UInt32", "UInt8",
    "Double", "Float", "Bool", "Array", "Dictionary", "Set", "Optional", "Result", "Never", "Void",
    "Date", "TimeInterval", "Calendar", "Locale", "TimeZone", "UUID", "URL", "Data", "Bundle", "UserDefaults",
    "FileManager", "ProcessInfo", "NotificationCenter", "Notification", "Task", "MainActor", "DispatchQueue",
    "NSObject", "NSCache", "NSString", "UIImage", "NSImage", "UIColor", "NSColor", "UIView", "UIViewController",
    "UIScreen", "UIWindow", "UIApplication", "UIFont", "LocalizedStringKey", "AttributedString",
    "RoundedCornerStyle", "Axis", "Visibility", "ToolbarItem", "ToolbarItemGroup", "SearchFieldPlacement",
    "PresentationDetent", "SubmitLabel", "KeyboardType", "TextInputAutocapitalization", "ColorScheme",
    "DynamicTypeSize", "AccessibilityTraits", "ImageRenderer", "GraphicsContext", "TextAttribute", "TextRenderer",
    "Equatable", "Hashable", "Codable", "Encodable", "Decodable", "Identifiable", "CaseIterable", "Sendable",
    "Comparable", "CustomStringConvertible", "Error", "CocoaError", "JSONEncoder", "JSONDecoder",
]

let nonViewBuilderClosureCallees: Set<String> = [
    "filter", "map", "compactMap", "flatMap", "reduce", "contains", "allSatisfy", "first", "last", "sorted",
    "sort", "forEach", "prefix", "drop", "task", "onAppear", "onDisappear", "onChange", "onReceive",
    "sensoryFeedback", "Canvas", "Binding", "withAnimation", "async", "asyncAfter", "detached",
    "animation", "accessibilityAction", "onSubmit", "onTapGesture", "alert", "confirmationDialog",
]

func isDirectViewBuilderStatement(_ node: some SyntaxProtocol) -> Bool {
    var topNode: Syntax = Syntax(node)
    while let parentIf = topNode.parent?.as(IfExprSyntax.self),
          case let .ifExpr(elseIf) = parentIf.elseBody,
          elseIf.id == topNode.id
    {
        topNode = Syntax(parentIf)
    }
    let maybeItem = topNode.parent?.as(CodeBlockItemSyntax.self)
        ?? topNode.parent?.as(ExpressionStmtSyntax.self)?.parent?.as(CodeBlockItemSyntax.self)
    guard let parentItem = maybeItem,
          let list = parentItem.parent?.as(CodeBlockItemListSyntax.self)
    else {
        return false
    }
    var cur: Syntax? = Syntax(list)
    while let c = cur {
        if c.is(InitializerClauseSyntax.self) || c.is(ReturnStmtSyntax.self) {
            return false
        }
        if let varDecl = c.as(VariableDeclSyntax.self) {
            return isViewBuilderVariableDecl(varDecl)
        }
        if let fnDecl = c.as(FunctionDeclSyntax.self) {
            return isViewBuilderFunctionDecl(fnDecl)
        }
        if let closure = c.as(ClosureExprSyntax.self) {
            if let call = closure.parent?.as(FunctionCallExprSyntax.self) {
                let base = extractCalleeBase(call.calledExpression)
                if nonViewBuilderClosureCallees.contains(base) || base == "Button" {
                    return false
                }
            } else if let extra = closure.parent?.as(MultipleTrailingClosureElementSyntax.self),
                      let call = extra.parent?.parent?.as(FunctionCallExprSyntax.self)
            {
                let base = extractCalleeBase(call.calledExpression)
                if nonViewBuilderClosureCallees.contains(base) {
                    return false
                }
            } else if let arg = closure.parent?.as(LabeledExprSyntax.self) {
                let lbl = arg.label?.text ?? ""
                if lbl == "action" || lbl == "perform" || lbl == "get" || lbl == "set" {
                    return false
                }
            }
        }
        cur = c.parent
    }
    return false
}

func isViewBuilderVariableDecl(_ node: VariableDeclSyntax) -> Bool {
    let hasVBAttr = node.attributes.contains { attr in
        attr.trimmedDescription == "@ViewBuilder" || attr.trimmedDescription.hasSuffix(".ViewBuilder")
    }
    for binding in node.bindings {
        let name = binding.pattern.trimmedDescription
        let typeText = binding.typeAnnotation?.type.trimmedDescription ?? ""
        if name == "body" && typeText.contains("some View") {
            return true
        }
        if hasVBAttr && typeText.contains("View") {
            return true
        }
    }
    return false
}

func isViewBuilderFunctionDecl(_ node: FunctionDeclSyntax) -> Bool {
    let hasVBAttr = node.attributes.contains { attr in
        attr.trimmedDescription == "@ViewBuilder" || attr.trimmedDescription.hasSuffix(".ViewBuilder")
    }
    let retText = node.signature.returnClause?.type.trimmedDescription ?? ""
    return hasVBAttr && retText.contains("View")
}

func extractCalleeBase(_ expr: ExprSyntax) -> String {
    if let decl = expr.as(DeclReferenceExprSyntax.self) { return decl.baseName.text }
    if let mem = expr.as(MemberAccessExprSyntax.self) { return mem.declName.baseName.text }
    if let gen = expr.as(GenericSpecializationExprSyntax.self) { return extractCalleeBase(gen.expression) }
    return expr.trimmedDescription
}

func summarizeCondition(_ text: String) -> String {
    let flat = text
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    if flat.count > 72 {
        return String(flat.prefix(70)) + "…"
    }
    return flat
}

// MARK: - AST File Visitor

final class SwiftFileAstVisitor: SyntaxVisitor {
    let displayPath: String
    let converter: SourceLocationConverter

    var appStructName: String = ""
    var lockedColorScheme: String = ""
    var discoveredPreviews: [AstPreviewRecord] = []
    var views: [RawViewScope] = []
    var branches: [AstViewBranchRecord] = []
    var copyDefinitions: [AstCopyDefinition] = []
    var designTokens: [AstDesignTokenRecord] = []
    var generalSymbols: [AstGeneralSymbolRecord] = []

    struct RawViewScope {
        let typeName: String
        let location: AstSourceLocation
        var conformsToRepresentable: Bool = false
        var referencedTypes: Set<String> = []
        var referencedIdentifiers: Set<String> = []
        var directCopySymbols: Set<String> = []
        var directUiLiterals: [String] = []
        var directDesignTokens: Set<String> = []
        var staticPresentations: [AstStaticPresentation] = []
        var unverifiedConstructs: [AstUnverifiedConstruct] = []
        var viewBranches: [AstViewBranchRecord] = []
        var hasNavigationTitle: Bool = false
        var usesTabView: Bool = false
        var usesNavigationStack: Bool = false
    }

    private var viewStack: [RawViewScope] = []
    private var insideAppStructDepth = 0
    private var enclosingTypeStack: [String] = []
    private var insideCopyNamespaceDepth = 0
    private var insideTokenNamespaceDepth = 0
    private var activeSymbolRefsStack: [Set<String>] = []

    init(displayPath: String, converter: SourceLocationConverter) {
        self.displayPath = displayPath
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    private func location(for node: some SyntaxProtocol) -> AstSourceLocation {
        let s = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let e = converter.location(for: node.endPositionBeforeTrailingTrivia)
        return AstSourceLocation(
            relativeFilePath: displayPath,
            startLine: s.line,
            startColumn: s.column,
            endLine: e.line,
            endColumn: e.column
        )
    }

    private func isCopyTypeName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("copy") || displayPath.lowercased().contains("/copy/") || displayPath.lowercased().contains("/strings/")
    }

    private func isTokenTypeName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "color" || lower == "font" || lower == "space" || lower == "spacing"
            || lower == "radius" || lower == "corner" || lower == "size" || lower == "motion"
            || lower.contains("token") || lower.contains("palette") || lower.contains("colour")
    }

    // MARK: Struct / Class / Enum / Extension / Macro Declarations

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = node.name.text
        enclosingTypeStack.append(name)
        activeSymbolRefsStack.append([])

        if isCopyTypeName(name) { insideCopyNamespaceDepth += 1 }
        if isTokenTypeName(name) { insideTokenNamespaceDepth += 1 }

        let inherited = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        let isApp = inherited.contains(where: { $0 == "App" || $0.hasSuffix(".App") })
        if isApp {
            let hasMain = node.attributes.contains { $0.trimmedDescription == "@main" }
            if hasMain || appStructName.isEmpty {
                appStructName = name
            }
            insideAppStructDepth += 1
        }

        let isRepresentable = inherited.contains(where: {
            $0.contains("UIViewRepresentable") || $0.contains("UIViewControllerRepresentable")
        })
        let isView = isRepresentable || inherited.contains(where: { $0 == "View" || $0.hasSuffix(".View") })

        if isView {
            var scope = RawViewScope(typeName: name, location: location(for: node))
            scope.conformsToRepresentable = isRepresentable
            if isRepresentable {
                scope.unverifiedConstructs.append(
                    AstUnverifiedConstruct(
                        kind: "uikit_representable",
                        label: name,
                        reason: "UIKit representable wrapper '\(name)' manages imperative UIView state outside SwiftUI's declarative tree.",
                        location: location(for: node)
                    )
                )
            }
            for member in node.memberBlock.members {
                if let varDecl = member.decl.as(VariableDeclSyntax.self), varDecl.bindings.allSatisfy({ $0.accessorBlock == nil }) {
                    for binding in varDecl.bindings {
                        if let typeAnn = binding.typeAnnotation?.type.trimmedDescription,
                           typeAnn.contains("->") && typeAnn.contains("AnyView")
                        {
                            let propName = binding.pattern.trimmedDescription
                            scope.unverifiedConstructs.append(
                                AstUnverifiedConstruct(
                                    kind: "unresolved_dynamic_view",
                                    label: "\(name).\(propName)",
                                    reason: "Type-erased AnyView closure '\(propName)' hides target view types from static AST analysis.",
                                    location: location(for: binding)
                                )
                            )
                        }
                    }
                }
            }
            viewStack.append(scope)
        }
        return .visitChildren
    }

    override func visitPost(_ node: StructDeclSyntax) {
        let name = node.name.text
        let inherited = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        if inherited.contains(where: { $0 == "App" || $0.hasSuffix(".App") }) {
            insideAppStructDepth -= 1
        }

        let refs = activeSymbolRefsStack.popLast() ?? []
        let fullSym = enclosingTypeStack.joined(separator: ".")
        generalSymbols.append(
            AstGeneralSymbolRecord(
                symbolName: fullSym,
                symbolKind: "struct",
                referencedIdentifiers: Array(refs).sorted(),
                location: location(for: node)
            )
        )
        if let top = viewStack.last, top.typeName == name {
            views.append(viewStack.removeLast())
        }
        if isCopyTypeName(name) { insideCopyNamespaceDepth -= 1 }
        if isTokenTypeName(name) { insideTokenNamespaceDepth -= 1 }
        _ = enclosingTypeStack.popLast()
    }

    override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.macroName.text == "Preview" {
            let loc = location(for: node)
            let title = node.arguments.first.flatMap { plainStringLiteral($0.expression) }
                ?? "Preview (\(URL(fileURLWithPath: displayPath).deletingPathExtension().lastPathComponent):\(loc.startLine))"
            let pid = "preview-\(discoveredPreviews.count + 1)-\(loc.startLine)"
            discoveredPreviews.append(AstPreviewRecord(previewId: pid, title: title, location: loc))
        }
        return .visitChildren
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        enclosingTypeStack.append(node.name.text)
        activeSymbolRefsStack.append([])
        return .visitChildren
    }

    override func visitPost(_ node: ClassDeclSyntax) {
        let refs = activeSymbolRefsStack.popLast() ?? []
        generalSymbols.append(
            AstGeneralSymbolRecord(
                symbolName: enclosingTypeStack.joined(separator: "."),
                symbolKind: "class",
                referencedIdentifiers: Array(refs).sorted(),
                location: location(for: node)
            )
        )
        _ = enclosingTypeStack.popLast()
    }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = node.name.text
        enclosingTypeStack.append(name)
        activeSymbolRefsStack.append([])
        if isCopyTypeName(name) { insideCopyNamespaceDepth += 1 }
        if isTokenTypeName(name) { insideTokenNamespaceDepth += 1 }
        return .visitChildren
    }

    override func visitPost(_ node: EnumDeclSyntax) {
        let name = node.name.text
        let refs = activeSymbolRefsStack.popLast() ?? []
        generalSymbols.append(
            AstGeneralSymbolRecord(
                symbolName: enclosingTypeStack.joined(separator: "."),
                symbolKind: "enum",
                referencedIdentifiers: Array(refs).sorted(),
                location: location(for: node)
            )
        )
        if isCopyTypeName(name) { insideCopyNamespaceDepth -= 1 }
        if isTokenTypeName(name) { insideTokenNamespaceDepth -= 1 }
        _ = enclosingTypeStack.popLast()
    }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        let extName = node.extendedType.trimmedDescription
        enclosingTypeStack.append(extName)
        if isCopyTypeName(extName) { insideCopyNamespaceDepth += 1 }
        if isTokenTypeName(extName) { insideTokenNamespaceDepth += 1 }
        return .visitChildren
    }

    override func visitPost(_ node: ExtensionDeclSyntax) {
        let extName = node.extendedType.trimmedDescription
        if isCopyTypeName(extName) { insideCopyNamespaceDepth -= 1 }
        if isTokenTypeName(extName) { insideTokenNamespaceDepth -= 1 }
        _ = enclosingTypeStack.popLast()
    }

    // MARK: Conditional `@ViewBuilder` Branch Extraction

    override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
        guard !viewStack.isEmpty, isDirectViewBuilderStatement(node) else {
            return .visitChildren
        }
        let viewName = viewStack[viewStack.count - 1].typeName
        let loc = location(for: node)
        let cond = summarizeCondition(node.conditions.trimmedDescription)
        let thenRec = AstViewBranchRecord(
            branchId: "\(displayPath):\(loc.startLine):if.then",
            enclosingViewType: viewName,
            branchKind: "if_then",
            conditionSummary: cond,
            location: loc
        )
        viewStack[viewStack.count - 1].viewBranches.append(thenRec)
        branches.append(thenRec)

        if let elseBody = node.elseBody, elseBody.is(CodeBlockSyntax.self) {
            let elseLoc = location(for: elseBody)
            let elseRec = AstViewBranchRecord(
                branchId: "\(displayPath):\(elseLoc.startLine):if.else",
                enclosingViewType: viewName,
                branchKind: "if_else",
                conditionSummary: "else (\(cond))",
                location: elseLoc
            )
            viewStack[viewStack.count - 1].viewBranches.append(elseRec)
            branches.append(elseRec)
        }
        return .visitChildren
    }

    override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
        guard !viewStack.isEmpty, isDirectViewBuilderStatement(node) else {
            return .visitChildren
        }
        let viewName = viewStack[viewStack.count - 1].typeName
        let subject = summarizeCondition(node.subject.trimmedDescription)
        var caseIdx = 0
        for elem in node.cases {
            if let sc = elem.as(SwitchCaseSyntax.self) {
                let cLoc = location(for: sc)
                let labelDesc = summarizeCondition(sc.label.trimmedDescription)
                let rec = AstViewBranchRecord(
                    branchId: "\(displayPath):\(cLoc.startLine):switch.\(caseIdx)",
                    enclosingViewType: viewName,
                    branchKind: "switch_case",
                    conditionSummary: "\(subject) -> \(labelDesc)",
                    location: cLoc
                )
                viewStack[viewStack.count - 1].viewBranches.append(rec)
                branches.append(rec)
                caseIdx += 1
            }
        }
        return .visitChildren
    }

    // MARK: Variable & Function Declarations

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let isStatic = node.modifiers.contains(where: { $0.name.text == "static" })
        if isStatic && insideCopyNamespaceDepth > 0 {
            for binding in node.bindings {
                guard let ident = binding.pattern.as(IdentifierPatternSyntax.self) else { continue }
                let fullSym = (enclosingTypeStack + [ident.identifier.text]).joined(separator: ".")
                if let strLit = firstStringLiteral(in: Syntax(binding)) {
                    copyDefinitions.append(
                        AstCopyDefinition(symbol: fullSym, previewText: strLit, location: location(for: binding))
                    )
                }
            }
        } else if isStatic && insideTokenNamespaceDepth > 0 && viewStack.isEmpty {
            let axis = inferTokenAxis(enclosingTypes: enclosingTypeStack)
            for binding in node.bindings {
                guard let ident = binding.pattern.as(IdentifierPatternSyntax.self) else { continue }
                let fullName = (enclosingTypeStack + [ident.identifier.text]).joined(separator: ".")
                designTokens.append(
                    AstDesignTokenRecord(axis: axis, tokenName: fullName, location: location(for: binding))
                )
            }
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let isStatic = node.modifiers.contains(where: { $0.name.text == "static" })
        let fnName = node.name.text
        if isStatic && insideCopyNamespaceDepth > 0 {
            let fullSym = (enclosingTypeStack + [fnName]).joined(separator: ".")
            if let strLit = firstStringLiteral(in: Syntax(node.body ?? CodeBlockSyntax(statements: []))) {
                copyDefinitions.append(
                    AstCopyDefinition(symbol: fullSym, previewText: strLit, location: location(for: node))
                )
            }
        }
        activeSymbolRefsStack.append([])
        return .visitChildren
    }

    override func visitPost(_ node: FunctionDeclSyntax) {
        let refs = activeSymbolRefsStack.popLast() ?? []
        let fnSym = (enclosingTypeStack + [node.name.text]).joined(separator: ".")
        generalSymbols.append(
            AstGeneralSymbolRecord(
                symbolName: fnSym,
                symbolKind: "function",
                referencedIdentifiers: Array(refs).sorted(),
                location: location(for: node)
            )
        )
    }

    // MARK: Identifier & Member References

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let ident = node.baseName.text
        if !activeSymbolRefsStack.isEmpty {
            activeSymbolRefsStack[activeSymbolRefsStack.count - 1].insert(ident)
        }
        if !viewStack.isEmpty {
            viewStack[viewStack.count - 1].referencedIdentifiers.insert(ident)
            if let first = ident.first, first.isUppercase {
                viewStack[viewStack.count - 1].referencedTypes.insert(ident)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
        let token = node.name.text
        if !activeSymbolRefsStack.isEmpty {
            activeSymbolRefsStack[activeSymbolRefsStack.count - 1].insert(token)
        }
        if !viewStack.isEmpty, let first = token.first, first.isUppercase {
            viewStack[viewStack.count - 1].referencedTypes.insert(token)
        }
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        guard !viewStack.isEmpty else { return .visitChildren }
        let fullExpr = node.trimmedDescription
        if let base = node.base {
            let baseText = base.trimmedDescription
            let rootIdent = baseText.split(separator: ".").first.map(String.init) ?? baseText
            if let first = rootIdent.first, first.isUppercase {
                if rootIdent.lowercased().contains("copy") {
                    viewStack[viewStack.count - 1].directCopySymbols.insert(fullExpr)
                } else if isTokenTypeName(rootIdent) {
                    viewStack[viewStack.count - 1].directDesignTokens.insert(fullExpr)
                }
            }
        }
        return .visitChildren
    }

    // MARK: Function Calls — Root App Locks, Static Presentations, Unverified Constructs

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let callee = node.calledExpression.trimmedDescription
        let baseName = extractCalleeBase(node.calledExpression)

        if !activeSymbolRefsStack.isEmpty {
            activeSymbolRefsStack[activeSymbolRefsStack.count - 1].insert(baseName)
        }

        // Detect root `.preferredColorScheme(.light)` or `.preferredColorScheme(.dark)` on `@main App`
        if insideAppStructDepth > 0 && baseName == "preferredColorScheme" {
            let argDesc = node.arguments.first?.expression.trimmedDescription ?? ""
            if argDesc == ".light" || argDesc == "ColorScheme.light" {
                lockedColorScheme = "light"
            } else if argDesc == ".dark" || argDesc == "ColorScheme.dark" {
                lockedColorScheme = "dark"
            }
        }

        guard !viewStack.isEmpty else { return .visitChildren }

        if let first = baseName.first, first.isUppercase {
            viewStack[viewStack.count - 1].referencedTypes.insert(baseName)
        }

        if baseName == "TabView" {
            viewStack[viewStack.count - 1].usesTabView = true
        } else if baseName == "NavigationStack" || baseName == "NavigationSplitView" {
            viewStack[viewStack.count - 1].usesNavigationStack = true
        } else if baseName == "navigationTitle" || callee.hasSuffix(".navigationTitle") {
            viewStack[viewStack.count - 1].hasNavigationTitle = true
            if let firstArg = node.arguments.first, let lit = plainStringLiteral(firstArg.expression) {
                recordUiLiteral(lit, at: firstArg)
            }
        }

        if baseName == "Text" || baseName == "Button" || baseName == "Label" || baseName == "Tab" || baseName == "Picker" {
            if let firstArg = node.arguments.first, let lit = plainStringLiteral(firstArg.expression), lit.count >= 2 {
                recordUiLiteral(lit, at: firstArg)
            }
        }

        if baseName == "Tab" {
            let titleExpr = node.arguments.first?.expression.trimmedDescription ?? ""
            for targetType in extractInstantiatedViewTypes(in: node) {
                viewStack[viewStack.count - 1].staticPresentations.append(
                    AstStaticPresentation(kind: "tab", targetViewTypeName: targetType, labelExpr: titleExpr, location: location(for: node))
                )
            }
        } else if baseName == "NavigationLink" {
            let labelExpr = node.arguments.first?.expression.trimmedDescription ?? ""
            var destinationSyntax: Syntax? = Syntax(node.trailingClosure)
            if let destArg = node.arguments.first(where: { $0.label?.text == "destination" }) {
                destinationSyntax = Syntax(destArg.expression)
            }
            if let dest = destinationSyntax {
                for targetType in extractCapitalizedCalls(in: dest) {
                    viewStack[viewStack.count - 1].staticPresentations.append(
                        AstStaticPresentation(kind: "push", targetViewTypeName: targetType, labelExpr: labelExpr, location: location(for: node))
                    )
                }
            }
        } else if baseName == "navigationDestination" {
            for targetType in extractInstantiatedViewTypes(in: node) {
                viewStack[viewStack.count - 1].staticPresentations.append(
                    AstStaticPresentation(kind: "push", targetViewTypeName: targetType, labelExpr: "", location: location(for: node))
                )
            }
        } else if baseName == "sheet" || baseName == "fullScreenCover" || baseName == "popover" {
            let kind = baseName == "fullScreenCover" ? "full_screen_cover" : baseName
            for targetType in extractInstantiatedViewTypes(in: node) {
                viewStack[viewStack.count - 1].staticPresentations.append(
                    AstStaticPresentation(kind: kind, targetViewTypeName: targetType, labelExpr: "", location: location(for: node))
                )
            }
        }

        // Note: `Menu` is fulfilled in-process via `UIDeferredMenuElement.swiftUI_fulfillIfNecessary`
        // and `.contextMenu` closures are instrumented via `_StebeProbe.action(..., kind: "context_menu_item")`,
        // so only truly non-tap constructs (swipeActions, DragGesture, AnyView) remain statically unverified!
        if baseName == "swipeActions" {
            viewStack[viewStack.count - 1].unverifiedConstructs.append(
                AstUnverifiedConstruct(
                    kind: "swipe_actions",
                    label: "swipeActions",
                    reason: "Row swipeActions require horizontal cell drag gestures not exercised by tap exploration.",
                    location: location(for: node)
                )
            )
        } else if baseName == "DragGesture" {
            viewStack[viewStack.count - 1].unverifiedConstructs.append(
                AstUnverifiedConstruct(
                    kind: "custom_gesture",
                    label: "DragGesture",
                    reason: "Continuous DragGesture interactions have infinite drag trajectories that tap exploration cannot exhaustively prove.",
                    location: location(for: node)
                )
            )
        } else if baseName == "AnyView" {
            viewStack[viewStack.count - 1].unverifiedConstructs.append(
                AstUnverifiedConstruct(
                    kind: "unresolved_dynamic_view",
                    label: "AnyView",
                    reason: "AnyView erases static child View types across this boundary.",
                    location: location(for: node)
                )
            )
        }

        return .visitChildren
    }

    private func recordUiLiteral(_ literal: String, at node: some SyntaxProtocol) {
        let loc = location(for: node)
        let syntheticSym = "\(loc.relativeFilePath):\(loc.startLine)"
        viewStack[viewStack.count - 1].directUiLiterals.append(literal)
        copyDefinitions.append(
            AstCopyDefinition(symbol: syntheticSym, previewText: literal, location: loc)
        )
    }

    private func extractInstantiatedViewTypes(in call: FunctionCallExprSyntax) -> [String] {
        var out: [String] = []
        if let trailing = call.trailingClosure {
            out.append(contentsOf: extractCapitalizedCalls(in: Syntax(trailing)))
        }
        for extra in call.additionalTrailingClosures {
            out.append(contentsOf: extractCapitalizedCalls(in: Syntax(extra.closure)))
        }
        for arg in call.arguments where arg.label?.text == "content" || arg.label?.text == "destination" {
            out.append(contentsOf: extractCapitalizedCalls(in: Syntax(arg.expression)))
        }
        return Array(Set(out)).sorted()
    }

    private func extractCapitalizedCalls(in root: Syntax) -> [String] {
        final class CallFinder: SyntaxVisitor {
            var found: Set<String> = []
            override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
                if let ref = node.calledExpression.as(DeclReferenceExprSyntax.self) {
                    let name = ref.baseName.text
                    if let f = name.first, f.isUppercase, !knownAppleTypes.contains(name) {
                        found.insert(name)
                    }
                }
                return .visitChildren
            }
        }
        let finder = CallFinder(viewMode: .sourceAccurate)
        finder.walk(root)
        return Array(finder.found).sorted()
    }

    private func plainStringLiteral(_ expr: ExprSyntax) -> String? {
        guard let lit = expr.as(StringLiteralExprSyntax.self) else { return nil }
        if lit.segments.contains(where: { $0.is(ExpressionSegmentSyntax.self) }) { return nil }
        let text = lit.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func firstStringLiteral(in root: Syntax) -> String? {
        final class LitFinder: SyntaxVisitor {
            var first: String?
            override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
                guard first == nil else { return .skipChildren }
                let parts = node.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined()
                let trimmed = parts.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    first = trimmed
                    return .skipChildren
                }
                return .visitChildren
            }
        }
        let f = LitFinder(viewMode: .sourceAccurate)
        f.walk(root)
        return f.first
    }

    private func inferTokenAxis(enclosingTypes: [String]) -> String {
        let joined = enclosingTypes.joined(separator: ".").lowercased()
        if joined.contains("color") || joined.contains("colour") || joined.contains("palette") { return "colour" }
        if joined.contains("font") || joined.contains("type") || joined.contains("typography") { return "typography" }
        if joined.contains("space") || joined.contains("spacing") { return "spacing" }
        if joined.contains("radius") || joined.contains("corner") { return "corner_radius" }
        if joined.contains("motion") || joined.contains("animation") { return "motion" }
        if joined.contains("size") { return "sizing" }
        return "other"
    }
}

// MARK: - Transitive View & Symbol Resolution

func buildEnrichedViews(
    rawViews: [SwiftFileAstVisitor.RawViewScope],
    allDeclaredTypeNames: Set<String>
) -> [AstViewDeclaration] {
    let byName = Dictionary(rawViews.map { ($0.typeName, $0) }, uniquingKeysWith: { first, _ in first })
    let allViewNames = Set(byName.keys)

    var presentedTargets = Set<String>()
    for v in rawViews {
        for p in v.staticPresentations {
            presentedTargets.insert(p.targetViewTypeName)
        }
    }

    func classify(_ v: SwiftFileAstVisitor.RawViewScope) -> String {
        let lower = v.typeName.lowercased()
        if v.usesTabView || lower.hasSuffix("rootview") || lower.hasSuffix("rootscreen") || lower.hasSuffix("rootapplication") {
            return "root_container"
        }
        if presentedTargets.contains(v.typeName)
            || lower.hasSuffix("screen")
            || lower.hasSuffix("sheet")
            || v.hasNavigationTitle
        {
            return "screen_or_sheet"
        }
        return "reusable_component"
    }

    var classificationByName: [String: String] = [:]
    for v in rawViews {
        classificationByName[v.typeName] = classify(v)
    }

    func walk(typeName: String, isEntryRoot: Bool, visited: inout Set<String>) -> (
        views: Set<String>,
        copy: Set<String>,
        literals: Set<String>,
        tokens: Set<String>,
        unresolved: Set<String>
    ) {
        guard !visited.contains(typeName), let v = byName[typeName] else {
            return ([], [], [], [], [])
        }
        visited.insert(typeName)

        var childViews = Set<String>()
        var copy = v.directCopySymbols
        var literals = Set(v.directUiLiterals)
        var tokens = v.directDesignTokens
        var unresolved = Set<String>()

        let navTargets = Set(v.staticPresentations.map(\.targetViewTypeName))

        for ref in v.referencedTypes where ref != typeName {
            if allViewNames.contains(ref) {
                let refClass = classificationByName[ref] ?? "reusable_component"
                if navTargets.contains(ref) || (!isEntryRoot && refClass != "reusable_component") || (isEntryRoot && refClass == "screen_or_sheet") {
                    continue
                }
                childViews.insert(ref)
                let sub = walk(typeName: ref, isEntryRoot: false, visited: &visited)
                childViews.formUnion(sub.views)
                copy.formUnion(sub.copy)
                literals.formUnion(sub.literals)
                tokens.formUnion(sub.tokens)
                unresolved.formUnion(sub.unresolved)
            } else if !allDeclaredTypeNames.contains(ref) && !knownAppleTypes.contains(ref) {
                unresolved.insert(ref)
            }
        }
        for construct in v.unverifiedConstructs where construct.kind == "unresolved_dynamic_view" {
            unresolved.insert(construct.label)
        }
        return (childViews, copy, literals, tokens, unresolved)
    }

    return rawViews
        .map { v in
            var visited = Set<String>()
            let resolved = walk(typeName: v.typeName, isEntryRoot: true, visited: &visited)
            return AstViewDeclaration(
                typeName: v.typeName,
                classification: classificationByName[v.typeName] ?? "reusable_component",
                location: v.location,
                referencedTypeNames: Array(v.referencedTypes).sorted(),
                referencedIdentifiers: Array(v.referencedIdentifiers).sorted(),
                directCopySymbols: Array(v.directCopySymbols).sorted(),
                directUiStringLiterals: Array(resolved.literals).sorted(),
                directDesignTokens: Array(v.directDesignTokens).sorted(),
                staticPresentations: v.staticPresentations,
                unverifiedConstructs: v.unverifiedConstructs,
                viewBranches: v.viewBranches,
                hasNavigationTitle: v.hasNavigationTitle,
                usesTabView: v.usesTabView,
                usesNavigationStack: v.usesNavigationStack,
                transitiveComponents: Array(resolved.views.subtracting([v.typeName])).sorted(),
                transitiveCopySymbols: Array(resolved.copy).sorted(),
                transitiveDesignTokens: Array(resolved.tokens).sorted(),
                unresolvedSymbolReferences: Array(resolved.unresolved).sorted()
            )
        }
        .sorted { $0.typeName < $1.typeName }
}

// MARK: - Compile-Time Source-to-Source Staged Instrumentation (`SyntaxRewriter`)

let generatedProbeRuntimeSwift = """
// Generated at compile time by Stebe SwiftSyntax instrumenter.
import Foundation
import SwiftUI

@_silgen_name("stebe_trace_view")
nonisolated private func _stebe_c_trace_view(_ viewName: UnsafePointer<CChar>)

@_silgen_name("stebe_trace_branch")
nonisolated private func _stebe_c_trace_branch(_ branchId: UnsafePointer<CChar>)

@_silgen_name("stebe_trace_button_tap")
nonisolated private func _stebe_c_trace_button_tap(_ callSiteId: UnsafePointer<CChar>)

@_silgen_name("stebe_register_action_box")
nonisolated private func _stebe_c_register_action_box(
    _ callSiteId: UnsafePointer<CChar>,
    _ kind: UnsafePointer<CChar>,
    _ label: UnsafePointer<CChar>,
    _ boxPtr: UnsafeMutableRawPointer,
    _ invokeFn: @convention(c) (UnsafeMutableRawPointer?) -> Void,
    _ releaseFn: @convention(c) (UnsafeMutableRawPointer?) -> Void
)

private final class _StebeActionClosureBox: @unchecked Sendable {
    let closure: @MainActor () -> Void
    nonisolated init(_ closure: @escaping @MainActor () -> Void) { self.closure = closure }
}

nonisolated private func _stebeInvokeBox(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    let box = Unmanaged<_StebeActionClosureBox>.fromOpaque(raw).takeUnretainedValue()
    MainActor.assumeIsolated {
        box.closure()
    }
}

nonisolated private func _stebeReleaseBox(_ raw: UnsafeMutableRawPointer?) {
    guard let raw else { return }
    Unmanaged<_StebeActionClosureBox>.fromOpaque(raw).release()
}

internal struct _StebeMenuHost<MenuView: View, MenuContent: View>: View {
    let menuSite: String
    @ViewBuilder let menuView: () -> MenuView
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        menuView()
            .background(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    menuContent()
                }
                .fixedSize()
                .opacity(0.02)
                .allowsHitTesting(false)
                .offset(x: -10000, y: -10000)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("__stebe_menu_probe__:\\(menuSite)")
            }
    }
}

internal enum _StebeProbe {
    @inline(__always)
    nonisolated static func view(_ name: String) {
        name.withCString { _stebe_c_trace_view($0) }
    }

    @inline(__always)
    nonisolated static func branch(_ id: String) {
        id.withCString { _stebe_c_trace_branch($0) }
    }

    @inline(__always)
    nonisolated static func buttonTap(_ site: String) {
        site.withCString { _stebe_c_trace_button_tap($0) }
    }

    @MainActor
    static func action(
        _ site: String,
        kind: String = "button",
        label: String = "",
        _ fn: @escaping @MainActor () -> Void
    ) -> @MainActor () -> Void {
        let box = _StebeActionClosureBox(fn)
        let retained = Unmanaged.passRetained(box).toOpaque()
        site.withCString { sitePtr in
            kind.withCString { kindPtr in
                label.withCString { labelPtr in
                    _stebe_c_register_action_box(sitePtr, kindPtr, labelPtr, retained, _stebeInvokeBox, _stebeReleaseBox)
                }
            }
        }
        return fn
    }
}
"""

func escapeSwiftStringLiteral(_ raw: String) -> String {
    raw
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
}

func makeProbeStatementItem(_ code: String) -> CodeBlockItemSyntax? {
    let parsed = Parser.parse(source: code + "\n")
    guard var first = parsed.statements.first else { return nil }
    first.trailingTrivia = .newline
    return first
}

final class StebeSwiftInstrumenter: SyntaxRewriter {
    let displayPath: String
    let converter: SourceLocationConverter
    let rewriteAppMain: Bool

    private var activeViewNameStack: [String] = []
    private var contextMenuDepth = 0
    private var menuProbeDepth = 0
    var extractedWindowGroupBodySource: String? = nil
    var extractedAppNonBodyMembersSource: String = ""
    var extractedPreviews: [(id: String, title: String, bodySource: String)] = []

    init(displayPath: String, converter: SourceLocationConverter, rewriteAppMain: Bool) {
        self.displayPath = displayPath
        self.converter = converter
        self.rewriteAppMain = rewriteAppMain
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: StructDeclSyntax) -> DeclSyntax {
        let inherited = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        let isPureView = inherited.contains(where: { $0 == "View" || $0.hasSuffix(".View") })
            && !inherited.contains(where: { $0.contains("Representable") || $0.contains("ViewModifier") })
        let isApp = inherited.contains(where: { $0 == "App" || $0.hasSuffix(".App") })

        if isApp && rewriteAppMain {
            // Extract `WindowGroup { ... }` root view content and App state properties before stripping `@main`
            // so untouched `@main App` targets mount inside a genuine reactive SwiftUI View host.
            if extractedWindowGroupBodySource == nil {
                extractedWindowGroupBodySource = Self.findFirstWindowGroupContent(in: Syntax(node))
                let nonBodyMembers = node.memberBlock.members.filter { item in
                    guard let varDecl = item.decl.as(VariableDeclSyntax.self) else { return true }
                    for binding in varDecl.bindings {
                        if let ident = binding.pattern.as(IdentifierPatternSyntax.self), ident.identifier.text == "body" {
                            return false
                        }
                    }
                    return true
                }
                extractedAppNonBodyMembersSource = nonBodyMembers.map { $0.description }.joined(separator: "\n")
            }
            let filteredAttrs = node.attributes.filter { $0.trimmedDescription != "@main" }
            var stripped = node
            stripped.attributes = filteredAttrs
            return super.visit(stripped)
        }

        if isPureView {
            activeViewNameStack.append(node.name.text)
            let rewritten = super.visit(node)
            _ = activeViewNameStack.popLast()
            return rewritten
        }
        return super.visit(node)
    }

    override func visit(_ node: MacroExpansionDeclSyntax) -> DeclSyntax {
        if rewriteAppMain && node.macroName.text == "Preview", let trailing = node.trailingClosure {
            let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
            let rawTitle = node.arguments.first?.expression.trimmedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
            let title = !rawTitle.isEmpty ? rawTitle : "Preview (\(URL(fileURLWithPath: displayPath).deletingPathExtension().lastPathComponent):\(loc.line))"
            let pid = "preview-\(loc.line)"
            let bodySrc = trailing.statements.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bodySrc.isEmpty {
                extractedPreviews.append((pid, title, bodySrc))
            }
        }
        return super.visit(node)
    }

    override func visit(_ node: VariableDeclSyntax) -> DeclSyntax {
        guard let currentView = activeViewNameStack.last, isViewBuilderVariableDecl(node) else {
            return super.visit(node)
        }
        // Only prepend `_StebeProbe.view` on `var body: some View`
        var updatedBindings: [PatternBindingSyntax] = []
        var didModify = false
        for binding in node.bindings {
            let name = binding.pattern.trimmedDescription
            let typeText = binding.typeAnnotation?.type.trimmedDescription ?? ""
            if name == "body", typeText.contains("some View"),
               let accessorBlock = binding.accessorBlock,
               case let .getter(items) = accessorBlock.accessors
            {
                let rewrittenItems = CodeBlockItemListSyntax(items.map { self.visit($0) })
                if let probeItem = makeProbeStatementItem("let _ = _StebeProbe.view(\"\(escapeSwiftStringLiteral(currentView))\")") {
                    var newItems = [probeItem]
                    newItems.append(contentsOf: rewrittenItems)
                    var newBinding = binding
                    var newAccessor = accessorBlock
                    newAccessor.accessors = .getter(CodeBlockItemListSyntax(newItems))
                    newBinding.accessorBlock = newAccessor
                    updatedBindings.append(newBinding)
                    didModify = true
                    continue
                }
            }
            updatedBindings.append(self.visit(binding))
        }
        if didModify {
            var copy = node
            copy.bindings = PatternBindingListSyntax(updatedBindings)
            return DeclSyntax(copy)
        }
        return super.visit(node)
    }

    override func visit(_ node: IfExprSyntax) -> ExprSyntax {
        guard !activeViewNameStack.isEmpty, isDirectViewBuilderStatement(node) else {
            return super.visit(node)
        }
        let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let rewrittenNode = super.visit(node).as(IfExprSyntax.self) ?? node
        var copy = rewrittenNode

        if let thenProbe = makeProbeStatementItem("let _ = _StebeProbe.branch(\"\(escapeSwiftStringLiteral(displayPath)):\(loc.line):if.then\")") {
            var newStmts = [thenProbe]
            newStmts.append(contentsOf: copy.body.statements)
            copy.body.statements = CodeBlockItemListSyntax(newStmts)
        }

        if let elseBody = copy.elseBody, let elseBlock = elseBody.as(CodeBlockSyntax.self) {
            let elseLoc = converter.location(for: node.elseBody!.positionAfterSkippingLeadingTrivia)
            if let elseProbe = makeProbeStatementItem("let _ = _StebeProbe.branch(\"\(escapeSwiftStringLiteral(displayPath)):\(elseLoc.line):if.else\")") {
                var newElseStmts = [elseProbe]
                newElseStmts.append(contentsOf: elseBlock.statements)
                var updatedBlock = elseBlock
                updatedBlock.statements = CodeBlockItemListSyntax(newElseStmts)
                copy.elseBody = .codeBlock(updatedBlock)
            }
        }
        return ExprSyntax(copy)
    }

    override func visit(_ node: SwitchExprSyntax) -> ExprSyntax {
        guard !activeViewNameStack.isEmpty, isDirectViewBuilderStatement(node) else {
            return super.visit(node)
        }
        // Snapshot original line numbers BEFORE rewriting child statements!
        var lineByCaseIdx: [Int: Int] = [:]
        var cIdx = 0
        for elem in node.cases {
            if let sc = elem.as(SwitchCaseSyntax.self) {
                lineByCaseIdx[cIdx] = converter.location(for: sc.positionAfterSkippingLeadingTrivia).line
                cIdx += 1
            }
        }

        let rewritten = super.visit(node).as(SwitchExprSyntax.self) ?? node
        var newCases: [SwitchCaseListSyntax.Element] = []
        var idx = 0
        for elem in rewritten.cases {
            if var sc = elem.as(SwitchCaseSyntax.self) {
                let line = lineByCaseIdx[idx] ?? 0
                if let probe = makeProbeStatementItem("let _ = _StebeProbe.branch(\"\(escapeSwiftStringLiteral(displayPath)):\(line):switch.\(idx)\")") {
                    var stmts = [probe]
                    stmts.append(contentsOf: sc.statements)
                    sc.statements = CodeBlockItemListSyntax(stmts)
                }
                newCases.append(.switchCase(sc))
                idx += 1
            } else {
                newCases.append(elem)
            }
        }
        var copy = rewritten
        copy.cases = SwitchCaseListSyntax(newCases)
        return ExprSyntax(copy)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> ExprSyntax {
        guard !activeViewNameStack.isEmpty else {
            return super.visit(node)
        }
        let baseName = extractCalleeBase(node.calledExpression)

        // Neutralize SwiftUI view-transition animations (`.animation(..., value: ...)` and `withAnimation(...)`)
        // in the staged export copy so 350ms transitions complete in 0.0ms with zero mid-fade ghost frames!
        if baseName == "animation",
           node.arguments.count >= 2,
           node.arguments.contains(where: { $0.label?.text == "value" })
        {
            let rewritten = super.visit(node).as(FunctionCallExprSyntax.self) ?? node
            var args = Array(rewritten.arguments)
            if args[0].label == nil {
                args[0].expression = ExprSyntax(NilLiteralExprSyntax())
                var copy = rewritten
                copy.arguments = LabeledExprListSyntax(args)
                return ExprSyntax(copy)
            }
        } else if baseName == "withAnimation", node.trailingClosure != nil {
            let rewritten = super.visit(node).as(FunctionCallExprSyntax.self) ?? node
            var copy = rewritten
            copy.leftParen = .leftParenToken()
            copy.arguments = LabeledExprListSyntax([
                LabeledExprSyntax(expression: ExprSyntax(NilLiteralExprSyntax())),
            ])
            copy.rightParen = .rightParenToken(trailingTrivia: .space)
            return ExprSyntax(copy)
        }

        if baseName == "contextMenu" {
            contextMenuDepth += 1
            let res = super.visit(node)
            contextMenuDepth -= 1
            return res
        }

        // Instrument top-level SwiftUI `Menu { ... } label: { ... }` so closed menu items (such as toolbar
        // `PlanPillButton` -> `PlanSliceSheet` "Edit plan" and `HouseholdSheet` "Household & settings")
        // mount offscreen with full SwiftUI `@Environment` inheritance and zero AppKit popup loops!
        if baseName == "Menu",
           menuProbeDepth == 0,
           let menuClosure = node.trailingClosure,
           node.additionalTrailingClosures.contains(where: { $0.label.text == "label" })
        {
            let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
            let menuSite = "\(escapeSwiftStringLiteral(displayPath)):\(loc.line):\(loc.column)"

            menuProbeDepth += 1
            let rewrittenMenuClosure = self.visit(menuClosure).as(ClosureExprSyntax.self) ?? menuClosure
            menuProbeDepth -= 1

            let rewrittenArgs = LabeledExprListSyntax(node.arguments.map { self.visit($0) })
            let rewrittenExtras = MultipleTrailingClosureElementListSyntax(
                Array(node.additionalTrailingClosures).map { self.visit($0) }
            )
            var innerMenu = node
            innerMenu.leadingTrivia = []
            innerMenu.trailingTrivia = []
            innerMenu.arguments = rewrittenArgs
            innerMenu.trailingClosure = rewrittenMenuClosure
            innerMenu.additionalTrailingClosures = rewrittenExtras

            let hostSource = """
            _StebeMenuHost(menuSite: "\(menuSite)", menuView: {
            \(innerMenu.description)
            }, menuContent: {
            \(rewrittenMenuClosure.statements.description)
            })
            """
            if var parsedExpr = Parser.parse(source: hostSource).statements.first?.item.as(ExprSyntax.self) {
                parsedExpr.leadingTrivia = node.leadingTrivia
                parsedExpr.trailingTrivia = node.trailingTrivia
                return parsedExpr
            }
        }

        // Wrap `Button` closures inside `.contextMenu` so long-press contextMenu actions are directly invocable in-process,
        // and tag regular `Button` trailing action closures with `_StebeProbe.buttonTap(siteId)` so `ForEach` sibling rows
        // fold deterministically by lexical call site + executed AST branch vector!
        if baseName == "Button" {
            let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
            let siteId = "\(escapeSwiftStringLiteral(displayPath)):\(loc.line):\(loc.column)"

            if contextMenuDepth > 0 {
                let labelGuess = escapeSwiftStringLiteral(Self.guessButtonLabel(in: node))
                let rewritten = super.visit(node).as(FunctionCallExprSyntax.self) ?? node

                // Shape A: `Button { action... } label: { ... }`
                if let actionClosure = rewritten.trailingClosure,
                   rewritten.additionalTrailingClosures.contains(where: { $0.label.text == "label" })
                {
                    let wrappedSource = "_StebeProbe.action(\"\(siteId)\", kind: \"context_menu_item\", label: \"\(labelGuess)\") \(actionClosure.description)"
                    if let parsedExpr = Parser.parse(source: wrappedSource).statements.first?.item.as(ExprSyntax.self) {
                        let labelClosure = rewritten.additionalTrailingClosures.first(where: { $0.label.text == "label" })!.closure
                        var newArgs = Array(rewritten.arguments)
                        if !newArgs.isEmpty {
                            newArgs[newArgs.count - 1].trailingComma = .commaToken(trailingTrivia: .space)
                        }
                        newArgs.append(
                            LabeledExprSyntax(
                                label: .identifier("action"),
                                colon: .colonToken(trailingTrivia: .space),
                                expression: parsedExpr,
                                trailingComma: .commaToken(trailingTrivia: .space)
                            )
                        )
                        newArgs.append(
                            LabeledExprSyntax(
                                label: .identifier("label"),
                                colon: .colonToken(trailingTrivia: .space),
                                expression: ExprSyntax(labelClosure)
                            )
                        )
                        var callCopy = rewritten
                        callCopy.leftParen = .leftParenToken()
                        callCopy.arguments = LabeledExprListSyntax(newArgs)
                        callCopy.rightParen = .rightParenToken()
                        callCopy.trailingClosure = nil
                        callCopy.additionalTrailingClosures = MultipleTrailingClosureElementListSyntax([])
                        return ExprSyntax(callCopy)
                    }
                }
                // Shape B: `Button("Title") { action... }`
                else if let actionClosure = rewritten.trailingClosure,
                        rewritten.additionalTrailingClosures.isEmpty,
                        !rewritten.arguments.isEmpty,
                        !rewritten.arguments.contains(where: { $0.label?.text == "action" })
                {
                    let wrappedSource = "_StebeProbe.action(\"\(siteId)\", kind: \"context_menu_item\", label: \"\(labelGuess)\") \(actionClosure.description)"
                    if let parsedExpr = Parser.parse(source: wrappedSource).statements.first?.item.as(ExprSyntax.self) {
                        var newArgs = Array(rewritten.arguments)
                        newArgs[newArgs.count - 1].trailingComma = .commaToken(trailingTrivia: .space)
                        newArgs.append(
                            LabeledExprSyntax(
                                label: .identifier("action"),
                                colon: .colonToken(trailingTrivia: .space),
                                expression: parsedExpr
                            )
                        )
                        var callCopy = rewritten
                        callCopy.arguments = LabeledExprListSyntax(newArgs)
                        callCopy.trailingClosure = nil
                        return ExprSyntax(callCopy)
                    }
                }
                // Shape C: `Button(action: { ... }) { ... }` or `Button("Title", action: { ... })`
                else if let actionIdx = Array(rewritten.arguments).firstIndex(where: { $0.label?.text == "action" }) {
                    var newArgs = Array(rewritten.arguments)
                    let origExpr = newArgs[actionIdx].expression
                    let wrappedSource: String
                    if origExpr.is(ClosureExprSyntax.self) {
                        wrappedSource = "_StebeProbe.action(\"\(siteId)\", kind: \"context_menu_item\", label: \"\(labelGuess)\") \(origExpr.trimmedDescription)"
                    } else {
                        wrappedSource = "_StebeProbe.action(\"\(siteId)\", kind: \"context_menu_item\", label: \"\(labelGuess)\") { (\(origExpr.trimmedDescription))() }"
                    }
                    if let parsedExpr = Parser.parse(source: wrappedSource).statements.first?.item.as(ExprSyntax.self) {
                        newArgs[actionIdx].expression = parsedExpr
                        var callCopy = rewritten
                        callCopy.arguments = LabeledExprListSyntax(newArgs)
                        return ExprSyntax(callCopy)
                    }
                }
            } else if let actionClosure = node.trailingClosure,
                      actionClosure.signature?.parameterClause == nil,
                      !node.arguments.contains(where: { $0.label?.text == "action" }),
                      (node.additionalTrailingClosures.isEmpty || node.additionalTrailingClosures.contains(where: { $0.label.text == "label" }))
            {
                let rewritten = super.visit(node).as(FunctionCallExprSyntax.self) ?? node
                if var updatedClosure = rewritten.trailingClosure,
                   let tapProbe = makeProbeStatementItem("let _ = _StebeProbe.buttonTap(\"\(siteId)\")")
                {
                    var stmts = [tapProbe]
                    stmts.append(contentsOf: updatedClosure.statements)
                    updatedClosure.statements = CodeBlockItemListSyntax(stmts)
                    var callCopy = rewritten
                    callCopy.trailingClosure = updatedClosure
                    return ExprSyntax(callCopy)
                }
                return ExprSyntax(rewritten)
            }
        }

        return super.visit(node)
    }

    private static func guessButtonLabel(in call: FunctionCallExprSyntax) -> String {
        for arg in call.arguments where arg.label?.text != "action" && arg.label?.text != "role" {
            let txt = arg.expression.trimmedDescription
            if txt.hasPrefix("\"") && txt.hasSuffix("\"") && txt.count >= 2 {
                return String(txt.dropFirst().dropLast())
            }
            if !txt.isEmpty {
                return txt
            }
        }
        let hasExplicitAction = call.arguments.contains(where: { $0.label?.text == "action" })
        if hasExplicitAction, let labelClosure = call.trailingClosure {
            let desc = labelClosure.statements.trimmedDescription
            if let r1 = desc.firstIndex(of: "\""), let r2 = desc[desc.index(after: r1)...].firstIndex(of: "\"") {
                return String(desc[desc.index(after: r1)..<r2])
            }
            if let openP = desc.firstIndex(of: "("), let commaOrClose = desc[desc.index(after: openP)...].firstIndex(where: { $0 == "," || $0 == ")" }) {
                let candidate = String(desc[desc.index(after: openP)..<commaOrClose]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
            return desc
        }
        for extra in call.additionalTrailingClosures where extra.label.text == "label" {
            let desc = extra.closure.statements.trimmedDescription
            if let r1 = desc.firstIndex(of: "\""), let r2 = desc[desc.index(after: r1)...].firstIndex(of: "\"") {
                return String(desc[desc.index(after: r1)..<r2])
            }
            return desc
        }
        return "Context action"
    }

    private static func findFirstWindowGroupContent(in root: Syntax) -> String? {
        final class WGFinder: SyntaxVisitor {
            var content: String?
            override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
                guard content == nil else { return .skipChildren }
                if extractCalleeBase(node.calledExpression) == "WindowGroup", let closure = node.trailingClosure {
                    let text = closure.statements.description.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        content = text
                        return .skipChildren
                    }
                }
                return .visitChildren
            }
        }
        let f = WGFinder(viewMode: .sourceAccurate)
        f.walk(root)
        return f.content
    }
}

func runSourceInstrumentation(
    srcDirPath: String,
    dstDirPath: String,
    baseDirPath: String?,
    excludedSubstrings: [String],
    emitProbeRuntime: Bool,
    rewriteAppMain: Bool
) {
    let srcRoot = URL(fileURLWithPath: srcDirPath).standardizedFileURL
    let dstRoot = URL(fileURLWithPath: dstDirPath).standardizedFileURL
    let baseRoot = baseDirPath.map { URL(fileURLWithPath: $0).standardizedFileURL } ?? srcRoot

    try? FileManager.default.createDirectory(at: dstRoot, withIntermediateDirectories: true)

    let swiftFiles = collectSwiftFiles(in: srcRoot, excludedSubstrings: excludedSubstrings)
    for fileUrl in swiftFiles {
        let canonical = fileUrl.standardizedFileURL.path
        let relInSrc: String
        if canonical.hasPrefix(srcRoot.path + "/") {
            relInSrc = String(canonical.dropFirst(srcRoot.path.count + 1))
        } else {
            relInSrc = fileUrl.lastPathComponent
        }

        let displayPath: String
        if canonical.hasPrefix(baseRoot.path + "/") {
            displayPath = String(canonical.dropFirst(baseRoot.path.count + 1))
        } else {
            displayPath = srcRoot.lastPathComponent + "/" + relInSrc
        }

        guard let source = try? String(contentsOf: fileUrl, encoding: .utf8) else { continue }
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: displayPath, tree: tree)
        let rewriter = StebeSwiftInstrumenter(
            displayPath: displayPath,
            converter: converter,
            rewriteAppMain: rewriteAppMain
        )
        let rewrittenSyntax = rewriter.visit(tree)
        var outSource = rewrittenSyntax.description

        if let wgBody = rewriter.extractedWindowGroupBodySource {
            outSource += """

            @MainActor
            private struct _StebeAutodiscoveredAppHostView: View {
            \(rewriter.extractedAppNonBodyMembersSource)

                @ViewBuilder
                var body: some View {
                    \(wgBody)
                }
            }

            @MainActor
            public func _stebeMakeAutodiscoveredAppRootView() -> AnyView {
                AnyView(_StebeAutodiscoveredAppHostView())
            }
            """
        }

        let dstFile = dstRoot.appendingPathComponent(relInSrc)
        try? FileManager.default.createDirectory(at: dstFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try outSource.write(to: dstFile, atomically: true, encoding: .utf8)
        } catch {
            fputs("swift-syntax-analyzer --instrument: failed writing \(dstFile.path): \(error)\n", stderr)
            exit(1)
        }
    }

    if emitProbeRuntime {
        let probeUrl = dstRoot.appendingPathComponent("_StebeGeneratedProbe.swift")
        do {
            try generatedProbeRuntimeSwift.write(to: probeUrl, atomically: true, encoding: .utf8)
        } catch {
            fputs("swift-syntax-analyzer --instrument: failed writing \(probeUrl.path): \(error)\n", stderr)
            exit(1)
        }
    }
}

// MARK: - CLI Main

func collectSwiftFiles(in rootDir: URL, excludedSubstrings: [String]) -> [URL] {
    if !rootDir.hasDirectoryPath, rootDir.pathExtension == "swift",
       FileManager.default.fileExists(atPath: rootDir.path)
    {
        return [rootDir]
    }
    guard let enumerator = FileManager.default.enumerator(
        at: rootDir,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { return [] }

    var files: [URL] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
        let p = url.path
        if p.contains("/.build/") || p.contains("/.stebe") || p.contains("/Tests/") {
            continue
        }
        if excludedSubstrings.contains(where: { !$0.isEmpty && p.contains($0) }) {
            continue
        }
        files.append(url)
    }
    return files.sorted { $0.path < $1.path }
}

func fnv128Hex(of parts: [String]) -> String {
    var h1: UInt64 = 0xcbf29ce484222325
    var h2: UInt64 = 0x84222325cbf29ce4
    for s in parts {
        for b in s.utf8 {
            h1 ^= UInt64(b)
            h1 &*= 0x100000001b3
            h2 ^= UInt64(b) &+ 0x9e
            h2 &*= 0x100000001b3
        }
    }
    return String(format: "%016llx%016llx", h1, h2)
}

@main
struct SwiftSyntaxAnalyzerCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var inputDirs: [String] = []
        var excludedSubstrings: [String] = []
        var outputPath: String?
        var baseDirPath: String?
        var instrumentSrc: String?
        var instrumentDst: String?
        var emitProbeRuntime = false
        var rewriteAppMain = false

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if (arg == "--out" || arg == "-out") && idx + 1 < args.count {
                outputPath = args[idx + 1]
                idx += 2
            } else if (arg == "--base" || arg == "-base") && idx + 1 < args.count {
                baseDirPath = args[idx + 1]
                idx += 2
            } else if (arg == "--exclude" || arg == "-exclude") && idx + 1 < args.count {
                excludedSubstrings.append(args[idx + 1])
                idx += 2
            } else if arg == "--instrument-src" && idx + 1 < args.count {
                instrumentSrc = args[idx + 1]
                idx += 2
            } else if arg == "--instrument-dst" && idx + 1 < args.count {
                instrumentDst = args[idx + 1]
                idx += 2
            } else if arg == "--emit-probe-runtime" {
                emitProbeRuntime = true
                idx += 1
            } else if arg == "--rewrite-app-main" {
                rewriteAppMain = true
                idx += 1
            } else if arg.hasPrefix("-") {
                fputs("swift-syntax-analyzer: unknown flag \(arg)\n", stderr)
                exit(2)
            } else {
                inputDirs.append(arg)
                idx += 1
            }
        }

        if let src = instrumentSrc, let dst = instrumentDst {
            runSourceInstrumentation(
                srcDirPath: src,
                dstDirPath: dst,
                baseDirPath: baseDirPath,
                excludedSubstrings: excludedSubstrings,
                emitProbeRuntime: emitProbeRuntime,
                rewriteAppMain: rewriteAppMain
            )
            return
        }

        guard !inputDirs.isEmpty else {
            fputs("Usage: swift-syntax-analyzer <dir1> [<dir2> ...] [--base <root>] [--exclude <substr>] [--out <report.json>]\n", stderr)
            exit(2)
        }

        let resolvedDirs = inputDirs.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let baseRoot = baseDirPath.map { URL(fileURLWithPath: $0).standardizedFileURL } ?? resolvedDirs[0]

        var seenPaths = Set<String>()
        var allFiles: [(url: URL, displayPath: String)] = []
        for dirUrl in resolvedDirs {
            for fileUrl in collectSwiftFiles(in: dirUrl, excludedSubstrings: excludedSubstrings) {
                let canonical = fileUrl.standardizedFileURL.path
                guard seenPaths.insert(canonical).inserted else { continue }
                let displayPath: String
                if canonical.hasPrefix(baseRoot.path + "/") {
                    displayPath = String(canonical.dropFirst(baseRoot.path.count + 1))
                } else if canonical.hasPrefix(dirUrl.path + "/") {
                    displayPath = dirUrl.lastPathComponent + "/" + String(canonical.dropFirst(dirUrl.path.count + 1))
                } else {
                    displayPath = fileUrl.lastPathComponent
                }
                allFiles.append((fileUrl, displayPath))
            }
        }

        var appStructName = ""
        var lockedColorScheme = ""
        var discoveredPreviews: [AstPreviewRecord] = []
        var rawViews: [SwiftFileAstVisitor.RawViewScope] = []
        var allBranches: [AstViewBranchRecord] = []
        var copyDefs: [AstCopyDefinition] = []
        var tokens: [AstDesignTokenRecord] = []
        var generalSymbols: [AstGeneralSymbolRecord] = []
        var hashInputs: [String] = []

        for entry in allFiles {
            guard let source = try? String(contentsOf: entry.url, encoding: .utf8) else { continue }
            hashInputs.append("\(entry.displayPath):\(source)")
            let tree = Parser.parse(source: source)
            let converter = SourceLocationConverter(fileName: entry.displayPath, tree: tree)
            let visitor = SwiftFileAstVisitor(displayPath: entry.displayPath, converter: converter)
            visitor.walk(tree)
            if !visitor.appStructName.isEmpty && appStructName.isEmpty {
                appStructName = visitor.appStructName
            }
            if !visitor.lockedColorScheme.isEmpty {
                lockedColorScheme = visitor.lockedColorScheme
            }
            discoveredPreviews.append(contentsOf: visitor.discoveredPreviews)
            rawViews.append(contentsOf: visitor.views)
            allBranches.append(contentsOf: visitor.branches)
            copyDefs.append(contentsOf: visitor.copyDefinitions)
            tokens.append(contentsOf: visitor.designTokens)
            generalSymbols.append(contentsOf: visitor.generalSymbols)
        }

        var declaredTypeNames = Set<String>()
        for sym in generalSymbols where sym.symbolKind == "struct" || sym.symbolKind == "class" || sym.symbolKind == "enum" {
            let short = sym.symbolName.split(separator: ".").last.map(String.init) ?? sym.symbolName
            declaredTypeNames.insert(short)
            declaredTypeNames.insert(sym.symbolName)
        }

        let enrichedViews = buildEnrichedViews(rawViews: rawViews, allDeclaredTypeNames: declaredTypeNames)

        var seenCopy = Set<String>()
        let uniqueCopy = copyDefs.filter { seenCopy.insert("\($0.symbol)|\($0.previewText)").inserted }
            .sorted { $0.symbol < $1.symbol }

        var seenTok = Set<String>()
        let uniqueTokens = tokens.filter { seenTok.insert($0.tokenName).inserted }
            .sorted { $0.tokenName < $1.tokenName }

        let report = SwiftSyntaxAnalysisReport(
            schemaVersion: 3,
            scannedDirectories: resolvedDirs.map(\.path),
            sourceTreeHash: fnv128Hex(of: hashInputs),
            analyzedFileCount: allFiles.count,
            appStructName: appStructName,
            lockedColorScheme: lockedColorScheme,
            discoveredPreviews: discoveredPreviews,
            views: enrichedViews,
            branches: allBranches.sorted { $0.branchId < $1.branchId },
            copyDefinitions: uniqueCopy,
            designTokens: uniqueTokens,
            generalSymbols: generalSymbols.sorted { $0.symbolName < $1.symbolName }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(report) else {
            fputs("swift-syntax-analyzer: failed encoding report JSON\n", stderr)
            exit(1)
        }

        if let out = outputPath {
            let outUrl = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: outUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try data.write(to: outUrl, options: .atomic)
            } catch {
                fputs("swift-syntax-analyzer: failed writing \(out): \(error)\n", stderr)
                exit(1)
            }
        } else {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }
}
