package stebelang

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
)

// Pure domain stores (<sourceDir>/*.swift) may only import Foundation, Observation,
// and core Swift standard library / Darwin runtime overlays.
var allowedDomainStoreModules = map[string]bool{
	"Swift":             true,
	"Foundation":        true,
	"Observation":       true,
	"Darwin":            true,
	"CoreFoundation":    true,
	"_Concurrency":      true,
	"_StringProcessing": true,
	"_RegexParser":      true,
}

// UI frameworks are banned everywhere, including inside Adapters/.
var bannedUIKitModules = map[string]bool{
	"UIKit":    true,
	"AppKit":   true,
	"WatchKit": true,
}

var bannedSwiftUIModules = map[string]bool{
	"SwiftUI":     true,
	"SwiftUICore": true,
}

// Adapters/<file>.swift may import only a narrow non-UI allowlist (persistence, OS, networking,
// crypto, logging). All UI frameworks (SwiftUI, UIKit, MapKit, PhotosUI, WebKit, etc.) are excluded.
var allowedAdapterModules = map[string]bool{
	"Swift":                  true,
	"Foundation":             true,
	"Observation":            true,
	"Darwin":                 true,
	"CoreFoundation":         true,
	"Dispatch":               true,
	"SwiftData":              true,
	"CoreData":               true,
	"SQLite3":                true,
	"CloudKit":               true,
	"CryptoKit":              true,
	"Security":               true,
	"OSLog":                  true,
	"os":                     true,
	"UniformTypeIdentifiers": true,
	"Network":                true,
	"_Concurrency":           true,
	"_StringProcessing":      true,
	"_RegexParser":           true,
}

var bannedSwiftUIProtocols = map[string]bool{
	"View":            true,
	"ViewModifier":    true,
	"Shape":           true,
	"InsettableShape": true,
}

var bannedUIKitProtocols = map[string]bool{
	"UIView":                       true,
	"UIViewController":             true,
	"UIViewRepresentable":          true,
	"UIViewControllerRepresentable": true,
	"NSView":                       true,
	"NSViewController":             true,
	"NSViewRepresentable":          true,
}

var bannedSwiftUIAttributes = map[string]bool{
	"State":             true,
	"Binding":           true,
	"Environment":       true,
	"ViewBuilder":       true,
	"StateObject":       true,
	"ObservedObject":    true,
	"EnvironmentObject": true,
	"FocusState":        true,
	"AppStorage":        true,
	"SceneStorage":      true,
}

var swiftDeclKeywords = map[string]bool{
	"struct":    true,
	"class":     true,
	"enum":      true,
	"actor":     true,
	"extension": true,
	"protocol":  true,
}

var swiftImportKindKeywords = map[string]bool{
	"typealias": true,
	"struct":    true,
	"class":     true,
	"enum":      true,
	"protocol":  true,
	"let":       true,
	"var":       true,
	"func":      true,
}

var ambientStaticMembers = map[string]map[string]string{
	"Date": {
		"now": "Date.now",
	},
	"Calendar": {
		"current":             "Calendar.current",
		"autoupdatingCurrent": "Calendar.autoupdatingCurrent",
	},
	"TimeZone": {
		"current":             "TimeZone.current",
		"autoupdatingCurrent": "TimeZone.autoupdatingCurrent",
	},
	"Locale": {
		"current":             "Locale.current",
		"autoupdatingCurrent": "Locale.autoupdatingCurrent",
	},
	"UserDefaults": {
		"standard": "UserDefaults.standard",
	},
	"URLSession": {
		"shared": "URLSession.shared",
	},
	"FileManager": {
		"default": "FileManager.default",
	},
	"ProcessInfo": {
		"processInfo": "ProcessInfo.processInfo",
	},
	"Bundle": {
		"main": "Bundle.main",
	},
}

var ambientZeroArgCtors = map[string]string{
	"Date": "Date()",
	"UUID": "UUID()",
}

type swiftBoundaryViolation struct {
	file    string
	line    int
	code    string
	message string
}

type swiftToolchain struct {
	swiftcPath   string
	sdkPath      string
	targetTriple string
	err          error
}

var (
	swiftToolchainOnce   sync.Once
	cachedSwiftToolchain swiftToolchain
	importedModulesCache sync.Map // cacheKey -> []string
)

func resolveSwiftToolchain() swiftToolchain {
	swiftToolchainOnce.Do(func() {
		cachedSwiftToolchain = detectSwiftToolchain()
	})
	return cachedSwiftToolchain
}

func detectSwiftToolchain() swiftToolchain {
	arch := "arm64"
	if runtime.GOARCH == "amd64" {
		arch = "x86_64"
	}

	// Prefer the iOS Simulator SDK so #if os(iOS) and #if canImport(UIKit) resolve accurately.
	if swiftcOut, err := exec.Command("xcrun", "--sdk", "iphonesimulator", "--find", "swiftc").Output(); err == nil {
		if sdkOut, sdkErr := exec.Command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path").Output(); sdkErr == nil {
			deployVersion := "27.0"
			if verOut, vErr := exec.Command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version").Output(); vErr == nil {
				ver := strings.TrimSpace(string(verOut))
				if major, _, ok := strings.Cut(ver, "."); ok && major != "" {
					deployVersion = major + ".0"
				} else if ver != "" {
					deployVersion = ver + ".0"
				}
			}
			return swiftToolchain{
				swiftcPath:   strings.TrimSpace(string(swiftcOut)),
				sdkPath:      strings.TrimSpace(string(sdkOut)),
				targetTriple: fmt.Sprintf("%s-apple-ios%s-simulator", arch, deployVersion),
			}
		}
	}

	// Fallback to macOS SDK if iphonesimulator SDK is unavailable.
	swiftcOut, err := exec.Command("xcrun", "--sdk", "macosx", "--find", "swiftc").CombinedOutput()
	if err != nil {
		return swiftToolchain{err: fmt.Errorf("locate swiftc via xcrun: %w (%s)", err, strings.TrimSpace(string(swiftcOut)))}
	}
	sdkOut, err := exec.Command("xcrun", "--sdk", "macosx", "--show-sdk-path").CombinedOutput()
	if err != nil {
		return swiftToolchain{err: fmt.Errorf("locate macOS SDK via xcrun: %w (%s)", err, strings.TrimSpace(string(sdkOut)))}
	}
	return swiftToolchain{
		swiftcPath:   strings.TrimSpace(string(swiftcOut)),
		sdkPath:      strings.TrimSpace(string(sdkOut)),
		targetTriple: fmt.Sprintf("%s-apple-macosx15.0", arch),
	}
}

func emitImportedModulesForFile(filePath, content string, extraFlags ...string) ([]string, error) {
	tc := resolveSwiftToolchain()
	if tc.err != nil {
		return nil, tc.err
	}

	h := sha256.New()
	h.Write([]byte("stebe-imported-modules-v1\x00"))
	h.Write([]byte(tc.swiftcPath))
	h.Write([]byte{0})
	h.Write([]byte(tc.sdkPath))
	h.Write([]byte{0})
	h.Write([]byte(tc.targetTriple))
	h.Write([]byte{0})
	for _, fl := range extraFlags {
		h.Write([]byte(fl))
		h.Write([]byte{0})
	}
	h.Write([]byte(content))
	cacheKey := hex.EncodeToString(h.Sum(nil))[:24]

	if cached, ok := importedModulesCache.Load(cacheKey); ok {
		return append([]string(nil), cached.([]string)...), nil
	}

	cacheDir := filepath.Join(os.TempDir(), "stebe-imported-modules-cache-v1")
	cacheFile := filepath.Join(cacheDir, cacheKey+".txt")
	if raw, err := os.ReadFile(cacheFile); err == nil {
		mods := parseImportedModuleLines(string(raw))
		importedModulesCache.Store(cacheKey, mods)
		return append([]string(nil), mods...), nil
	}

	args := []string{
		"-sdk", tc.sdkPath,
		"-target", tc.targetTriple,
	}
	args = append(args, extraFlags...)
	args = append(args, "-emit-imported-modules", filePath)

	cmd := exec.Command(tc.swiftcPath, args...)
	var stdoutBuf, stderrBuf strings.Builder
	cmd.Stdout = &stdoutBuf
	cmd.Stderr = &stderrBuf
	runErr := cmd.Run()

	mods := parseImportedModuleLines(stdoutBuf.String())
	if runErr != nil {
		return mods, fmt.Errorf("swiftc -emit-imported-modules failed for %s: %w\n%s",
			filepath.Base(filePath), runErr, strings.TrimSpace(stderrBuf.String()))
	}

	importedModulesCache.Store(cacheKey, mods)
	if mkErr := os.MkdirAll(cacheDir, 0o755); mkErr == nil {
		tmpFile := filepath.Join(cacheDir, fmt.Sprintf("tmp-%s-%d", cacheKey, os.Getpid()))
		if wErr := os.WriteFile(tmpFile, []byte(strings.Join(mods, "\n")+"\n"), 0o644); wErr == nil {
			if rnErr := os.Rename(tmpFile, cacheFile); rnErr != nil {
				_ = os.Remove(tmpFile)
			}
		}
	}
	return mods, nil
}

func parseImportedModuleLines(raw string) []string {
	seen := map[string]bool{}
	var mods []string
	for _, line := range strings.Split(raw, "\n") {
		mod := strings.TrimSpace(line)
		if mod == "" || seen[mod] {
			continue
		}
		seen[mod] = true
		mods = append(mods, mod)
	}
	return mods
}

// ValidateHandWrittenSwift enforces the hard UI/backend boundary for .stebe projects:
//   - Top-level hand-written .swift files inside sourceDir must stay pure domain stores:
//     strict compiler-backed (`swiftc -emit-imported-modules`) allowlist (Foundation, Observation,
//     Swift stdlib overlays), zero SwiftUI/UIKit/AppKit/Charts/TipKit imports or conformances,
//     zero SwiftUI property wrappers, and zero ambient OS side-effect calls (Date(), Date.now,
//     Calendar.current, TimeZone.current, UUID(), UserDefaults.standard, URLSession.shared,
//     FileManager.default).
//   - Dedicated adapter files inside `<sourceDir>/Adapters/*.swift` may use ambient OS calls and
//     non-UI persistence/system frameworks, but are still barred from importing UI frameworks or
//     declaring SwiftUI/UIKit view conformances or SwiftUI attributes.
//   - `<sourceDir>/Tests/` is excluded from this guard.
func ValidateHandWrittenSwift(sourceDir string) error {
	entries, err := os.ReadDir(sourceDir)
	if err != nil {
		return err
	}

	var violations []swiftBoundaryViolation
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || filepath.Ext(name) != ".swift" {
			continue
		}
		fullPath := filepath.Join(sourceDir, name)
		raw, err := os.ReadFile(fullPath)
		if err != nil {
			return err
		}
		fileViolations, err := validateHandWrittenSwiftFile(fullPath, name, string(raw), false)
		if err != nil {
			return err
		}
		violations = append(violations, fileViolations...)
	}

	adaptersDir := filepath.Join(sourceDir, "Adapters")
	if adapterEntries, err := os.ReadDir(adaptersDir); err == nil {
		for _, entry := range adapterEntries {
			name := entry.Name()
			if entry.IsDir() || filepath.Ext(name) != ".swift" {
				continue
			}
			fullPath := filepath.Join(adaptersDir, name)
			raw, err := os.ReadFile(fullPath)
			if err != nil {
				return err
			}
			relName := filepath.ToSlash(filepath.Join("Adapters", name))
			fileViolations, err := validateHandWrittenSwiftFile(fullPath, relName, string(raw), true)
			if err != nil {
				return err
			}
			violations = append(violations, fileViolations...)
		}
	} else if !os.IsNotExist(err) {
		return err
	}

	if len(violations) == 0 {
		return nil
	}
	sort.Slice(violations, func(i, j int) bool {
		if violations[i].file != violations[j].file {
			return violations[i].file < violations[j].file
		}
		if violations[i].line != violations[j].line {
			return violations[i].line < violations[j].line
		}
		if violations[i].code != violations[j].code {
			return violations[i].code < violations[j].code
		}
		return violations[i].message < violations[j].message
	})
	lines := make([]string, 0, len(violations))
	for _, v := range violations {
		lines = append(lines, fmt.Sprintf("%s:%d: error[%s]: %s", v.file, v.line, v.code, v.message))
	}
	return errors.New(strings.Join(lines, "\n"))
}

func validateHandWrittenSwiftFile(fullPath, displayName, content string, isAdapter bool) ([]swiftBoundaryViolation, error) {
	tokens := lexSwift(content)
	tokenImports := scanSwiftImports(tokens)

	compilerModules, emitErr := emitImportedModulesForFile(fullPath, content)
	if hasConditionalDebugDirective(tokens) {
		if debugMods, debugErr := emitImportedModulesForFile(fullPath, content, "-D", "DEBUG"); debugErr == nil {
			compilerModules = unionModuleLists(compilerModules, debugMods)
		}
	}

	var violations []swiftBoundaryViolation
	violations = append(violations, checkImportedModules(displayName, compilerModules, tokenImports, isAdapter)...)
	violations = append(violations, scanUIConformances(displayName, tokens)...)
	violations = append(violations, scanSwiftUIAttributes(displayName, tokens)...)
	if isAdapter {
		violations = append(violations, scanAdapterExtensions(displayName, tokens)...)
	} else {
		violations = append(violations, scanAmbientSideEffects(displayName, tokens)...)
	}

	// If swiftc failed to parse the Swift file and we did not already report a boundary violation,
	// surface the parse failure instead of silently treating the file as clean.
	if emitErr != nil && len(violations) == 0 {
		return nil, emitErr
	}
	return violations, nil
}

func unionModuleLists(a, b []string) []string {
	seen := make(map[string]bool, len(a)+len(b))
	out := make([]string, 0, len(a)+len(b))
	for _, list := range [][]string{a, b} {
		for _, m := range list {
			if !seen[m] {
				seen[m] = true
				out = append(out, m)
			}
		}
	}
	return out
}

func isAllowedDomainModule(mod string) bool {
	if allowedDomainStoreModules[mod] {
		return true
	}
	if strings.HasPrefix(mod, "_DarwinFoundation") {
		return true
	}
	return false
}

func isAllowedAdapterModule(mod string) bool {
	if allowedAdapterModules[mod] {
		return true
	}
	if strings.HasPrefix(mod, "_DarwinFoundation") {
		return true
	}
	return false
}

// scanAdapterExtensions rejects `extension ...` declarations inside Adapters/ so live
// OS adapters cannot inject ambient side-effect methods onto domain stores or model types.
func scanAdapterExtensions(fileName string, tokens []swiftToken) []swiftBoundaryViolation {
	var violations []swiftBoundaryViolation
	for _, tok := range tokens {
		if tok.kind == tokIdent && !tok.quoted && tok.text == "extension" {
			violations = append(violations, swiftBoundaryViolation{
				file:    fileName,
				line:    tok.line,
				code:    "E_ADAPTER_EXTENSION",
				message: "adapter file under Adapters/ declares an `extension`; adapters must only declare concrete service types conforming to declared Stebe services",
			})
		}
	}
	return violations
}

func checkImportedModules(fileName string, compilerModules []string, tokenImports []swiftImportSite, isAdapter bool) []swiftBoundaryViolation {
	linesByModule := map[string][]int{}
	allModules := append([]string(nil), compilerModules...)
	seenMod := map[string]bool{}
	for _, m := range compilerModules {
		seenMod[m] = true
	}
	for _, imp := range tokenImports {
		linesByModule[imp.module] = append(linesByModule[imp.module], imp.line)
		if !seenMod[imp.module] {
			seenMod[imp.module] = true
			allModules = append(allModules, imp.module)
		}
	}

	var violations []swiftBoundaryViolation
	for _, mod := range allModules {
		if isAdapter {
			if isAllowedAdapterModule(mod) {
				continue
			}
		} else {
			if isAllowedDomainModule(mod) {
				continue
			}
		}

		code, msg := classifyDisallowedModule(mod, isAdapter)
		lines := linesByModule[mod]
		if len(lines) == 0 {
			lines = []int{1}
		}
		for _, line := range lines {
			violations = append(violations, swiftBoundaryViolation{
				file:    fileName,
				line:    line,
				code:    code,
				message: msg,
			})
		}
	}
	return violations
}

func classifyDisallowedModule(mod string, isAdapter bool) (code string, message string) {
	if bannedSwiftUIModules[mod] {
		return "E_SWIFTUI_ESCAPE", fmt.Sprintf(
			"hand-written Swift file imports %s; move UI code into .stebe modules and keep hand-written Swift limited to Foundation/Observation domain stores",
			mod,
		)
	}
	if bannedUIKitModules[mod] {
		return "E_UIKIT_ESCAPE", fmt.Sprintf(
			"hand-written Swift file imports %s; UIKit/AppKit imperative view frameworks are deliberately excluded from Stebe — express UI in .stebe modules",
			mod,
		)
	}
	if isAdapter {
		return "E_DISALLOWED_IMPORT", fmt.Sprintf(
			"adapter Swift file imports disallowed module %s (allowed: Foundation, Observation, SwiftData, CoreData, SQLite3, CloudKit, CryptoKit, Security, OSLog, UniformTypeIdentifiers, Network, Darwin, Swift stdlib); UI frameworks must live in .stebe modules",
			mod,
		)
	}
	return "E_DISALLOWED_IMPORT", fmt.Sprintf(
		"pure domain store imports disallowed module %s (allowed: Foundation, Observation, Swift stdlib); move UI code into .stebe modules or isolate OS/persistence adapters under Adapters/",
		mod,
	)
}

// --- Structured Swift Lexer (zero regexp) ---

type swiftTokenKind uint8

const (
	tokIdent swiftTokenKind = iota
	tokAt
	tokDot
	tokColon
	tokSemi
	tokComma
	tokAmp
	tokLParen
	tokRParen
	tokLBrace
	tokRBrace
	tokLAngle
	tokRAngle
	tokLBracket
	tokRBracket
	tokHash
	tokTilde
	tokOther
)

type swiftToken struct {
	kind     swiftTokenKind
	text     string
	quoted   bool
	line     int
	offset   int
	endOff   int
}

type swiftStringFrame struct {
	hashes      int
	isMultiline bool
	parenDepth  int
}

// lexSwift tokenizes Swift source code while properly skipping line comments,
// nested block comments, and regular/raw/multiline string literals (while still
// lexing expressions inside `\( ... )` string interpolations!).
func lexSwift(src string) []swiftToken {
	n := len(src)
	line := 1
	var tokens []swiftToken
	var interpStack []swiftStringFrame

	consumeStringBody := func(i int, hashes int, isMultiline bool) int {
		for i < n {
			if src[i] == '\n' {
				line++
				i++
				if !isMultiline {
					return i
				}
				continue
			}
			// Escape sequence or string interpolation: \###( ... )
			if src[i] == '\\' && hasNHashes(src, i+1, hashes) {
				afterHashes := i + 1 + hashes
				if afterHashes < n && src[afterHashes] == '(' {
					interpStack = append(interpStack, swiftStringFrame{
						hashes:      hashes,
						isMultiline: isMultiline,
						parenDepth:  1,
					})
					return afterHashes + 1
				}
				if afterHashes < n && src[afterHashes] != '\n' {
					i = afterHashes + 1
				} else {
					i = afterHashes
				}
				continue
			}
			if isMultiline {
				if i+2 < n && src[i] == '"' && src[i+1] == '"' && src[i+2] == '"' && hasNHashes(src, i+3, hashes) {
					return i + 3 + hashes
				}
			} else {
				if src[i] == '"' && hasNHashes(src, i+1, hashes) {
					return i + 1 + hashes
				}
			}
			i++
		}
		return i
	}

	for i := 0; i < n; {
		ch := src[i]

		// Whitespace
		if ch == ' ' || ch == '\t' || ch == '\r' {
			i++
			continue
		}
		if ch == '\n' {
			line++
			i++
			continue
		}

		// Line comment: // ...
		if ch == '/' && i+1 < n && src[i+1] == '/' {
			i += 2
			for i < n && src[i] != '\n' {
				i++
			}
			continue
		}

		// Nested block comment: /* ... */
		if ch == '/' && i+1 < n && src[i+1] == '*' {
			depth := 1
			i += 2
			for i < n && depth > 0 {
				if i+1 < n && src[i] == '/' && src[i+1] == '*' {
					depth++
					i += 2
				} else if i+1 < n && src[i] == '*' && src[i+1] == '/' {
					depth--
					i += 2
				} else {
					if src[i] == '\n' {
						line++
					}
					i++
				}
			}
			continue
		}

		// Regular or raw string literal: #*"..."#* or #*"""..."""#*
		if ch == '#' || ch == '"' {
			hashes := 0
			j := i
			for j < n && src[j] == '#' {
				hashes++
				j++
			}
			if j < n && src[j] == '"' {
				isMultiline := j+2 < n && src[j+1] == '"' && src[j+2] == '"'
				if isMultiline {
					i = j + 3
				} else {
					i = j + 1
				}
				i = consumeStringBody(i, hashes, isMultiline)
				continue
			}
		}

		// Backtick-escaped identifier: `SwiftUI`, `View`, `default`
		if ch == '`' {
			start := i
			i++
			idStart := i
			for i < n && src[i] != '`' && src[i] != '\n' {
				i++
			}
			text := src[idStart:i]
			if i < n && src[i] == '`' {
				i++
			}
			if text != "" {
				tokens = append(tokens, swiftToken{
					kind:   tokIdent,
					text:   text,
					quoted: true,
					line:   line,
					offset: start,
					endOff: i,
				})
			}
			continue
		}

		// Identifier
		if isSwiftIdentStart(ch) {
			start := i
			i++
			for i < n && isSwiftIdentPart(src[i]) {
				i++
			}
			tokens = append(tokens, swiftToken{
				kind:   tokIdent,
				text:   src[start:i],
				line:   line,
				offset: start,
				endOff: i,
			})
			continue
		}

		// Handle string interpolation closing ')'
		if ch == '(' && len(interpStack) > 0 {
			interpStack[len(interpStack)-1].parenDepth++
		} else if ch == ')' && len(interpStack) > 0 {
			top := &interpStack[len(interpStack)-1]
			top.parenDepth--
			if top.parenDepth == 0 {
				frame := *top
				interpStack = interpStack[:len(interpStack)-1]
				i = consumeStringBody(i+1, frame.hashes, frame.isMultiline)
				continue
			}
		}

		// Single-character punctuation tokens
		start := i
		i++
		var kind swiftTokenKind
		switch ch {
		case '@':
			kind = tokAt
		case '.':
			kind = tokDot
		case ':':
			kind = tokColon
		case ';':
			kind = tokSemi
		case ',':
			kind = tokComma
		case '&':
			kind = tokAmp
		case '(':
			kind = tokLParen
		case ')':
			kind = tokRParen
		case '{':
			kind = tokLBrace
		case '}':
			kind = tokRBrace
		case '<':
			kind = tokLAngle
		case '>':
			kind = tokRAngle
		case '[':
			kind = tokLBracket
		case ']':
			kind = tokRBracket
		case '#':
			kind = tokHash
		case '~':
			kind = tokTilde
		default:
			kind = tokOther
		}
		tokens = append(tokens, swiftToken{
			kind:   kind,
			text:   src[start:i],
			line:   line,
			offset: start,
			endOff: i,
		})
	}

	return tokens
}

type swiftImportSite struct {
	module string
	line   int
}

func scanSwiftImports(tokens []swiftToken) []swiftImportSite {
	var imports []swiftImportSite
	n := len(tokens)
	for i := 0; i < n; i++ {
		tok := tokens[i]
		if tok.kind != tokIdent || tok.quoted || tok.text != "import" {
			continue
		}
		// Ignore member access like `.import`.
		if i > 0 && tokens[i-1].kind == tokDot {
			continue
		}
		j := i + 1
		if j < n && tokens[j].kind == tokIdent && !tokens[j].quoted && swiftImportKindKeywords[tokens[j].text] {
			j++
		}
		if j < n && tokens[j].kind == tokIdent {
			imports = append(imports, swiftImportSite{
				module: tokens[j].text,
				line:   tok.line,
			})
		}
	}
	return imports
}

func hasConditionalDebugDirective(tokens []swiftToken) bool {
	n := len(tokens)
	for i := 0; i < n; i++ {
		if tokens[i].kind != tokHash {
			continue
		}
		if i+1 < n && tokens[i+1].kind == tokIdent && (tokens[i+1].text == "if" || tokens[i+1].text == "elseif") {
			dirLine := tokens[i].line
			for j := i + 2; j < n && tokens[j].line == dirLine; j++ {
				if tokens[j].kind == tokIdent && tokens[j].text == "DEBUG" {
					return true
				}
			}
		}
	}
	return false
}

func scanUIConformances(fileName string, tokens []swiftToken) []swiftBoundaryViolation {
	var violations []swiftBoundaryViolation
	n := len(tokens)

	for i := 0; i < n; i++ {
		tok := tokens[i]
		if tok.kind != tokIdent || tok.quoted || !swiftDeclKeywords[tok.text] {
			continue
		}
		if i > 0 && tokens[i-1].kind == tokDot {
			continue
		}

		// Parse declared type name (may be dot-qualified, e.g., extension Foo.Bar: View).
		pos := i + 1
		if pos >= n || tokens[pos].kind != tokIdent {
			continue
		}
		var nameParts []string
		nameParts = append(nameParts, tokens[pos].text)
		pos++
		for pos+1 < n && tokens[pos].kind == tokDot && tokens[pos+1].kind == tokIdent {
			nameParts = append(nameParts, tokens[pos+1].text)
			pos += 2
		}
		typeName := strings.Join(nameParts, ".")

		// Skip optional generic parameter clause <...>.
		if pos < n && tokens[pos].kind == tokLAngle {
			pos = skipBalancedTokens(tokens, pos, tokLAngle, tokRAngle)
			if pos < 0 {
				continue
			}
		}
		if pos >= n || tokens[pos].kind != tokColon {
			continue
		}
		pos++ // consume ':'

		inheritStart := pos
		depthAngle := 0
		depthParen := 0
		clauseEnd := -1
		for pos < n {
			tk := tokens[pos]
			switch tk.kind {
			case tokLAngle:
				depthAngle++
			case tokRAngle:
				if depthAngle > 0 {
					depthAngle--
				}
			case tokLParen:
				depthParen++
			case tokRParen:
				if depthParen > 0 {
					depthParen--
				}
			case tokLBrace:
				if depthAngle == 0 && depthParen == 0 {
					clauseEnd = pos
					pos = n
					continue
				}
			case tokSemi, tokRBrace:
				if depthAngle == 0 && depthParen == 0 {
					pos = n
					continue
				}
			case tokIdent:
				if depthAngle == 0 && depthParen == 0 && !tk.quoted && tk.text == "where" {
					// Confirm a '{' follows the where clause.
					for k := pos + 1; k < n; k++ {
						if tokens[k].kind == tokLBrace {
							clauseEnd = pos
							break
						}
						if tokens[k].kind == tokSemi || tokens[k].kind == tokRBrace {
							break
						}
					}
					pos = n
					continue
				}
			}
			pos++
		}
		if clauseEnd < 0 {
			continue
		}

		for _, item := range splitConformanceTokens(tokens[inheritStart:clauseEnd]) {
			protoName, protoLine := extractConformanceName(item)
			if protoName == "" {
				continue
			}
			if bannedSwiftUIProtocols[protoName] {
				violations = append(violations, swiftBoundaryViolation{
					file:    fileName,
					line:    protoLine,
					code:    "E_SWIFTUI_ESCAPE",
					message: fmt.Sprintf("hand-written Swift file declares SwiftUI %s conformance on '%s'; define views, modifiers, and shapes in .stebe instead", protoName, typeName),
				})
			} else if bannedUIKitProtocols[protoName] {
				violations = append(violations, swiftBoundaryViolation{
					file:    fileName,
					line:    protoLine,
					code:    "E_UIKIT_ESCAPE",
					message: fmt.Sprintf("hand-written Swift file declares UIKit/AppKit %s conformance on '%s'; UIKit is deliberately excluded from Stebe — express UI in .stebe instead", protoName, typeName),
				})
			}
		}
	}
	return violations
}

func skipBalancedTokens(tokens []swiftToken, pos int, openKind, closeKind swiftTokenKind) int {
	depth := 0
	for pos < len(tokens) {
		if tokens[pos].kind == openKind {
			depth++
		} else if tokens[pos].kind == closeKind {
			depth--
			if depth == 0 {
				return pos + 1
			}
		}
		pos++
	}
	return -1
}

func splitConformanceTokens(clause []swiftToken) [][]swiftToken {
	var parts [][]swiftToken
	depthAngle := 0
	start := 0
	for i, tk := range clause {
		switch tk.kind {
		case tokLAngle:
			depthAngle++
		case tokRAngle:
			if depthAngle > 0 {
				depthAngle--
			}
		case tokComma, tokAmp:
			if depthAngle == 0 {
				parts = append(parts, clause[start:i])
				start = i + 1
			}
		}
	}
	parts = append(parts, clause[start:])
	return parts
}

func extractConformanceName(item []swiftToken) (string, int) {
	i := 0
	end := len(item)
	for i < end && item[i].kind == tokLParen {
		i++
	}
	for end > i && item[end-1].kind == tokRParen {
		end--
	}
	// Strip leading attributes (@retroactive, @MainActor, etc.), `~`, `any`, `some`.
	for i < end {
		tk := item[i]
		if tk.kind == tokAt {
			i++
			if i < end && item[i].kind == tokIdent {
				i++
			}
			if i < end && item[i].kind == tokLParen {
				next := skipBalancedTokens(item[:end], i, tokLParen, tokRParen)
				if next < 0 {
					return "", tk.line
				}
				i = next
			}
			continue
		}
		if tk.kind == tokTilde || tk.kind == tokLParen {
			i++
			continue
		}
		if tk.kind == tokIdent && !tk.quoted && (tk.text == "any" || tk.text == "some") {
			i++
			continue
		}
		break
	}
	if i >= end || item[i].kind != tokIdent {
		return "", 0
	}

	line := item[i].line
	parts := []string{item[i].text}
	i++
	for i+1 < end && item[i].kind == tokDot && item[i+1].kind == tokIdent {
		parts = append(parts, item[i+1].text)
		i += 2
	}
	if len(parts) == 2 && (parts[0] == "SwiftUI" || parts[0] == "SwiftUICore" || parts[0] == "UIKit" || parts[0] == "AppKit") {
		return parts[1], line
	}
	return strings.Join(parts, "."), line
}

func scanSwiftUIAttributes(fileName string, tokens []swiftToken) []swiftBoundaryViolation {
	var violations []swiftBoundaryViolation
	for i := 0; i+1 < len(tokens); i++ {
		if tokens[i].kind != tokAt {
			continue
		}
		next := tokens[i+1]
		if next.kind != tokIdent || next.offset != tokens[i].endOff {
			continue
		}
		if bannedSwiftUIAttributes[next.text] {
			violations = append(violations, swiftBoundaryViolation{
				file:    fileName,
				line:    tokens[i].line,
				code:    "E_SWIFTUI_ESCAPE",
				message: fmt.Sprintf("hand-written Swift file uses SwiftUI attribute '@%s'; move UI state and view builders into .stebe modules", next.text),
			})
		}
	}
	return violations
}

func isUnqualifiedOrFoundationScoped(tokens []swiftToken, idx int) bool {
	if idx == 0 {
		return true
	}
	prev := tokens[idx-1]
	if prev.kind == tokDot {
		// Allow matching Foundation.Date.now / Foundation.UUID(), but not myObj.Date().
		if idx >= 2 && tokens[idx-2].kind == tokIdent && tokens[idx-2].text == "Foundation" {
			return idx < 3 || tokens[idx-3].kind != tokDot
		}
		return false
	}
	// Do not confuse declaration sites (`func Date()`, `struct UUID`, `enum Calendar`) with calls.
	if prev.kind == tokIdent && !prev.quoted {
		switch prev.text {
		case "func", "struct", "class", "enum", "protocol", "typealias", "actor", "case", "let", "var":
			return false
		}
	}
	return true
}

func scanAmbientSideEffects(fileName string, tokens []swiftToken) []swiftBoundaryViolation {
	var violations []swiftBoundaryViolation
	n := len(tokens)
	for i := 0; i < n; i++ {
		tok := tokens[i]
		if tok.kind != tokIdent || tok.quoted {
			continue
		}
		if !isUnqualifiedOrFoundationScoped(tokens, i) {
			continue
		}

		// Zero-argument constructors: Date(), UUID(), Date.init(), UUID.init()
		if callName, ok := ambientZeroArgCtors[tok.text]; ok {
			if i+2 < n && tokens[i+1].kind == tokLParen && tokens[i+2].kind == tokRParen {
				violations = append(violations, swiftBoundaryViolation{
					file:    fileName,
					line:    tok.line,
					code:    "E_AMBIENT_SIDE_EFFECT",
					message: fmt.Sprintf("pure domain store calls ambient '%s'; inject a service protocol (e.g. Clock or IdGenerator) and keep live OS calls under Adapters/", callName),
				})
				continue
			}
			if i+4 < n && tokens[i+1].kind == tokDot && tokens[i+2].kind == tokIdent && tokens[i+2].text == "init" && tokens[i+3].kind == tokLParen && tokens[i+4].kind == tokRParen {
				violations = append(violations, swiftBoundaryViolation{
					file:    fileName,
					line:    tok.line,
					code:    "E_AMBIENT_SIDE_EFFECT",
					message: fmt.Sprintf("pure domain store calls ambient '%s.init()'; inject a service protocol (e.g. Clock or IdGenerator) and keep live OS calls under Adapters/", tok.text),
				})
				continue
			}
		}

		// UserDefaults(suiteName: ...) or UserDefaults.init(suiteName: ...)
		if tok.text == "UserDefaults" {
			if (i+1 < n && tokens[i+1].kind == tokLParen) || (i+3 < n && tokens[i+1].kind == tokDot && tokens[i+2].kind == tokIdent && tokens[i+2].text == "init" && tokens[i+3].kind == tokLParen) {
				violations = append(violations, swiftBoundaryViolation{
					file:    fileName,
					line:    tok.line,
					code:    "E_AMBIENT_SIDE_EFFECT",
					message: "pure domain store constructs ambient 'UserDefaults(...)'; inject a Persistence service protocol and keep live OS calls under Adapters/",
				})
				continue
			}
		}

		// Static ambient singletons/clocks: Date.now, Calendar.current, TimeZone.current,
		// UserDefaults.standard, URLSession.shared, FileManager.default
		if members, ok := ambientStaticMembers[tok.text]; ok {
			if i+2 < n && tokens[i+1].kind == tokDot && tokens[i+2].kind == tokIdent {
				if exprName, match := members[tokens[i+2].text]; match {
					violations = append(violations, swiftBoundaryViolation{
						file:    fileName,
						line:    tok.line,
						code:    "E_AMBIENT_SIDE_EFFECT",
						message: fmt.Sprintf("pure domain store accesses ambient '%s'; inject a service protocol and keep live OS calls under Adapters/", exprName),
					})
				}
			}
		}
	}
	return violations
}

// swiftHasAtMain reports whether Swift source contains a `@main` attribute outside comments/strings.
func swiftHasAtMain(content string) bool {
	tokens := lexSwift(content)
	for i := 0; i+1 < len(tokens); i++ {
		if tokens[i].kind == tokAt && tokens[i+1].kind == tokIdent && tokens[i+1].text == "main" && tokens[i+1].offset == tokens[i].endOff {
			return true
		}
	}
	return false
}

// swiftImportsTestingFramework reports whether Swift source imports XCTest or Swift Testing.
func swiftImportsTestingFramework(content string) bool {
	for _, imp := range scanSwiftImports(lexSwift(content)) {
		if imp.module == "XCTest" || imp.module == "Testing" {
			return true
		}
	}
	return false
}

func hasNHashes(s string, start, count int) bool {
	if start+count > len(s) {
		return false
	}
	for k := 0; k < count; k++ {
		if s[start+k] != '#' {
			return false
		}
	}
	return true
}

func isSwiftIdentStart(b byte) bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || b == '_' || b >= 0x80
}

func isSwiftIdentPart(b byte) bool {
	return isSwiftIdentStart(b) || (b >= '0' && b <= '9')
}
